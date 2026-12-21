/* Click-through snap proposal. Moving one is a helper transform in the
 * windows' own packet, never a redraw. A new landing size or new seams are
 * painted off the frame thread into the one of two surfaces nobody sees: a
 * window-sized Retina paint waits for WindowServer to take it, and on the
 * frame thread that stalled the first frames of every drag beside a
 * neighbour. Until it lands, the surface on screen is stretched to the new
 * proposal, as it already is while the proposal springs into place.
 *
 * Docking seams take a surface only as large as the seams themselves. A
 * window sliding along a neighbour it only partly shares an edge with
 * changes the seam's length every frame; on a window-sized surface each of
 * those was a full Retina repaint plus WindowServer taking the surface, one
 * after another for as long as the slide lasted. A seam's own strip is a
 * few percent of that. */
#include <stdatomic.h>
#include "plane_tile_geometry.h"
#define HWM_PREVIEW_LABEL 48
#ifndef HWM_PREVIEW_SCHEDULE
#define HWM_PREVIEW_SCHEDULE(work) dispatch_async_f(hwm_preview_queue(),NULL,work)
static dispatch_queue_t hwm_preview_queue(void)
{
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("dev.tana2d.preview",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0)); });
    return queue;
}
#endif
/* One seam: a line between two canvas points, top-down. */
typedef struct { double x1,y1,x2,y2; } HWMPreviewSegment;
/* What a surface shows. Snap mode draws only docking seams; the held window
 * already sits at its landing, so tinting it would only muddy the
 * application's content. */
#define HWM_PREVIEW_SLOTS 100
typedef struct {
    bool snap,tile,split;
    CGRect slots[HWM_PREVIEW_SLOTS];  // Split columns, relative to the surface's top-left.
    size_t slot_count,moving_slot;
    char labels[HWM_PREVIEW_SLOTS][HWM_PREVIEW_LABEL];
    HWMPreviewSegment segments[HWM_PLANE_SNAP_SEAMS]; // Relative to the surface's top-left.
    size_t segment_count;
    double line,color[4];
} HWMPreviewContent;
typedef struct {
    uint32_t id;
    CGContextRef context;
    CGSize room,canvas;     // Surface size, and the proposal drawn at its top-left.
    HWMPreviewContent drawn;
    bool painted,ordered;
    unsigned scale_generation;
    double alpha_sent;
} HWMPreviewSurface;
typedef struct { int surface; CGSize canvas; HWMPreviewContent content; double scale; unsigned scale_generation; CGPoint origin; } HWMPreviewPaint;
static HWMPreviewSurface hwm_preview_surfaces[2]={{.alpha_sent=-1},{.alpha_sent=-1}};
static int hwm_preview_front=-1;
static HWMPreviewPaint hwm_preview_job;
static _Atomic int hwm_preview_painting=-1;
static _Atomic bool hwm_preview_painted;
static HWMPreviewSurface *hwm_preview_surface(void) { return &hwm_preview_surfaces[hwm_preview_front<0 ? 0 : hwm_preview_front]; }
#define hwm_preview_id (hwm_preview_surface()->id)
static bool hwm_preview_ordered;
static bool hwm_preview_snap_mode,hwm_preview_tile_mode,hwm_preview_split_mode;
/* A split arrangement the pointer may choose next (hwm_preview_split_ahead). */
static HWMPreviewContent hwm_preview_ahead;
static CGSize hwm_preview_ahead_canvas;
static bool hwm_preview_ahead_set;
static CGRect hwm_preview_split_slots[HWM_PREVIEW_SLOTS];
static size_t hwm_preview_split_count,hwm_preview_split_moving;
static char hwm_preview_split_labels[HWM_PREVIEW_SLOTS][HWM_PREVIEW_LABEL];
static HWMPreviewSegment hwm_preview_segments[HWM_PLANE_SNAP_SEAMS];
static size_t hwm_preview_seam_count;
static double hwm_preview_line;
static _Atomic uint64_t hwm_preview_draws;
static uint64_t hwm_preview_moves;
static bool hwm_preview_busy(int s) { return atomic_load_explicit(&hwm_preview_painting,memory_order_acquire)==s; }
static void hwm_preview_order_out(HWMPreviewSurface *s)
{
    if(s->id && s->ordered) SLSOrderWindow(g_connection,s->id,0,0);
    s->ordered=false; s->alpha_sent=-1;
}
static void hwm_preview_hide(void)
{
    if(!hwm_preview_visible || hwm_preview_hiding) return;
    hwm_preview_alpha_from=hwm_preview_alpha;
    hwm_preview_alpha_start=hwm_now(); hwm_preview_hiding=true; hwm_wake();
}
static void hwm_preview_hide_immediately(void)
{
    hwm_preview_visible=false; hwm_preview_hiding=false; hwm_preview_alpha=0; hwm_preview_ahead_set=false;
    // The surface being painted was never shown and is left to its painter.
    for(int i=0;i<2;i++) if(!hwm_preview_busy(i)) hwm_preview_order_out(&hwm_preview_surfaces[i]);
    hwm_preview_ordered=false;
}
/* A seam sits in the gutter between the two windows and spans exactly the
 * edge they share. A soft halo keeps it legible on light and dark content. */
static double hwm_preview_seam_width(double gutter) { return fmin(4,fmax(2.5,gutter*.45)); }
/* How far a seam's halo and antialiasing reach past its line. */
static double hwm_preview_seam_reach(double line) { return (line+6)*.5+1; }
static double hwm_preview_margin(double gutter)
{
    return ceil(gutter*.5+hwm_preview_seam_reach(hwm_preview_seam_width(gutter)));
}
/* Each seam as a line in the docked window's own top-down points: the middle
 * of the gutter beside the edge, inset a little from the ends of the span. */
static size_t hwm_preview_seam_segments(CGSize window,const HWMPlaneSnapSeam *seams,size_t count,double gutter,HWMPreviewSegment *out)
{
    size_t n=0;
    for(size_t i=0;seams && i<count && n<HWM_PLANE_SNAP_SEAMS;i++) {
        double length=seams[i].to-seams[i].from;
        if(!(length>0) || !isfinite(length)) continue;
        double inset=fmin(8,length*.15),from=seams[i].from+inset,to=seams[i].to-inset;
        if(seams[i].edge<2) {
            double x=seams[i].edge==0 ? window.width+gutter*.5 : -gutter*.5;
            out[n++]=(HWMPreviewSegment){x,from,x,to};
        } else {
            double y=seams[i].edge==2 ? window.height+gutter*.5 : -gutter*.5;
            out[n++]=(HWMPreviewSegment){from,y,to,y};
        }
    }
    return n;
}
static void hwm_preview_stroke_segments(CGContextRef context,CGSize size,const HWMPreviewSegment *segments,size_t count,double line,const double c[4])
{
    CGContextSetLineCap(context,kCGLineCapRound);
    for(int pass=0;pass<2;pass++) {
        if(pass==0) { CGContextSetRGBStrokeColor(context,c[0],c[1],c[2],.28); CGContextSetLineWidth(context,line+6); }
        else { CGContextSetRGBStrokeColor(context,c[0],c[1],c[2],1); CGContextSetLineWidth(context,line); }
        for(size_t i=0;i<count;i++) { // Top-down points; CGContext is bottom-up.
            CGContextMoveToPoint(context,segments[i].x1,size.height-segments[i].y1);
            CGContextAddLineToPoint(context,segments[i].x2,size.height-segments[i].y2);
        }
        CGContextStrokePath(context);
    }
}
/* The seams of a docked window drawn around it, `size` being the window plus
 * hwm_preview_margin on every side. */
static void __attribute__((unused)) hwm_preview_draw_seams(CGContextRef context,CGSize size,const HWMPlaneSnapSeam *seams,size_t count,double gutter,bool full)
{
    (void)full; // Each paint is a whole surface the painter owns.
    CGContextClearRect(context,CGRectMake(0,0,size.width,size.height));
    double margin=hwm_preview_margin(gutter);
    HWMPreviewSegment segments[HWM_PLANE_SNAP_SEAMS];
    size_t n=hwm_preview_seam_segments(CGSizeMake(size.width-2*margin,size.height-2*margin),seams,count,gutter,segments);
    for(size_t i=0;i<n;i++) { segments[i].x1+=margin; segments[i].x2+=margin; segments[i].y1+=margin; segments[i].y2+=margin; }
    hwm_preview_stroke_segments(context,size,segments,n,hwm_preview_seam_width(gutter),hwm_border_active);
}
static void hwm_preview_draw(CGContextRef context,CGSize size)
{
    CGRect local=CGRectMake(0,0,size.width,size.height);
    CGContextClearRect(context,local);
    CGFloat radius=fmin(12,fmin(size.width,size.height)*.12);
    CGPathRef path=CGPathCreateWithRoundedRect(CGRectInset(local,2,2),radius,radius,NULL);
    CGContextSetRGBFillColor(context,.16,.48,1,.20);
    CGContextSetRGBStrokeColor(context,.22,.58,1,.95);
    CGContextSetLineWidth(context,2);
    CGContextAddPath(context,path); CGContextDrawPath(context,kCGPathFillStroke);
    CGPathRelease(path);
}
static void hwm_preview_draw_tile_label(CGContextRef context,CGSize size,NSString *label)
{
    hwm_preview_draw(context,size);
    if(size.width<110 || size.height<48 || !label.length) return;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:context flipped:NO]];
    NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
                          NSForegroundColorAttributeName:NSColor.whiteColor};
    NSSize text=[label sizeWithAttributes:attrs];
    if(text.width+20>size.width) {
        label=@"Release to tile";
        attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName:NSColor.whiteColor};
        text=[label sizeWithAttributes:attrs];
    }
    if(text.width+20>size.width) { [NSGraphicsContext restoreGraphicsState]; return; }
    NSRect pill=NSMakeRect((size.width-text.width-20)*.5,size.height-36,text.width+20,26);
    [[NSColor colorWithWhite:.10 alpha:.94] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8] fill];
    [label drawAtPoint:NSMakePoint(pill.origin.x+10,pill.origin.y+6) withAttributes:attrs];
    [NSGraphicsContext restoreGraphicsState];
}
static void hwm_preview_draw_tile(CGContextRef context,CGSize size)
{
    hwm_preview_draw_tile_label(context,size,@"Release to tile beside");
}
/* One column of a split proposal. The held window's column is the strong
 * one, named after its application with what releasing does; the others are
 * quieter dashed outlines named after the application that will be there. */
static void hwm_preview_draw_slot(CGContextRef context,CGSize size,bool moving,const char *label)
{
    CGRect local=CGRectMake(0,0,size.width,size.height);
    CGFloat line=moving?3:1.5,radius=fmin(12,fmin(size.width,size.height)*.12);
    CGPathRef path=CGPathCreateWithRoundedRect(CGRectInset(local,line*.5+1,line*.5+1),radius,radius,NULL);
    CGContextSaveGState(context);
    if(moving) { CGContextSetRGBFillColor(context,.16,.48,1,.30); CGContextSetRGBStrokeColor(context,.36,.64,1,1); }
    else {
        CGContextSetRGBFillColor(context,.16,.48,1,.12); CGContextSetRGBStrokeColor(context,.36,.64,1,.7);
        CGFloat dash[]={7,5}; CGContextSetLineDash(context,0,dash,2);
    }
    CGContextSetLineWidth(context,line);
    CGContextAddPath(context,path); CGContextDrawPath(context,kCGPathFillStroke);
    CGContextRestoreGState(context);
    CGPathRelease(path);
    NSString *name=label && *label ? [NSString stringWithUTF8String:label] : nil;
    if(!name.length) return;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:context flipped:NO]];
    NSDictionary *title=@{NSFontAttributeName:[NSFont systemFontOfSize:moving?14:12 weight:moving?NSFontWeightSemibold:NSFontWeightMedium],
                          NSForegroundColorAttributeName:[NSColor colorWithWhite:1 alpha:moving?1:.9]};
    NSDictionary *note=@{NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightRegular],
                         NSForegroundColorAttributeName:[NSColor colorWithWhite:1 alpha:.78]};
    NSString *hint=moving?@"Release to tile  ·  ⌘ to move freely":nil;
    NSSize a=[name sizeWithAttributes:title],b=hint?[hint sizeWithAttributes:note]:NSZeroSize;
    if(hint && b.width+36>size.width) {
        hint=@"Release to tile"; b=[hint sizeWithAttributes:note];
    }
    CGFloat width=ceil(fmax(a.width,b.width))+24,height=ceil(a.height+(hint?b.height+1:0))+12;
    if(width>size.width-12 || height>size.height-12) {
        hint=nil; width=ceil(a.width)+24; height=ceil(a.height)+12; // Too small for the hint: the name alone.
    }
    if(width<=size.width-12 && height<=size.height-12) {
        NSRect pill=NSMakeRect(round((size.width-width)*.5),round((size.height-height)*.5),width,height);
        [[NSColor colorWithWhite:.08 alpha:moving?.92:.62] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:9 yRadius:9] fill];
        CGFloat y=NSMaxY(pill)-6-a.height;
        [name drawAtPoint:NSMakePoint(round(NSMidX(pill)-a.width*.5),y) withAttributes:title];
        if(hint) [hint drawAtPoint:NSMakePoint(round(NSMidX(pill)-b.width*.5),y-1-b.height) withAttributes:note];
    }
    [NSGraphicsContext restoreGraphicsState];
}
static void hwm_preview_draw_split(CGContextRef context,CGSize size,const CGRect *slots,size_t count,size_t moving,
                                   const char (*labels)[HWM_PREVIEW_LABEL])
{
    for(size_t i=0;i<count;i++) {
        CGRect r=slots[i];
        CGContextSaveGState(context);
        CGContextTranslateCTM(context,r.origin.x,size.height-CGRectGetMaxY(r));
        hwm_preview_draw_slot(context,r.size,i==moving,labels?labels[i]:NULL);
        CGContextRestoreGState(context);
    }
}
static HWMPreviewContent hwm_preview_wanted(void)
{
    HWMPreviewContent c={.snap=hwm_preview_snap_mode,.tile=hwm_preview_tile_mode,.split=hwm_preview_split_mode};
    if(c.split) {
        c.slot_count=hwm_preview_split_count; c.moving_slot=hwm_preview_split_moving;
        memcpy(c.slots,hwm_preview_split_slots,sizeof(c.slots)); memcpy(c.labels,hwm_preview_split_labels,sizeof(c.labels));
    }
    if(c.snap) {
        c.segment_count=hwm_preview_seam_count; c.line=hwm_preview_line;
        memcpy(c.segments,hwm_preview_segments,sizeof(c.segments)); memcpy(c.color,hwm_border_active,sizeof(c.color));
    }
    return c;
}
static bool hwm_preview_same(const HWMPreviewContent *a,const HWMPreviewContent *b)
{
    if(a->snap!=b->snap || a->tile!=b->tile || a->split!=b->split) return false;
    if(a->split) {
        if(a->slot_count!=b->slot_count || a->moving_slot!=b->moving_slot) return false;
        for(size_t i=0;i<a->slot_count;i++)
            if(!CGRectEqualToRect(a->slots[i],b->slots[i]) || strcmp(a->labels[i],b->labels[i])) return false;
        return true;
    }
    if(!a->snap) return true;
    if(a->line!=b->line || a->segment_count!=b->segment_count || memcmp(a->color,b->color,sizeof(a->color))) return false;
    for(size_t i=0;i<a->segment_count;i++)
        if(a->segments[i].x1!=b->segments[i].x1 || a->segments[i].y1!=b->segments[i].y1 ||
           a->segments[i].x2!=b->segments[i].x2 || a->segments[i].y2!=b->segments[i].y2) return false;
    return true;
}
static bool hwm_preview_fits(const HWMPreviewSurface *s,CGSize canvas,const HWMPreviewContent *content)
{
    if(!s->painted || !s->id || s->scale_generation!=hwm_surface_scale_generation) return false;
    if(CGSizeEqualToSize(s->canvas,canvas)) return hwm_preview_same(&s->drawn,content);
    // While sliding, stretch a single seam along its length only. Limit
    // the change in the six-point end caps to less than half a point.
    const HWMPreviewContent *old=&s->drawn;
    if(!content->snap || !old->snap || content->segment_count!=1 || old->segment_count!=1 ||
       content->line!=old->line || memcmp(content->color,old->color,sizeof(old->color))) return false;
    HWMPreviewSegment a=old->segments[0],b=content->segments[0];
    if(a.x1==a.x2 && b.x1==b.x2 && a.x1==b.x1 && canvas.width==s->canvas.width)
        return canvas.height>=64 && fabs(canvas.height-s->canvas.height)<=s->canvas.height/16;
    if(a.y1==a.y2 && b.y1==b.y2 && a.y1==b.y1 && canvas.height==s->canvas.height)
        return canvas.width>=64 && fabs(canvas.width-s->canvas.width)<=s->canvas.width/16;
    return false;
}
/* Runs on the preview queue, on a surface nothing else touches meanwhile. */
static bool hwm_preview_paint(const HWMPreviewPaint *job)
{
    HWMPreviewSurface *s=&hwm_preview_surfaces[job->surface];
    s->painted=false;
    if(s->scale_generation!=job->scale_generation) {
        if(s->id) SLSSetWindowResolution(g_connection,s->id,job->scale);
        if(s->context) { CGContextRelease(s->context); s->context=NULL; }
        s->scale_generation=job->scale_generation;
    }
    CGSize canvas=job->canvas;
    // Spare room: the next proposal of a nearby size repaints in place.
    bool fits=s->id && s->context && canvas.width<=s->room.width && canvas.height<=s->room.height &&
              s->room.width<=canvas.width*1.5+64 && s->room.height<=canvas.height*1.5+64;
    CGSize room=fits ? s->room : CGSizeMake(ceil(canvas.width/64)*64,ceil(canvas.height/64)*64);
    if(!fits) {
        CGRect local=CGRectMake(0,0,room.width,room.height); CFTypeRef region=NULL;
        if(CGSNewRegionWithRect(&local,&region)!=kCGErrorSuccess || !region) return false;
        bool ok=true;
        if(!s->id) {
            uint64_t tags=(1ULL<<1)|(1ULL<<9); CFTypeRef empty=CGRegionCreateEmptyRegion();
            ok=empty && SLSNewWindowWithOpaqueShapeAndContext(g_connection,2,region,empty,13,&tags,job->origin.x,job->origin.y,64,&s->id,NULL)==kCGErrorSuccess && s->id;
            if(empty) CFRelease(empty);
            if(ok) {
                sls_window_disable_shadow(s->id);
                SLSSetWindowResolution(g_connection,s->id,job->scale);
                SLSSetWindowOpacity(g_connection,s->id,0);
                SLSSetWindowLevel(g_connection,s->id,3);
            } else s->id=0;
        }
        if(ok && !s->context) s->context=SLWindowContextCreate(g_connection,s->id,0);
        ok=ok && s->context && SLSSetWindowShape(g_connection,s->id,0,0,region)==kCGErrorSuccess &&
           SLSSetMouseEventEnableFlags(g_connection,s->id,false)==kCGErrorSuccess;
        CFRelease(region);
        if(!ok) { s->room=CGSizeZero; return false; }
        s->room=room;
    }
    // The proposal sits at the surface's top-left; the rest stays clear.
    CGContextRef context=s->context;
    CGContextSaveGState(context);
    CGContextClearRect(context,CGRectMake(0,0,room.width,room.height));
    CGContextTranslateCTM(context,0,room.height-canvas.height);
    if(job->content.snap) hwm_preview_stroke_segments(context,canvas,job->content.segments,job->content.segment_count,job->content.line,job->content.color);
    else if(job->content.split) hwm_preview_draw_split(context,canvas,job->content.slots,job->content.slot_count,job->content.moving_slot,job->content.labels);
    else if(job->content.tile) hwm_preview_draw_tile(context,canvas);
    else hwm_preview_draw(context,canvas);
    CGContextRestoreGState(context);
    CGContextFlush(context);
    atomic_fetch_add(&hwm_preview_draws,1);
    s->canvas=canvas; s->drawn=job->content; s->painted=true;
    /* Ordered in now, at alpha 0, so showing it is only an alpha change in
     * the frame's own transaction. */
    if(!s->ordered) {
        SLSSetWindowAlpha(g_connection,s->id,0); s->alpha_sent=0;
        s->ordered=SLSOrderWindow(g_connection,s->id,1,0)==kCGErrorSuccess;
    }
    return true;
}
static void hwm_preview_paint_work(void *unused)
{
    (void)unused;
    hwm_preview_paint(&hwm_preview_job);
    atomic_store_explicit(&hwm_preview_painted,true,memory_order_release);
    hwm_wake();
}
static void hwm_preview_collect(void)
{
    if(atomic_load_explicit(&hwm_preview_painting,memory_order_acquire)<0 ||
       !atomic_load_explicit(&hwm_preview_painted,memory_order_acquire)) return;
    atomic_store_explicit(&hwm_preview_painted,false,memory_order_relaxed);
    atomic_store_explicit(&hwm_preview_painting,-1,memory_order_release);
}
static bool hwm_preview_request(int surface,CGSize canvas,const HWMPreviewContent *content,CGPoint origin)
{
    if(atomic_load_explicit(&hwm_preview_painting,memory_order_acquire)>=0) return false;
    hwm_preview_job=(HWMPreviewPaint){surface,canvas,*content,hwm_surface_scale,hwm_surface_scale_generation,origin};
    atomic_store_explicit(&hwm_preview_painted,false,memory_order_relaxed);
    atomic_store_explicit(&hwm_preview_painting,surface,memory_order_release);
    HWM_PREVIEW_SCHEDULE(hwm_preview_paint_work);
    return true;
}
/* Alpha joins the frame's transaction where the helper supports it. */
static bool hwm_preview_set_alpha(HWMPreviewSurface *s,double alpha)
{
    if(alpha==s->alpha_sent) return true;
    bool ok=scripting_addition_plane_alpha_supported() ? scripting_addition_set_opacity(s->id,(float)alpha,0) :
                                                       SLSSetWindowAlpha(g_connection,s->id,(float)alpha)==kCGErrorSuccess;
    if(ok) s->alpha_sent=alpha;
    return ok;
}
/* While the wanted arrangement is on screen, the arrangement the pointer may
 * choose next is painted into the other surface, so that choosing it is an
 * alpha swap in the frame's own transaction rather than a full-screen paint
 * that WindowServer must first take. */
static void hwm_preview_paint_ahead(void)
{
    if(!hwm_preview_ahead_set || !hwm_preview_split_mode || hwm_preview_hiding || hwm_preview_front<0) return;
    int spare=1-hwm_preview_front;
    if(hwm_preview_busy(spare) || hwm_preview_fits(&hwm_preview_surfaces[spare],hwm_preview_ahead_canvas,&hwm_preview_ahead) ||
       hwm_preview_fits(&hwm_preview_surfaces[hwm_preview_front],hwm_preview_ahead_canvas,&hwm_preview_ahead)) return;
    if(hwm_preview_request(spare,hwm_preview_ahead_canvas,&hwm_preview_ahead,hwm_preview_current.origin))
        hwm_preview_collect(); // Painted already, where painting runs in place.
}
static bool hwm_preview_render(double now)
{
    hwm_preview_collect();
    if(!hwm_preview_visible) return false;
    double fadeTime=hwm_preview_split_mode && !hwm_preview_hiding ? .045 : .08;
    double fade=hwm_motion_scale<=0 || (hwm_preview_snap_mode && !hwm_preview_hiding) ? 1 : (now-hwm_preview_alpha_start)/fadeTime;
    hwm_preview_alpha=hwm_preview_alpha_from+((hwm_preview_hiding?0:1)-hwm_preview_alpha_from)*horizontal_ease(fade);
    if(hwm_preview_hiding && fade>=1) { hwm_preview_hide_immediately(); return false; }
    double span=fmax(.001,(hwm_preview_split_mode?.09:.18)*hwm_motion_scale),elapsed=now-hwm_preview_start;
    double progress=hstrip_spring_progress(elapsed,span);
    CGRect a=hwm_preview_from,b=hwm_preview_target;
    CGRect frame=CGRectMake(a.origin.x+(b.origin.x-a.origin.x)*progress,a.origin.y+(b.origin.y-a.origin.y)*progress,
                            a.size.width+(b.size.width-a.size.width)*progress,a.size.height+(b.size.height-a.size.height)*progress);
    bool active=elapsed<span || fade<1;
    if(!isfinite(frame.origin.x) || !isfinite(frame.origin.y) || !isfinite(frame.size.width) || !isfinite(frame.size.height) ||
       frame.size.width<1 || frame.size.height<1 || frame.size.width>16384 || frame.size.height>16384) {
        hwm_preview_hide_immediately(); return false;
    }
    /* Rasterize once at the landing size; while the proposal grows into
     * place the drawn surface is stretched by the same helper transform
     * packet that moves the windows. */
    CGSize canvas=b.size;
    if(canvas.width<1 || canvas.height<1 || canvas.width>16384 || canvas.height>16384) canvas=frame.size;
    HWMPreviewContent wanted=hwm_preview_wanted();
    int front=hwm_preview_front>=0 && !hwm_preview_busy(hwm_preview_front) && hwm_preview_surfaces[hwm_preview_front].painted ? hwm_preview_front : -1;
    int other=front<0 ? 0 : 1-front;
    int target=front>=0 && hwm_preview_fits(&hwm_preview_surfaces[front],canvas,&wanted) ? front : -1;
    if(target<0 && !hwm_preview_busy(other) && hwm_preview_fits(&hwm_preview_surfaces[other],canvas,&wanted)) target=other;
    if(target<0 && hwm_preview_request(other,canvas,&wanted,frame.origin)) {
        hwm_preview_collect(); // Painted already, where painting runs in place.
        if(!hwm_preview_busy(other) && hwm_preview_fits(&hwm_preview_surfaces[other],canvas,&wanted)) target=other;
    }
    bool owed=target<0;
    if(owed) {
        // Never stretch a cached seam into a full-screen split (or vice versa).
        if(front<0 || !hwm_preview_ordered) return true;
        if(hwm_preview_surfaces[front].drawn.snap!=wanted.snap) {
            hwm_preview_order_out(&hwm_preview_surfaces[front]);
            hwm_preview_ordered=false;
            return true;
        }
        target=front;
    }
    HWMPreviewSurface *s=&hwm_preview_surfaces[target];
    if(target==hwm_preview_front && hwm_preview_ordered && CGRectEqualToRect(frame,hwm_preview_current)) {
        // Pointer samples can arrive several times per frame. Even an empty
        // synchronous batch would wait for the preceding window movement.
        bool ok=true;
        if(s->alpha_sent!=hwm_preview_alpha) {
            hwm_batch_begin_plane(); ok=hwm_preview_set_alpha(s,hwm_preview_alpha); hwm_batch_end_as(true);
        }
        if(!ok || !hwm_backend_ok) { hwm_preview_hide_immediately(); hwm_preview_current=CGRectNull; return false; }
        if(!owed) hwm_preview_paint_ahead();
        return active || owed;
    }
    hwm_batch_begin_plane();
    bool ok=s->ordered || (SLSSetWindowAlpha(g_connection,s->id,0)==kCGErrorSuccess &&
                           (s->alpha_sent=0, s->ordered=SLSOrderWindow(g_connection,s->id,1,0)==kCGErrorSuccess));
    ok=ok && scripting_addition_set_plane_transform_xy(s->id,frame.origin.x,frame.origin.y,
                                                       frame.size.width/s->canvas.width,frame.size.height/s->canvas.height);
    if(ok) { ++hwm_preview_moves; ok=hwm_preview_set_alpha(s,hwm_preview_alpha); }
    // The surface it replaces goes in the same transaction.
    if(ok && hwm_preview_front>=0 && hwm_preview_front!=target) {
        HWMPreviewSurface *old=&hwm_preview_surfaces[hwm_preview_front];
        if(old->ordered && !hwm_preview_busy(hwm_preview_front)) ok=hwm_preview_set_alpha(old,0);
    }
    hwm_batch_end_as(true);
    hwm_preview_front=target;
    if(!ok || !hwm_backend_ok) { hwm_preview_hide_immediately(); hwm_preview_current=CGRectNull; return false; }
    hwm_preview_current=frame; hwm_preview_ordered=true;
    if(!owed) hwm_preview_paint_ahead();
    return active || owed;
}
static void hwm_preview_show(CGRect target,CGRect start,bool animate)
{
    hwm_preview_snap_mode=false; hwm_preview_tile_mode=false; hwm_preview_split_mode=false; hwm_preview_ahead_set=false;
    if(hwm_preview_visible && !hwm_preview_hiding && CGRectEqualToRect(target,hwm_preview_target)) return;
    double now=hwm_now();
    if(hwm_preview_visible && !hwm_preview_hiding && !animate) {
        hwm_preview_from=hwm_preview_target=target;
        hwm_preview_start=now-1; hwm_wake(); return;
    }
    hwm_preview_alpha_from=hwm_preview_visible?hwm_preview_alpha:0;
    hwm_preview_alpha_start=now; hwm_preview_hiding=false;
    hwm_preview_from=animate?(hwm_preview_visible?hwm_preview_current:start):target;
    if(!hwm_preview_visible) hwm_preview_current=CGRectNull;
    hwm_preview_target=target; hwm_preview_start=animate?now:now-1;
    hwm_preview_visible=true; hwm_wake();
}
/* frame is the docked window. The surface covers the seams only, each in the
 * gutter between the two windows rather than over either. Its content is
 * relative to the seams, so a landing that only moves paints nothing. */
static void hwm_preview_snap_show(CGRect frame,const HWMPlaneSnapSeam *seams,size_t count,double gutter)
{
    if(!isfinite(gutter) || gutter<0) gutter=0;
    double line=hwm_preview_seam_width(gutter),reach=hwm_preview_seam_reach(line);
    HWMPreviewSegment segments[HWM_PLANE_SNAP_SEAMS];
    size_t n=hwm_preview_seam_segments(frame.size,seams,count,gutter,segments);
    CGRect box=CGRectNull;
    for(size_t i=0;i<n;i++)
        box=CGRectUnion(box,CGRectMake(fmin(segments[i].x1,segments[i].x2)-reach,fmin(segments[i].y1,segments[i].y2)-reach,
                                       fabs(segments[i].x2-segments[i].x1)+2*reach,fabs(segments[i].y2-segments[i].y1)+2*reach));
    if(!n || CGRectIsNull(box)) { hwm_preview_hide(); return; }
    box=CGRectIntegral(box);
    for(size_t i=0;i<n;i++) {
        segments[i].x1-=box.origin.x; segments[i].x2-=box.origin.x;
        segments[i].y1-=box.origin.y; segments[i].y2-=box.origin.y;
    }
    CGRect target=CGRectOffset(box,frame.origin.x,frame.origin.y);
    hwm_preview_show(target,target,false);
    hwm_preview_snap_mode=true; hwm_preview_line=line; hwm_preview_seam_count=n;
    memcpy(hwm_preview_segments,segments,n*sizeof(*segments));
    // Present alongside the accepted pointer sample, without waiting a tick.
    hwm_preview_render(hwm_now());
}

static void __attribute__((unused)) hwm_preview_tile_show(CGRect target)
{
    hwm_preview_show(target,CGRectInset(target,4,4),true);
    hwm_preview_tile_mode=true;
}

/* One click-through surface shows every final column. Its content is
 * relative to the block, so translating a proposal does not repaint it. */
static CGRect hwm_preview_split_content(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL],HWMPreviewContent *out)
{
    if(count>HWM_PREVIEW_SLOTS) count=HWM_PREVIEW_SLOTS;
    CGRect whole=slots[0];
    for(size_t i=1;i<count;i++) whole=CGRectUnion(whole,slots[i]);
    *out=(HWMPreviewContent){.tile=true,.split=true,.slot_count=count,.moving_slot=moving<count ? moving : 0};
    for(size_t i=0;i<count;i++) {
        out->slots[i]=CGRectOffset(slots[i],-whole.origin.x,-whole.origin.y);
        if(labels) snprintf(out->labels[i],HWM_PREVIEW_LABEL,"%s",labels[i]);
    }
    return whole;
}
/* Use the second half of a deliberate pause to paint the first choice.
 * Only the spare surface is touched, at zero alpha. This never opens an
 * offer and never delays a seam already on screen. */
static void hwm_preview_split_prepare(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL])
{
    if(hwm_preview_visible || atomic_load(&hwm_preview_painting)>=0) return;
    HWMPreviewContent content;
    CGRect whole=hwm_preview_split_content(slots,count,moving,labels,&content);
    if(whole.size.width<1 || whole.size.height<1 || whole.size.width>16384 || whole.size.height>16384) return;
    int spare=hwm_preview_front<0 ? 0 : 1-hwm_preview_front;
    if(hwm_preview_fits(&hwm_preview_surfaces[spare],whole.size,&content) ||
       (hwm_preview_front>=0 && hwm_preview_fits(&hwm_preview_surfaces[hwm_preview_front],whole.size,&content))) return;
    hwm_preview_request(spare,whole.size,&content,whole.origin);
}
static void hwm_preview_split_show(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL])
{
    if(!slots || !count) return;
    HWMPreviewContent content;
    CGRect whole=hwm_preview_split_content(slots,count,moving,labels,&content);
    /* A block that only moved (the camera edge-panning, say) follows at
     * once: animating restarted every frame and the preview trailed. */
    bool moved_only=hwm_preview_visible && !hwm_preview_hiding && hwm_preview_split_mode &&
        CGSizeEqualToSize(whole.size,hwm_preview_target.size);
    if(hwm_preview_snap_mode) hwm_preview_hide_immediately();
    hwm_preview_show(whole,CGRectInset(whole,4,4),!moved_only);
    hwm_preview_tile_mode=hwm_preview_split_mode=true;
    hwm_preview_split_count=content.slot_count; hwm_preview_split_moving=content.moving_slot;
    memcpy(hwm_preview_split_slots,content.slots,sizeof(hwm_preview_split_slots));
    memcpy(hwm_preview_split_labels,content.labels,sizeof(hwm_preview_split_labels));
}
/* After hwm_preview_split_show: the arrangement likely to be chosen next, in
 * the same block. It is painted once the shown one is on screen. */
static void hwm_preview_split_ahead(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL])
{
    hwm_preview_ahead_set=false;
    if(!slots || !count || !hwm_preview_split_mode) return;
    CGRect whole=hwm_preview_split_content(slots,count,moving,labels,&hwm_preview_ahead);
    if(!CGSizeEqualToSize(whole.size,hwm_preview_target.size)) return;
    hwm_preview_ahead_canvas=whole.size; hwm_preview_ahead_set=true;
}
