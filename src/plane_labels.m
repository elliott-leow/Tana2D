/* Window names on the zoomed-out plane.
 *
 * Once the plane is zoomed out far enough that a window's own title bar can no
 * longer be read, each window wears a pill near its top edge: its
 * application's icon and its title (the application's name until the title
 * arrives). The pills fade in with the zoom, so a pinch shows them gradually
 * and a pinch back takes them away.
 *
 * A pill is a small click-through WindowServer surface of Tana2D's own. It is
 * kept directly above the window it names: at that window's level, ordered
 * relative to it, and ordered again whenever WindowServer reports the window
 * reordered (yabai's insert feedback does the same). So a dialog, a floating
 * panel, or a window lying over another covers the other's pill as it covers
 * the window itself.
 *
 * Moving a pill is a translation in the frame's own helper transaction, beside
 * its window's: it never trails, through any pan or pinch. Its size is fixed
 * in screen points, so it stays legible at every zoom and is never redrawn for
 * one. Painting, and every other WindowServer round trip (creating, shaping,
 * ordering), runs on a queue of its own into a face nobody sees: a pill whose
 * text changes swaps faces by alpha in the frame's transaction once the new
 * one is ready, so it never blinks. */
#include <stdatomic.h>
enum { HWM_LABELS=96, HWM_LABEL_TEXT=512 };
#define HWM_LABEL_HEIGHT 26.0
#define HWM_LABEL_MAX_WIDTH 280.0
#define HWM_LABEL_MARGIN 10.0 /* from the edges of the window's visible part */
#define HWM_LABEL_FADE .1     /* the zoom over which pills fade in */
#define HWM_LABEL_STEP 16.0   /* room is measured in steps, so a pinch repaints a truncated pill only now and then */
/* settings.windowLabels: pills show below this zoom and are fully shown
 * HWM_LABEL_FADE lower; 0 turns them off. */
static double hwm_label_zoom=.6;
#ifndef HWM_LABEL_SCHEDULE
#define HWM_LABEL_SCHEDULE(label,work) dispatch_async_f(hwm_label_queue(),label,work)
static dispatch_queue_t hwm_label_queue(void)
{
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("dev.tana2d.labels",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0)); });
    return queue;
}
#endif
/* What a pill says, and the widest it may be in points. */
typedef struct { char text[HWM_LABEL_TEXT]; pid_t pid; double limit; bool iconOnly; } HWMLabelContent;
typedef struct {
    uint32_t id; CGContextRef context;
    CGSize size;      // The pill as drawn; its surface is exactly this.
    double natural;   // Its width with nothing truncated.
    HWMLabelContent drawn;
    unsigned scale_generation,order_gen;
    bool painted,ordered;
    // Frame thread: what the helper was last asked for. alpha_sent is -1 when unknown.
    double alpha_sent; CGPoint placed;
} HWMLabelFace;
enum { HWM_LABEL_PAINT=1, HWM_LABEL_ORDER=2, HWM_LABEL_RETIRE=3 };
typedef struct {
    int kind,face,keep;   // PAINT draws `face`; ORDER leaves the alpha of `keep` (on screen) alone.
    HWMLabelContent content;
    uint32_t target; unsigned order_gen;
    double scale; unsigned scale_generation;
    CGPoint origin;
    bool ok,empty,touched[2],ordered[2]; // empty: nothing fits in the room given.
} HWMLabelJob;
typedef struct {
    uint32_t wid;             // The window it names; 0 when free.
    HWMLabelFace faces[2];
    int front;                // The face shown, -1 before one is drawn.
    /* A job owns what it touches until the frame thread collects it: a
     * PAINT its face, an ORDER every face but `keep`, a RETIRE both. */
    _Atomic int running; _Atomic bool done;
    HWMLabelJob job;
    // Frame thread only.
    unsigned order_gen;       // Bumped whenever the window may have moved in the stack unseen.
    bool visible,claimed;
    double seen;
    /* What last failed, so it is not asked for again at once. A pill with
     * nothing that fits its room is not asked for again until the room or
     * the words change. */
    double paint_failed,order_failed; bool paint_empty;
    HWMLabelContent paint_failed_want;
} HWMLabel;
static HWMLabel hwm_labels[HWM_LABELS];
// Every surface, for hit tests on the event tap thread.
static _Atomic uint32_t hwm_label_ids[HWM_LABELS*2];
static _Atomic uint64_t hwm_label_paints;

static bool hwm_label_running(HWMLabel *l) { return atomic_load_explicit(&l->running,memory_order_acquire)!=0; }
static bool hwm_label_busy(HWMLabel *l,int f)
{
    int kind=atomic_load_explicit(&l->running,memory_order_acquire);
    return kind==HWM_LABEL_RETIRE || (kind==HWM_LABEL_PAINT && l->job.face==f) || (kind==HWM_LABEL_ORDER && l->job.keep!=f);
}
/* Our own click-through surfaces: hit tests look through them to the window below. */
static bool hwm_plane_labels_own(uint32_t id)
{
    if(!id) return false;
    for(int i=0;i<HWM_LABELS*2;i++) if(atomic_load_explicit(&hwm_label_ids[i],memory_order_relaxed)==id) return true;
    return false;
}
static bool hwm_plane_overlay_owns(uint32_t id) { return hwm_plane_border_owns(id) || hwm_plane_labels_own(id) || (id && id==tana_locator_wid); }
/* Step below our click-through overlays at `point` to the window under them.
 * More than one can lie there: a pill over the edge of the focus outline. */
static void hwm_plane_overlay_look_through(CGPoint *point,CGPoint *local,uint32_t *id,int *owner)
{
    for(int depth=0;depth<4 && *owner==g_connection && hwm_plane_overlay_owns(*id);depth++)
        if(SLSFindWindowAndOwner(g_connection,*id,-1,0,point,local,id,owner)!=kCGErrorSuccess) break;
}
/* Pills show below the configured zoom, easing in over HWM_LABEL_FADE. */
static double hwm_plane_labels_alpha(double scale)
{
    if(!(hwm_label_zoom>0) || !(scale<hwm_label_zoom)) return 0;
    double a=fmin(1,(hwm_label_zoom-scale)/HWM_LABEL_FADE);
    a=a*a*(3-2*a);
    return round(a*64)/64;
}

/* Icons are drawn from a 32-pixel image (16 points at 2x). Label queue only. */
static CGImageRef hwm_label_icon(pid_t pid)
{
    static CFMutableDictionaryRef icons;
    if(pid<=0) return NULL;
    if(!icons) icons=CFDictionaryCreateMutable(NULL,0,NULL,&kCFTypeDictionaryValueCallBacks);
    CGImageRef icon=(CGImageRef)CFDictionaryGetValue(icons,(const void *)(intptr_t)pid);
    if(icon) return icon;
    NSImage *image=[[NSRunningApplication runningApplicationWithProcessIdentifier:pid] icon];
    NSRect rect=NSMakeRect(0,0,32,32);
    icon=image ? [image CGImageForProposedRect:&rect context:nil hints:nil] : NULL;
    if(!icon) return NULL;
    if(CFDictionaryGetCount(icons)>64) CFDictionaryRemoveAllValues(icons);
    CFDictionarySetValue(icons,(const void *)(intptr_t)pid,icon);
    return icon;
}
/* Draw the pill for job->content into the job's face, which nobody sees. Label queue. */
static bool hwm_label_paint(HWMLabel *l,HWMLabelJob *job)
{
    HWMLabelFace *face=&l->faces[job->face];
    face->painted=false;
    NSString *text=[NSString stringWithUTF8String:job->content.text] ?: @"";
    CGImageRef icon=hwm_label_icon(job->content.pid);
    NSFont *font=[NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
    NSMutableParagraphStyle *style=[[NSMutableParagraphStyle new] autorelease];
    style.lineBreakMode=NSLineBreakByTruncatingMiddle;
    NSDictionary *attributes=@{NSFontAttributeName:font,NSForegroundColorAttributeName:NSColor.whiteColor,NSParagraphStyleAttributeName:style};
    // The overview's caption pill: icon at 8, words from 32, 12 to spare at the end.
    double inset=icon ? 32 : 12,trail=12;
    double natural=text.length && !(job->content.iconOnly && icon) ? ceil([text sizeWithAttributes:attributes].width)+inset+trail : HWM_LABEL_HEIGHT;
    double width=fmin(natural,job->content.limit);
    // Too narrow for a few letters: the icon alone, in a circle.
    bool words=text.length && width-inset-trail>=24;
    if(!words) width=HWM_LABEL_HEIGHT;
    if(!words && !icon) { job->empty=true; return false; }
    CGSize size=CGSizeMake(ceil(width),HWM_LABEL_HEIGHT);
    CGRect local=CGRectMake(0,0,size.width,size.height); CFTypeRef region=NULL;
    if(CGSNewRegionWithRect(&local,&region)!=kCGErrorSuccess || !region) return false;
    bool ok=true;
    if(!face->id) {
        uint64_t tags=(1ULL<<1)|(1ULL<<9); CFTypeRef empty=CGRegionCreateEmptyRegion();
        ok=empty && SLSNewWindowWithOpaqueShapeAndContext(g_connection,2,region,empty,13,&tags,job->origin.x,job->origin.y,64,&face->id,NULL)==kCGErrorSuccess && face->id;
        if(empty) CFRelease(empty);
        if(ok) {
            sls_window_disable_shadow(face->id);
            SLSSetWindowResolution(g_connection,face->id,job->scale);
            SLSSetWindowOpacity(g_connection,face->id,0);
            SLSSetWindowAlpha(g_connection,face->id,0);
            SLSSetMouseEventEnableFlags(g_connection,face->id,false);
            face->size=size; face->scale_generation=job->scale_generation;
            atomic_store_explicit(&hwm_label_ids[(l-hwm_labels)*2+job->face],face->id,memory_order_relaxed);
        } else face->id=0;
    } else if(face->scale_generation!=job->scale_generation) {
        SLSSetWindowResolution(g_connection,face->id,job->scale);
        if(face->context) { CGContextRelease(face->context); face->context=NULL; }
        face->scale_generation=job->scale_generation;
    }
    if(ok && !face->context) face->context=SLWindowContextCreate(g_connection,face->id,0);
    ok=ok && face->context;
    if(ok && !CGSizeEqualToSize(face->size,size)) {
        ok=SLSSetWindowShape(g_connection,face->id,0,0,region)==kCGErrorSuccess;
        if(ok) { SLSSetMouseEventEnableFlags(g_connection,face->id,false); face->size=size; }
    }
    CFRelease(region);
    if(!ok) { face->size=CGSizeZero; return false; }
    /* One transparency layer, copied over the surface: the clear and the new
     * pill reach the backing store in a single synchronization. */
    CGContextRef c=face->context;
    CGContextSaveGState(c);
    CGContextSetBlendMode(c,kCGBlendModeCopy);
    CGContextBeginTransparencyLayerWithRect(c,local,NULL);
    CGContextClearRect(c,local);
    double radius=size.height*.5-.5;
    CGPathRef pill=CGPathCreateWithRoundedRect(CGRectInset(local,.5,.5),fmin(radius,size.width*.5-.5),radius,NULL);
    CGContextAddPath(c,pill); CGContextSetRGBFillColor(c,0,0,0,.66); CGContextFillPath(c);
    CGContextAddPath(c,pill); CGContextSetRGBStrokeColor(c,1,1,1,.12); CGContextSetLineWidth(c,1); CGContextStrokePath(c);
    CGPathRelease(pill);
    if(icon) {
        CGContextSetInterpolationQuality(c,kCGInterpolationHigh);
        CGContextDrawImage(c,CGRectMake(words ? 8 : (size.width-16)*.5,(size.height-16)*.5,16,16),icon);
    }
    if(words) {
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:c flipped:NO]];
        double line=ceil(font.ascender-font.descender);
        [text drawWithRect:NSMakeRect(inset,floor((size.height-line)*.5),size.width-inset-trail,line)
                   options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingTruncatesLastVisibleLine attributes:attributes];
        [NSGraphicsContext restoreGraphicsState];
    }
    CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
    CGContextFlush(c);
    atomic_fetch_add_explicit(&hwm_label_paints,1,memory_order_relaxed);
    face->natural=ceil(natural);
    face->drawn=job->content; face->painted=true;
    return true;
}
/* Directly above `target`, at its level. A face nobody sees is ordered at
 * alpha 0; the frame shows it, in its own transaction. Label queue. */
static bool hwm_label_order(HWMLabelFace *face,uint32_t target,int level,int sub_level,bool hide)
{
    if(!face->id) return false;
    if(hide) SLSSetWindowAlpha(g_connection,face->id,0);
    SLSSetWindowLevel(g_connection,face->id,level);
    SLSSetWindowSubLevel(g_connection,face->id,sub_level);
    if(SLSOrderWindow(g_connection,face->id,1,target)==kCGErrorSuccess) return true;
    /* Its window is gone (closed as the reorder was asked) or cannot be
     * ordered against. Marked unordered the face is never hidden again, so
     * it would stay where the window was, through every pan: take it off. */
    SLSSetWindowAlpha(g_connection,face->id,0);
    SLSOrderWindow(g_connection,face->id,0,0);
    return false;
}
static void hwm_label_work(void *context)
{
    HWMLabel *l=context; HWMLabelJob *job=&l->job;
    @autoreleasepool {
        if(job->kind==HWM_LABEL_RETIRE) {
            for(int f=0;f<2;f++) if(l->faces[f].id) SLSOrderWindow(g_connection,l->faces[f].id,0,0);
            job->ok=true;
        } else {
            int level=window_level(job->target),sub_level=window_sub_level(job->target);
            if(job->kind==HWM_LABEL_PAINT) {
                HWMLabelFace *face=&l->faces[job->face];
                job->ok=hwm_label_paint(l,job);
                face->ordered=job->ok && hwm_label_order(face,job->target,level,sub_level,true);
                face->order_gen=job->order_gen;
                job->ok=job->ok && face->ordered;
            } else {
                // The face on screen last, so it lies directly above the window.
                job->ok=true;
                for(int pass=0;pass<2;pass++) {
                    int f=job->keep>=0 ? (pass ? job->keep : 1-job->keep) : pass;
                    HWMLabelFace *face=&l->faces[f];
                    job->touched[f]=face->id && face->painted;
                    if(!job->touched[f]) continue;
                    job->ordered[f]=hwm_label_order(face,job->target,level,sub_level,f!=job->keep);
                    job->ok=job->ordered[f] && job->ok;
                }
            }
        }
    }
    atomic_store_explicit(&l->done,true,memory_order_release);
    hwm_wake();
}
static void hwm_label_start(HWMLabel *l,int kind,int face,int keep,const HWMLabelContent *content,CGPoint origin)
{
    HWMLabelJob *job=&l->job;
    job->kind=kind; job->face=face; job->keep=keep; job->target=l->wid; job->order_gen=l->order_gen;
    job->scale=hwm_surface_scale; job->scale_generation=hwm_surface_scale_generation; job->origin=origin;
    job->ok=job->empty=false; job->touched[0]=job->touched[1]=job->ordered[0]=job->ordered[1]=false;
    if(content) job->content=*content;
    // A face the job orders is set to alpha 0 there; it is placed afresh when shown.
    for(int f=0;f<2;f++) if(kind==HWM_LABEL_PAINT ? f==face : kind==HWM_LABEL_ORDER && f!=keep) {
        l->faces[f].alpha_sent=0; l->faces[f].placed=CGPointMake(NAN,NAN);
    }
    atomic_store_explicit(&l->done,false,memory_order_relaxed);
    atomic_store_explicit(&l->running,kind,memory_order_release);
    HWM_LABEL_SCHEDULE(l,hwm_label_work);
}
static void hwm_label_collect(HWMLabel *l,double now)
{
    int kind=atomic_load_explicit(&l->running,memory_order_acquire);
    if(!kind || !atomic_load_explicit(&l->done,memory_order_acquire)) return;
    HWMLabelJob *job=&l->job;
    if(kind==HWM_LABEL_ORDER) for(int f=0;f<2;f++) if(job->touched[f]) {
        l->faces[f].ordered=job->ordered[f]; l->faces[f].order_gen=job->order_gen;
        if(!job->ordered[f]) l->faces[f].alpha_sent=-1; // Taken off at alpha 0: send it again when shown.
    }
    if(kind==HWM_LABEL_RETIRE) for(int f=0;f<2;f++) l->faces[f].ordered=false;
    // What could not be drawn or ordered is not asked for again at once.
    if(kind==HWM_LABEL_PAINT) {
        l->paint_failed=job->ok ? 0 : now; l->paint_empty=job->empty;
        if(!job->ok) l->paint_failed_want=job->content;
    } else if(kind==HWM_LABEL_ORDER) l->order_failed=job->ok ? 0 : now;
    // Asked again after the backoff, even with nothing else waking the frames.
    if(!job->ok && (kind==HWM_LABEL_PAINT || kind==HWM_LABEL_ORDER))
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.05*NSEC_PER_SEC)),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ hwm_wake(); });
    atomic_store_explicit(&l->done,false,memory_order_relaxed);
    atomic_store_explicit(&l->running,0,memory_order_release);
}
static bool hwm_label_paint_blocked(const HWMLabel *l,const HWMLabelContent *want,double now)
{
    const HWMLabelContent *failed=&l->paint_failed_want;
    return l->paint_failed>0 && (l->paint_empty || now-l->paint_failed<1) &&
           failed->pid==want->pid && failed->iconOnly==want->iconOnly && failed->limit==want->limit && !strcmp(failed->text,want->text);
}
/* Still right for what the window wants shown. */
static bool hwm_label_fits(const HWMLabelFace *f,const HWMLabelContent *want)
{
    if(!f->painted || f->scale_generation!=hwm_surface_scale_generation || f->drawn.pid!=want->pid || f->drawn.iconOnly!=want->iconOnly || strcmp(f->drawn.text,want->text)) return false;
    if(f->size.width>want->limit+.5) return false;
    // A truncated pill (or the icon alone) is drawn again when its room changes.
    return !(f->size.width<f->natural-.5 && f->drawn.limit!=want->limit);
}
static bool hwm_label_alpha(HWMLabelFace *f,double alpha)
{
    if(!f->id || alpha==f->alpha_sent) return true;
    bool ok=scripting_addition_plane_alpha_supported() ? scripting_addition_set_opacity(f->id,(float)alpha,0) :
                                                       SLSSetWindowAlpha(g_connection,f->id,(float)alpha)==kCGErrorSuccess;
    f->alpha_sent=ok ? alpha : -1;
    return ok;
}
/* Centred near the top of what can be seen of the window, so a window partly
 * off screen still shows its name; never above `top`. */
static CGPoint hwm_label_origin(CGRect visible,double top,CGSize size)
{
    double x=CGRectGetMidX(visible)-size.width*.5;
    x=fmax(CGRectGetMinX(visible)+HWM_LABEL_MARGIN,fmin(x,CGRectGetMaxX(visible)-HWM_LABEL_MARGIN-size.width));
    return CGPointMake(hwm_pixel(x),hwm_pixel(fmax(top,CGRectGetMinY(visible)+HWM_LABEL_MARGIN)));
}
/* Hidden: alpha 0 in this frame's transaction. A pill not shown for a second
 * leaves the window list, as every pill does once the zoom returns. */
static bool hwm_label_hide(HWMLabel *l,double now,bool retire)
{
    bool ok=true,ordered=false;
    for(int f=0;f<2;f++) {
        HWMLabelFace *face=&l->faces[f];
        if(hwm_label_busy(l,f)) continue;
        if(face->ordered && face->alpha_sent!=0) ok=hwm_label_alpha(face,0) && ok;
        ordered=ordered || face->ordered;
    }
    // Its window can be raised, or change level, unseen: order again before showing.
    if(l->visible) { l->visible=false; ++l->order_gen; }
    if(ordered && !hwm_label_running(l) && (retire || now-l->seen>1)) hwm_label_start(l,HWM_LABEL_RETIRE,-1,-1,NULL,CGPointZero);
    return ok;
}
/* A label for `wid`: a free one, else the one least recently shown that no
 * window on screen holds this frame. */
static HWMLabel *hwm_label_claim(uint32_t wid,double now,bool *ok)
{
    HWMLabel *best=NULL;
    for(int i=0;i<HWM_LABELS;i++) {
        HWMLabel *l=&hwm_labels[i];
        if(l->claimed || hwm_label_running(l)) continue;
        if(!l->wid) { best=l; break; }
        if(!best || l->seen<best->seen) best=l;
    }
    if(!best) return NULL;
    if(best->wid) *ok=hwm_label_hide(best,now,false) && *ok;
    else best->front=-1; // Never used: no face drawn yet.
    best->wid=wid; best->claimed=true; best->visible=false; best->paint_failed=best->order_failed=0; ++best->order_gen;
    return best;
}
/* `top`: the highest a pill may sit, below the band where a click is still
 * the window's own title bar, so a click on a name always means its window. */
typedef struct { uint32_t wid; CGRect frame; double top; pid_t pid; char text[HWM_LABEL_TEXT]; bool iconOnly; } HWMLabelTarget;
static bool hwm_label_show(HWMLabel *l,const HWMLabelTarget *t,CGRect screen,double alpha,double now)
{
    CGRect visible=CGRectIntersection(t->frame,screen);
    double room=CGRectIsNull(visible) ? 0 : fmin(HWM_LABEL_MAX_WIDTH,visible.size.width-2*HWM_LABEL_MARGIN);
    double top=CGRectIsNull(visible) ? 0 : fmax(t->top,CGRectGetMinY(visible)+HWM_LABEL_MARGIN);
    if(room<HWM_LABEL_HEIGHT || CGRectIsNull(visible) || top+HWM_LABEL_HEIGHT+HWM_LABEL_MARGIN>CGRectGetMaxY(visible) || !t->text[0])
        return hwm_label_hide(l,now,false);
    l->seen=now;
    HWMLabelContent want; memcpy(want.text,t->text,sizeof(want.text)); want.pid=t->pid; want.iconOnly=t->iconOnly;
    want.limit=fmax(HWM_LABEL_HEIGHT,floor(room/HWM_LABEL_STEP)*HWM_LABEL_STEP);
    bool ok=true;
    int f=l->front;
    HWMLabelFace *front=f>=0 ? &l->faces[f] : NULL;
    CGPoint origin=hwm_label_origin(visible,top,front && front->painted ? front->size : CGSizeMake(want.limit,HWM_LABEL_HEIGHT));
    if(!hwm_label_running(l)) {
        bool fits=front && hwm_label_fits(front,&want),current=front && front->ordered && front->order_gen==l->order_gen;
        if(!(fits && current)) {
            int b=f<0 ? 0 : 1-f; HWMLabelFace *back=&l->faces[b];
            if(hwm_label_fits(back,&want) && back->ordered && back->order_gen==l->order_gen) {
                // The new face is shown below; the old one leaves in the same transaction.
                if(front) ok=hwm_label_alpha(front,0) && ok;
                l->front=b;
            } else if(fits) {
                if(!(l->order_failed>0 && now-l->order_failed<1)) hwm_label_start(l,HWM_LABEL_ORDER,-1,l->visible ? f : -1,NULL,origin);
            } else if(!hwm_label_paint_blocked(l,&want,now)) hwm_label_start(l,HWM_LABEL_PAINT,b,-1,&want,origin);
        }
    }
    /* The pill on screen. One that no longer fits (old words, or too wide
     * for a narrowing window) stays only while the one replacing it is
     * painted; once that has failed, nothing beats a wrong pill. */
    f=l->front; front=f>=0 ? &l->faces[f] : NULL;
    bool replacing=atomic_load_explicit(&l->running,memory_order_acquire)==HWM_LABEL_PAINT,shown=false;
    /* An old face too wide for what shows of the window stays in place but
     * unseen while its replacement paints: a window narrowing faster than
     * paints land (panned off an edge, a quick pinch) left it spilling over
     * its neighbour for as long as the motion lasted. */
    bool overflow=replacing && front && front->size.width>room+.5;
    if(front && front->painted && front->ordered && front->order_gen==l->order_gen &&
       !hwm_label_busy(l,f) && ((replacing && front->drawn.pid==want.pid) || hwm_label_fits(front,&want))) {
        CGPoint at=hwm_label_origin(visible,top,front->size);
        if(!CGPointEqualToPoint(at,front->placed)) {
            bool placed=scripting_addition_set_plane_transform_xy(front->id,at.x,at.y,1,1);
            front->placed=placed ? at : CGPointMake(NAN,NAN); ok=placed && ok;
        }
        ok=hwm_label_alpha(front,overflow ? 0 : alpha) && ok;
        shown=alpha>0;
    } else if(front && front->ordered && !hwm_label_busy(l,f) && front->alpha_sent!=0) ok=hwm_label_alpha(front,0) && ok;
    if(f>=0 && !hwm_label_busy(l,1-f) && l->faces[1-f].ordered && l->faces[1-f].alpha_sent!=0) ok=hwm_label_alpha(&l->faces[1-f],0) && ok;
    if(shown) l->visible=true;
    else if(l->visible) { l->visible=false; ++l->order_gen; }
    return ok;
}
/* Unknown alphas and positions after a rejected transaction: send them all again. */
static void hwm_plane_labels_batch_failed(void)
{
    for(int i=0;i<HWM_LABELS;i++) for(int f=0;f<2;f++) if(!hwm_label_busy(&hwm_labels[i],f)) {
        hwm_labels[i].faces[f].alpha_sent=-1; hwm_labels[i].faces[f].placed=CGPointMake(NAN,NAN);
    }
}
/* Show a pill on each target window at `alpha`; hide the rest. Returns true
 * while WindowServer work is still in flight. */
static bool hwm_plane_labels_present(const HWMLabelTarget *targets,size_t count,CGRect screen,double alpha,double now)
{
    for(int i=0;i<HWM_LABELS;i++) { hwm_label_collect(&hwm_labels[i],now); hwm_labels[i].claimed=false; }
    if(!(alpha>0)) count=0;
    if(count>HWM_LABELS) count=HWM_LABELS;
    HWMLabel *assigned[HWM_LABELS]={0};
    bool ok=true;
    hwm_batch_begin_plane();
    // Labels already naming a window keep it; the rest are handed out after.
    for(size_t t=0;t<count;t++) for(int i=0;i<HWM_LABELS;i++) if(hwm_labels[i].wid==targets[t].wid) {
        assigned[t]=&hwm_labels[i]; hwm_labels[i].claimed=true; break;
    }
    for(size_t t=0;t<count;t++) if(!assigned[t]) assigned[t]=hwm_label_claim(targets[t].wid,now,&ok);
    for(size_t t=0;t<count;t++) if(assigned[t]) ok=hwm_label_show(assigned[t],&targets[t],screen,alpha,now) && ok;
    for(int i=0;i<HWM_LABELS;i++) if(!hwm_labels[i].claimed && hwm_labels[i].wid) ok=hwm_label_hide(&hwm_labels[i],now,!(alpha>0)) && ok;
    hwm_batch_end();
    if(!ok || !hwm_backend_ok) hwm_plane_labels_batch_failed();
    bool running=false;
    for(int i=0;i<HWM_LABELS;i++) running=running || hwm_label_running(&hwm_labels[i]);
    return running;
}
/* WindowServer reports the window reordered (raised, say): put its pill back
 * directly above it. Runs on the event loop, like every frame. */
static void hwm_plane_labels_ordered(uint32_t wid)
{
    for(int i=0;wid && i<HWM_LABELS;i++) {
        HWMLabel *l=&hwm_labels[i];
        if(l->wid!=wid) continue;
        // A job in flight would race this; the pill is ordered afresh once it lands.
        if(hwm_label_running(l)) { ++l->order_gen; return; }
        int level=-1,sub_level=0;
        for(int pass=0;pass<2;pass++) {
            int f=l->front>=0 ? (pass ? l->front : 1-l->front) : pass;
            HWMLabelFace *face=&l->faces[f];
            if(!face->ordered || face->order_gen!=l->order_gen) continue;
            if(level<0) { level=window_level(wid); sub_level=window_sub_level(wid); }
            face->ordered=hwm_label_order(face,wid,level,sub_level,false);
            if(!face->ordered) face->alpha_sent=-1;
        }
        return;
    }
}

#ifndef HWM_LABELS_CORE_ONLY
/* What a window's pill says: its title, or its application's name until the
 * title arrives (or when it has none). Titles are fetched off this thread. */
static bool hwm_plane_label_text(struct window *w,double now,char *out,size_t size,bool compact)
{
    bool stale=false;
    NSString *title=hwm_ax_title_peek_window(w->id,w->ref,&stale);
    /* A window retitling itself several times a second (a progress count, a
     * spinner, unread badges) is read and repainted at most twice a second;
     * a wake brings the latest title once the half second is up. */
    static struct { uint32_t wid; double at; bool wake; } fetched[HWM_LABELS*2];
    int slot=-1,oldest=0;
    for(int i=0;i<HWM_LABELS*2;i++) {
        if(fetched[i].wid==w->id) { slot=i; break; }
        if(fetched[i].at<fetched[oldest].at) oldest=i;
    }
    if(title && stale && slot>=0 && now-fetched[slot].at<.5) {
        double wait=.5-(now-fetched[slot].at)+.01;
        if(!fetched[slot].wake) {
            fetched[slot].wake=true;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(wait*NSEC_PER_SEC)),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ hwm_wake(); });
        }
    } else if(!title || stale) {
        if(slot<0) { slot=oldest; fetched[slot].wid=w->id; }
        fetched[slot].at=now; fetched[slot].wake=false;
        title=hwm_ax_title(w->id,w->ref,title ?: @"",now,^(uint32_t wid,NSString *fetched_title) { (void)wid; (void)fetched_title; hwm_wake(); });
    }
    if(title.length) {
        if(compact && w->application->name) {
            NSString *app=@(w->application->name);
            // Browser and editor titles commonly repeat the app name.
            for(NSString *separator in @[@" — ",@" – ",@" - ",@" | "]) {
                NSString *suffix=[separator stringByAppendingString:app];
                if([title hasSuffix:suffix] && title.length>suffix.length) {
                    title=[title substringToIndex:title.length-suffix.length]; break;
                }
                if([title hasPrefix:[app stringByAppendingString:separator]] && title.length>suffix.length) {
                    title=[title substringFromIndex:suffix.length]; break;
                }
            }
            if(title.length>34) {
                NSRange left=[title rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,19)];
                NSRange right=[title rangeOfComposedCharacterSequencesForRange:NSMakeRange(title.length-13,13)];
                title=[NSString stringWithFormat:@"%@…%@",[title substringWithRange:left],[title substringWithRange:right]];
            }
        }
        if(title.length>150) title=[title substringWithRange:[title rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,150)]];
        if([title getCString:out maxLength:size encoding:NSUTF8StringEncoding] && out[0]) return true;
    }
    const char *name=w->application ? w->application->name : NULL;
    if(!name || !name[0]) return false;
    strlcpy(out,name,size);
    return true;
}
static bool hwm_plane_label_eligible(struct window *w)
{
    return w && w->id!=hwm_drag_window && w->id!=hwm_edge_window && !w->strip_close_ghost && !w->strip_close_pending &&
           !w->strip_offscreen && !hwm_workflow_tab_hidden(w) && w->application && !w->application->is_hidden &&
           window_manager_is_window_eligible(w) && !window_check_flag(w,WINDOW_FULLSCREEN) && !window_check_flag(w,WINDOW_MINIMIZE);
}
static bool hwm_plane_labels_tick(struct view *view,double now)
{
    static HWMLabelTarget targets[HWM_LABELS];
    size_t count=0;
    double alpha=hwm_paused || hwm_suspended || hwm_overview_active ? 0 : hwm_plane_labels_alpha(hwm_plane_scale);
    bool marksOnly=alpha<=0 && hwm_label_zoom>0 && !hwm_paused && !hwm_suspended && !hwm_overview_active && hwm_group_any_marked();
    if(marksOnly) alpha=1;
    CGRect screen=hwm_screen(view);
    if(alpha>0) {
        /* Select from the whole viewport, not the first 32 tree entries.
         * The fixed pool bounds WindowServer resources; focused and hovered
         * windows win, followed by windows with more visible area. */
        struct { struct window *window; CGRect frame; double score; bool hovered; } selected[HWM_LABELS];
        CGPoint cursor=CGPointMake(NAN,NAN);
        // Only the leading labels need full titles while sweeping. Their
        // surfaces still move in the same transaction as the windows.
        bool fast=hwm_plane_gesture.active && hypot(hwm_pan_raw_x-hwm_rendered_offset,hwm_pan_raw_y-hwm_rendered_camera_y)*hwm_plane_scale>12;
        bool compact=hwm_plane_scale<.45 || fast;
        if(compact && !fast && !hwm_camera_animating) SLSGetCurrentCursorLocation(g_connection,&cursor);
        for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) {
            for(int j=0;j<n->window_count;j++) {
                struct window *w=hwm_tile(n->window_list[j]);
                if(!hwm_plane_label_eligible(w) || (marksOnly && !hwm_group_is_marked(w->id))) continue;
                CGRect frame=hwm_feedback_plane_frame(view,w);
                if(CGRectIsNull(frame) || !CGRectIntersectsRect(frame,screen)) continue;
                CGRect visible=CGRectIntersection(frame,screen);
                bool hovered=CGRectContainsPoint(visible,cursor);
                double score=visible.size.width*visible.size.height;
                if(hwm_group_is_marked(w->id)) score+=5e14;
                if(w->id==g_window_manager.focused_window_id) score+=1e15;
                if(hovered) score+=2e15;
                size_t pos=count;
                while(pos>0 && selected[pos-1].score<score) --pos;
                if(pos>=HWM_LABELS) continue;
                size_t end=count<HWM_LABELS ? count : HWM_LABELS-1;
                for(size_t k=end;k>pos;k--) selected[k]=selected[k-1];
                selected[pos]=(__typeof__(selected[0])){w,frame,score,hovered};
                if(count<HWM_LABELS) ++count;
            }
        }
        size_t used=0; CGRect occupied[HWM_LABELS];
        for(size_t i=0;i<count;i++) {
            struct window *w=selected[i].window;
            HWMLabelTarget *t=&targets[used];
            // Keep the name for a missing icon. Hover always gets the full title.
            t->iconOnly=hwm_plane_scale<.2 && !selected[i].hovered && !hwm_group_is_marked(w->id);
            if((t->iconOnly || fast) && w->application->name && w->application->name[0])
                strlcpy(t->text,w->application->name,sizeof(t->text));
            else if(!hwm_plane_label_text(w,now,t->text,sizeof(t->text),compact && !selected[i].hovered)) continue;
            if(hwm_group_is_marked(w->id)) {
                size_t length=strlen(t->text);
                while(length>sizeof(t->text)-5) {
                    --length;
                    while(length>0 && ((unsigned char)t->text[length]&0xc0)==0x80) --length;
                }
                memmove(t->text+4,t->text,length);
                memcpy(t->text,"✓ ",4); t->text[length+4]=0;
            }
            t->wid=w->id; t->frame=selected[i].frame;
            t->top=CGRectGetMinY(t->frame)+fmax(8,32*hwm_plane_scale)+4;
            t->pid=w->application->pid;
            if(compact) {
                CGRect visible=CGRectIntersection(t->frame,screen);
                double room=fmin(HWM_LABEL_MAX_WIDTH,visible.size.width-2*HWM_LABEL_MARGIN);
                double top=fmax(t->top,CGRectGetMinY(visible)+HWM_LABEL_MARGIN);
                if(room<HWM_LABEL_HEIGHT || top+HWM_LABEL_HEIGHT+HWM_LABEL_MARGIN>CGRectGetMaxY(visible)) continue;
                double width=t->iconOnly ? HWM_LABEL_HEIGHT : fmin(room,44+strlen(t->text)*8);
                CGPoint origin=hwm_label_origin(visible,t->top,CGSizeMake(width,HWM_LABEL_HEIGHT));
                CGRect box=CGRectInset(CGRectMake(origin.x,origin.y,width,HWM_LABEL_HEIGHT),-3,-3);
                bool collision=false;
                for(size_t j=0;j<used;j++) if(CGRectIntersectsRect(box,occupied[j])) { collision=true; break; }
                if(collision && !selected[i].hovered && w->id!=g_window_manager.focused_window_id) continue;
                occupied[used]=box;
            }
            ++used;
        }
        count=used;
    }
    else {
        // Nothing to show and nothing on screen: skip the walk entirely.
        bool any=false;
        // A running job owns its faces, so it is asked about first.
        for(int i=0;i<HWM_LABELS && !any;i++) any=hwm_labels[i].wid && (hwm_label_running(&hwm_labels[i]) || hwm_labels[i].faces[0].ordered || hwm_labels[i].faces[1].ordered);
        if(!any) return false;
    }
    return hwm_plane_labels_present(targets,count,screen,alpha,now);
}
/* Its title changed: fetch it afresh, at once if its pill is on screen. */
static void hwm_plane_labels_title_changed(struct window *w)
{
    hwm_ax_title_expire(w->id);
    for(int i=0;i<HWM_LABELS;i++) if(hwm_labels[i].wid==w->id && hwm_labels[i].visible) { hwm_wake(); return; }
}
#endif
