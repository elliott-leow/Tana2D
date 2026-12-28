/* Window labels against a deterministic WindowServer and helper. No live
 * windows, Accessibility permission or display are involved. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>

static int g_connection=7;
static bool hwm_backend_ok=true;
static double hwm_surface_scale=2;
static unsigned hwm_surface_scale_generation=1;
static inline double hwm_pixel(double v) { return round(v*hwm_surface_scale)/hwm_surface_scale; }
static bool hwm_plane_border_owns(uint32_t id) { return id==9999; }

/* Every surface the labels make, by id. */
enum { FIRST=100, MAX_WINDOWS=200 };
typedef struct {
    bool exists,ordered; uint32_t relative; int level,sub_level;
    double alpha;           // As WindowServer has it, from either path.
    double x,y; int transforms;
    CGSize shape; CGContextRef context;
} FakeWindow;
static FakeWindow windows[MAX_WINDOWS];
static uint32_t next_id=FIRST;
static FakeWindow *fake(uint32_t id) { assert(id>=FIRST && id<FIRST+MAX_WINDOWS && windows[id-FIRST].exists); return &windows[id-FIRST]; }

static int batch_depth,batches,transform_calls,helper_alpha_calls,direct_alpha_calls,order_in_calls,order_out_calls,shape_calls,new_window_calls,wakes;
static bool alpha_supported=true,transform_result=true,new_window_result=true,order_result=true;
static void hwm_batch_begin_plane(void) { if(!batch_depth++) ++batches; }
static void hwm_batch_end(void) { assert(batch_depth>0); --batch_depth; }
static void hwm_wake(void) { ++wakes; }

static bool scripting_addition_plane_alpha_supported(void) { return alpha_supported; }
static bool scripting_addition_set_plane_transform_xy(uint32_t id,double x,double y,double sx,double sy)
{
    assert(batch_depth>0); // Pills move only inside the frame's transaction.
    assert(sx==1 && sy==1); // Drawn at their size on screen, never stretched.
    ++transform_calls;
    if(!transform_result) return false;
    FakeWindow *w=fake(id); w->x=x; w->y=y; ++w->transforms;
    return true;
}
static bool scripting_addition_set_opacity(uint32_t id,float opacity,float duration)
{
    assert(alpha_supported && batch_depth>0 && duration==0);
    ++helper_alpha_calls; fake(id)->alpha=opacity; return true;
}
static CGError SLSSetWindowAlpha(int cid,uint32_t id,float alpha)
{ assert(cid==g_connection); ++direct_alpha_calls; fake(id)->alpha=alpha; return kCGErrorSuccess; }

static CGError CGSNewRegionWithRect(CGRect *rect,CFTypeRef *region)
{
    // The region carries its size, so a reshape can be checked.
    CGRect *copy=malloc(sizeof(*copy)); *copy=*rect;
    *region=CFDataCreateWithBytesNoCopy(NULL,(const UInt8 *)copy,sizeof(*copy),kCFAllocatorMalloc);
    return kCGErrorSuccess;
}
static CGSize region_size(CFTypeRef region) { return ((const CGRect *)CFDataGetBytePtr(region))->size; }
static CFTypeRef CGRegionCreateEmptyRegion(void) { return CFRetain(kCFBooleanTrue); }
static CGError SLSNewWindowWithOpaqueShapeAndContext(int cid,int type,CFTypeRef region,CFTypeRef empty,int options,uint64_t *tags,float x,float y,int tag_size,uint32_t *id,void *context)
{
    (void)type; (void)empty; (void)options; (void)tags; (void)x; (void)y; (void)tag_size; (void)context;
    assert(cid==g_connection); ++new_window_calls;
    if(!new_window_result) return kCGErrorFailure;
    *id=next_id++;
    FakeWindow *w=&windows[*id-FIRST]; memset(w,0,sizeof(*w));
    w->exists=true; w->alpha=1; w->shape=region_size(region); w->x=NAN; w->y=NAN;
    return kCGErrorSuccess;
}
static void sls_window_disable_shadow(uint32_t id) { (void)fake(id); }
static CGError SLSSetWindowResolution(int cid,uint32_t id,double scale) { (void)cid; (void)fake(id); assert(scale>=1); return kCGErrorSuccess; }
static CGError SLSSetWindowOpacity(int cid,uint32_t id,bool opaque) { (void)cid; (void)fake(id); assert(!opaque); return kCGErrorSuccess; }
static CGError SLSSetMouseEventEnableFlags(int cid,uint32_t id,bool enabled) { (void)cid; (void)fake(id); assert(!enabled); return kCGErrorSuccess; }
static CGContextRef SLWindowContextCreate(int cid,uint32_t id,CFDictionaryRef options)
{
    (void)cid; (void)options;
    // A Retina backing store larger than any pill, drawn bottom-up from its origin.
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef context=CGBitmapContextCreate(NULL,640,64,8,0,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextScaleCTM(context,2,2);
    fake(id)->context=context;
    return CGContextRetain(context);
}
static CGError SLSSetWindowShape(int cid,uint32_t id,float x,float y,CFTypeRef region)
{ (void)cid; (void)x; (void)y; ++shape_calls; fake(id)->shape=region_size(region); return kCGErrorSuccess; }
static CGError SLSSetWindowLevel(int cid,uint32_t id,int level) { (void)cid; fake(id)->level=level; return kCGErrorSuccess; }
static CGError SLSSetWindowSubLevel(int cid,uint32_t id,int level) { (void)cid; fake(id)->sub_level=level; return kCGErrorSuccess; }
static CGError SLSOrderWindow(int cid,uint32_t id,int mode,uint32_t relative)
{
    (void)cid; FakeWindow *w=fake(id);
    if(mode==0) { ++order_out_calls; w->ordered=false; w->relative=0; return kCGErrorSuccess; }
    assert(mode==1); ++order_in_calls;
    if(!order_result) return kCGErrorFailure;
    w->ordered=true; w->relative=relative; return kCGErrorSuccess;
}
/* Tiles sit at the backstop level, as Tana2D puts them. */
static int window_level(uint32_t wid) { return wid ? -20 : 0; }
static int window_sub_level(uint32_t wid) { (void)wid; return 0; }

/* WindowServer's stack at the hit-test point, top first. */
static struct { uint32_t id; int owner; } stack[4]; static int stack_count;
static CGError SLSFindWindowAndOwner(int cid,uint32_t below,int direction,int zero,CGPoint *point,CGPoint *local,uint32_t *id,int *owner)
{
    (void)cid; (void)zero; (void)point; (void)local;
    int i=0;
    if(direction==-1) { while(i<stack_count && stack[i].id!=below) ++i; ++i; }
    if(i>=stack_count) return kCGErrorFailure;
    *id=stack[i].id; *owner=stack[i].owner; return kCGErrorSuccess;
}

/* Jobs run in place unless a test holds them back. */
static bool defer_jobs; static void *deferred_label; static void (*deferred_work)(void *);
static void label_schedule(void *label,void (*work)(void *))
{
    if(defer_jobs) { assert(!deferred_work); deferred_label=label; deferred_work=work; }
    else work(label);
}
static void run_deferred(void) { void (*work)(void *)=deferred_work; deferred_work=NULL; work(deferred_label); }
#define HWM_LABEL_SCHEDULE(label,work) label_schedule(label,work)
#define HWM_LABELS_CORE_ONLY 1
static _Atomic uint32_t tana_locator_wid;
#include "../src/plane_labels.m"

static const CGRect screen={{0,38},{1710,1074}};
/* An application with an icon (Finder is always running in a login session),
 * and one without (no process: pid 0). */
static pid_t icon_pid(void)
{
    NSArray *finder=[NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"];
    return finder.count ? [finder[0] processIdentifier] : getpid();
}
static HWMLabelTarget target_of(uint32_t wid,CGRect frame,const char *text,pid_t pid)
{
    HWMLabelTarget t={.wid=wid,.frame=frame,.top=CGRectGetMinY(frame)+fmax(8,32*.4)+4,.pid=pid};
    snprintf(t.text,sizeof(t.text),"%s",text);
    return t;
}
static HWMLabelTarget target(uint32_t wid,CGRect frame,const char *text) { return target_of(wid,frame,text,icon_pid()); }
static HWMLabel *label_for(uint32_t wid) { for(int i=0;i<HWM_LABELS;i++) if(hwm_labels[i].wid==wid) return &hwm_labels[i]; return NULL; }
static HWMLabelFace *front_of(uint32_t wid) { HWMLabel *l=label_for(wid); assert(l && l->front>=0); return &l->faces[l->front]; }
static double now=1;
static bool present(const HWMLabelTarget *t,size_t count,double alpha)
{
    now+=1.0/60;
    bool running=hwm_plane_labels_present(t,count,screen,alpha,now);
    assert(batch_depth==0);
    return running;
}

static void alpha_curve(void)
{
    hwm_label_zoom=.6;
    assert(hwm_plane_labels_alpha(1)==0 && hwm_plane_labels_alpha(.6)==0);
    assert(hwm_plane_labels_alpha(.55)==.5);
    assert(hwm_plane_labels_alpha(.5)==1 && hwm_plane_labels_alpha(.2)==1);
    double previous=0;
    for(double s=.6;s>=.49;s-=.005) { double a=hwm_plane_labels_alpha(s); assert(a>=previous); previous=a; }
    hwm_label_zoom=0; assert(hwm_plane_labels_alpha(.1)==0);
    hwm_label_zoom=.6;
}

int main(void)
{
    @autoreleasepool {
    alpha_curve();
    CGRect frame=CGRectMake(100,100,684,428);
    HWMLabelTarget a=target(500,frame,"Notes \xe2\x80\x94 Shopping");

    /* First frame: the pill is painted into a face nobody sees and ordered
     * directly above its window, at its level. Nothing shows until the next
     * frame collects it. */
    assert(present(&a,1,1));
    HWMLabel *l=label_for(500); assert(l && l->front<0);
    assert(new_window_calls==1 && atomic_load(&hwm_label_paints)==1 && transform_calls==0);
    FakeWindow *w0=fake(l->faces[0].id);
    assert(w0->ordered && w0->relative==500 && w0->level==-20 && w0->alpha==0);
    assert(!present(&a,1,1));
    HWMLabelFace *face=front_of(500);
    assert(face==&l->faces[0] && w0->alpha==1 && transform_calls==1);
    // Centred on the window, below its title-bar band, at its size on screen.
    assert(face->size.height==HWM_LABEL_HEIGHT && face->size.width>60 && face->size.width<=HWM_LABEL_MAX_WIDTH);
    assert(CGSizeEqualToSize(w0->shape,face->size));
    assert(fabs(w0->x+face->size.width*.5-CGRectGetMidX(frame))<=.5);
    assert(w0->y==hwm_pixel(a.top) && w0->y>=CGRectGetMinY(frame)+12.8);

    /* The pixels: a dark translucent pill, transparent beyond its rounded corners. */
    {
        CGContextRef c=w0->context; const unsigned char *px=CGBitmapContextGetData(c); size_t row=CGBitmapContextGetBytesPerRow(c);
        int h=64,height=(int)(face->size.height*2),width=(int)(face->size.width*2);
        const unsigned char *corner=px+(size_t)(h-1)*row, *edge=px+(size_t)(h-height/2)*row+(size_t)(width-6)*4;
        assert(corner[3]==0);
        assert(edge[3]>150 && edge[3]<190 && edge[0]<40); // Black at .66 on clear.
        int lit=0; // Some text is drawn: bright pixels inside the pill.
        for(int y=h-height;y<h;y++) for(int x=0;x<width;x++) if(px[(size_t)y*row+(size_t)x*4]>200) ++lit;
        assert(lit>40);
    }

    /* At rest nothing is sent. */
    int transforms=transform_calls,alphas=helper_alpha_calls,orders=order_in_calls;
    present(&a,1,1);
    assert(transform_calls==transforms && helper_alpha_calls==alphas && order_in_calls==orders);

    /* A pan moves it in the frame's transaction; it is never repainted for one. */
    a.frame.origin.x+=37.5; a.frame.origin.y-=20; a.top-=20;
    present(&a,1,1);
    assert(transform_calls==transforms+1 && atomic_load(&hwm_label_paints)==1 && order_in_calls==orders);
    assert(fabs(w0->x+face->size.width*.5-CGRectGetMidX(a.frame))<=.5);

    /* The fade follows the zoom. */
    present(&a,1,.5); assert(w0->alpha==.5f);
    present(&a,1,1); assert(w0->alpha==1);

    /* WindowServer reports the window raised: the pill goes back directly above it. */
    w0->relative=0; orders=order_in_calls;
    hwm_plane_labels_ordered(500);
    assert(order_in_calls==orders+1 && w0->relative==500 && w0->alpha==1);
    hwm_plane_labels_ordered(501); assert(order_in_calls==orders+1);

    /* A new title is painted into the other face while the old one stays up,
     * then the two swap in one transaction: the pill never blinks. */
    snprintf(a.text,sizeof(a.text),"Notes \xe2\x80\x94 Groceries for the week");
    int batches_before=batches;
    assert(present(&a,1,1));
    assert(atomic_load(&hwm_label_paints)==2 && l->front==0 && w0->alpha==1);
    FakeWindow *w1=fake(l->faces[1].id);
    assert(w1->ordered && w1->relative==500 && w1->alpha==0);
    assert(!present(&a,1,1));
    assert(l->front==1 && w1->alpha==1 && w0->alpha==0 && batches==batches_before+2);
    face=front_of(500);
    assert(fabs(w1->x+face->size.width*.5-CGRectGetMidX(a.frame))<=.5);

    /* A narrowing window truncates its pill, repainting only when the room
     * changes by a step. */
    double natural=face->natural;
    a.frame.size.width=natural-40+2*HWM_LABEL_MARGIN; present(&a,1,1); present(&a,1,1);
    face=front_of(500);
    assert(atomic_load(&hwm_label_paints)==3 && face->size.width<natural && face->size.width<=a.frame.size.width-2*HWM_LABEL_MARGIN);
    double room=a.frame.size.width-2*HWM_LABEL_MARGIN, step=floor(room/HWM_LABEL_STEP)*HWM_LABEL_STEP;
    a.frame.size.width-=fmin(3,room-step-.5); present(&a,1,1);
    assert(atomic_load(&hwm_label_paints)==3);
    // Too narrow for words: the icon alone, in a circle.
    bool icon=hwm_label_icon(a.pid)!=NULL;
    a.frame.size.width=60; present(&a,1,1); present(&a,1,1);
    if(icon) { face=front_of(500); assert(face->size.width==HWM_LABEL_HEIGHT && l->visible); }
    // Too small for anything: hidden.
    a.frame.size.width=40; present(&a,1,1);
    assert(fake(l->faces[0].id)->alpha==0 && fake(l->faces[1].id)->alpha==0 && !l->visible);
    a.frame.size.width=684;
    present(&a,1,1); present(&a,1,1); present(&a,1,1);
    assert(l->visible && fake(front_of(500)->id)->alpha==1);

    a.iconOnly=true; present(&a,1,1); present(&a,1,1);
    if(icon) assert(front_of(500)->size.width==HWM_LABEL_HEIGHT);
    a.iconOnly=false; present(&a,1,1); present(&a,1,1);
    assert(front_of(500)->size.width>HWM_LABEL_HEIGHT);

    /* No icon and too narrow for words: nothing fits, so nothing shows. The
     * old, wider pill does not hang over the window's edges, and the paint is
     * not retried until the room or the words change. */
    {
        HWMLabelTarget bare=target_of(510,CGRectMake(900,500,600,300),"Untitled",0);
        HWMLabelTarget both[2]={a,bare};
        present(both,2,1); present(both,2,1);
        HWMLabel *b=label_for(510); assert(b->visible);
        both[1].frame.size.width=62; present(both,2,1); present(both,2,1);
        int tried=(int)atomic_load(&hwm_label_paints);
        assert(!b->visible && fake(b->faces[b->front].id)->alpha==0);
        now+=3; present(both,2,1); present(both,2,1);
        assert(atomic_load(&hwm_label_paints)==(uint64_t)tried && !b->visible);
        both[1].frame.size.width=600; present(both,2,1); present(both,2,1);
        assert(b->visible && fake(front_of(510)->id)->alpha==1);
        present(&a,1,1); // 510 leaves the screen.
        assert(!b->visible);
    }

    /* Off screen: hidden at once. Back on screen it is ordered afresh above
     * its window (which may have been raised meanwhile), never repainted. */
    int paints=(int)atomic_load(&hwm_label_paints); orders=order_in_calls;
    present(NULL,0,1);
    face=front_of(500);
    assert(fake(face->id)->alpha==0 && !l->visible);
    fake(face->id)->relative=0;
    present(&a,1,1); present(&a,1,1);
    assert(atomic_load(&hwm_label_paints)==(uint64_t)paints && order_in_calls>orders);
    assert(fake(face->id)->relative==500 && fake(face->id)->alpha==1 && l->visible);

    /* Hidden for over a second, it leaves the window list. */
    present(NULL,0,1); now+=1.5; present(NULL,0,1); present(NULL,0,1);
    assert(!fake(l->faces[0].id)->ordered && !fake(l->faces[1].id)->ordered);
    present(&a,1,1); present(&a,1,1);
    assert(fake(front_of(500)->id)->ordered && fake(front_of(500)->id)->alpha==1);

    /* Zoomed back in: every pill hides in the frame's transaction and leaves
     * the window list; nothing is repainted when it zooms out again. */
    paints=(int)atomic_load(&hwm_label_paints);
    present(&a,1,0); present(&a,1,0);
    assert(fake(l->faces[0].id)->alpha==0 && fake(l->faces[1].id)->alpha==0);
    assert(!fake(l->faces[0].id)->ordered && !fake(l->faces[1].id)->ordered);
    transforms=transform_calls; present(&a,1,0); assert(transform_calls==transforms);
    present(&a,1,1); present(&a,1,1);
    assert(atomic_load(&hwm_label_paints)==(uint64_t)paints && fake(front_of(500)->id)->alpha==1);

    /* A rejected transaction leaves positions and alphas unknown: all are sent again. */
    transforms=transform_calls; alphas=helper_alpha_calls;
    hwm_backend_ok=false; present(&a,1,1); hwm_backend_ok=true;
    present(&a,1,1);
    assert(transform_calls==transforms+1 && helper_alpha_calls>alphas);
    transform_result=false; a.frame.origin.x+=10; present(&a,1,1);
    transform_result=true; transforms=transform_calls; present(&a,1,1);
    assert(transform_calls==transforms+1);

    /* Hit tests look through every pill and the outline to the window under them. */
    face=front_of(500);
    tana_locator_wid=751; assert(hwm_plane_overlay_owns(751));
    assert(hwm_plane_labels_own(face->id) && hwm_plane_overlay_owns(face->id) && hwm_plane_overlay_owns(9999));
    assert(!hwm_plane_labels_own(500) && !hwm_plane_labels_own(0));
    stack[0].id=face->id; stack[0].owner=g_connection; stack[1].id=9999; stack[1].owner=g_connection;
    stack[2].id=500; stack[2].owner=42; stack_count=3;
    CGPoint point={400,130},local; uint32_t id=0; int owner=0;
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
    hwm_plane_overlay_look_through(&point,&local,&id,&owner);
    assert(id==500 && owner==42);

    /* A pill whose paint is still running shows nothing yet and keeps the frame clock going. */
    defer_jobs=true;
    HWMLabelTarget pair[2]={a,target(501,CGRectMake(900,100,600,400),"Terminal")};
    assert(present(pair,2,1));
    HWMLabel *m=label_for(501); assert(m && m->front<0);
    assert(present(pair,2,1)); // Still painting.
    run_deferred(); defer_jobs=false;
    assert(!present(pair,2,1)); assert(!present(pair,2,1));
    assert(fake(front_of(501)->id)->alpha==1 && fake(front_of(501)->id)->relative==501);
    // Two windows, two pills: neither disturbs the other.
    assert(fake(front_of(500)->id)->alpha==1);

    /* A failed paint is not retried at once, and does not keep the clock running. */
    new_window_result=false;
    HWMLabelTarget third[3]={pair[0],pair[1],target(502,CGRectMake(100,700,600,300),"Mail")};
    present(third,3,1);
    int created=new_window_calls;
    assert(!present(third,3,1));
    assert(new_window_calls==created && !label_for(502)->visible);
    new_window_result=true; now+=1.2;
    present(third,3,1); present(third,3,1);
    assert(label_for(502)->visible);

    /* More windows than pills: each label goes to one window, none is shared. */
    HWMLabelTarget many[HWM_LABELS+4];
    for(int i=0;i<HWM_LABELS+4;i++) many[i]=target(600+i,CGRectMake(20+(i%12)*140,60+(i/12)*115,130,100),"Window");
    for(int round=0;round<4;round++) present(many,HWM_LABELS+4,1);
    for(int i=0;i<HWM_LABELS;i++) for(int j=i+1;j<HWM_LABELS;j++) assert(!hwm_labels[i].wid || hwm_labels[i].wid!=hwm_labels[j].wid);
    int shown=0; for(int i=0;i<HWM_LABELS;i++) shown+=hwm_labels[i].visible;
    assert(shown==HWM_LABELS);

    /* A recycled label must not flash the previous window's title over the
     * new window while its replacement face is being painted. */
    HWMLabel *recycled=label_for(many[0].wid);
    uint32_t old_face=recycled->faces[recycled->front].id;
    many[0]=target(9000,CGRectMake(20,60,130,100),"Different window");
    present(many,HWM_LABELS,1);
    assert(label_for(9000)==recycled && fake(old_face)->alpha==0);
    present(many,HWM_LABELS,1); present(many,HWM_LABELS,1);
    assert(fake(front_of(9000)->id)->relative==9000);

    /* Window IDs can be reused by a different process before the next
     * snapshot; the old app's icon/title must not be shown for the new one. */
    uint32_t previous_face=front_of(9000)->id;
    many[0].pid+=1;
    snprintf(many[0].text,sizeof(many[0].text),"New process");
    defer_jobs=true;
    present(many,HWM_LABELS,1);
    assert(fake(previous_face)->alpha==0);
    run_deferred(); defer_jobs=false;
    present(many,HWM_LABELS,1); present(many,HWM_LABELS,1);

    /* Without the helper's transactional alpha, WindowServer's own is used. */
    alpha_supported=false; int direct=direct_alpha_calls;
    present(&a,1,1); present(&a,1,1); present(&a,1,1);
    assert(direct_alpha_calls>direct && fake(front_of(500)->id)->alpha==1);
    alpha_supported=true;

    for(int i=0;i<MAX_WINDOWS;i++) if(windows[i].context) CGContextRelease(windows[i].context);
    }
    puts("plane_labels_test: ok");
    return 0;
}
