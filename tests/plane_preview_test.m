/* Reuse only the WindowServer boundary stubs. Exercise the production preview
 * renderer, including movement-cache work and click-through behavior. */
#define main border_boundary_harness_main
#define hwm_now boundary_constant_now
#define SLSSetMouseEventEnableFlags boundary_mouse_flags
#include "plane_border_test.m"
#undef main
#undef hwm_now
#undef SLSSetMouseEventEnableFlags
#include "../src/strip_geometry.h"
#include "../src/plane_geometry.h"

static double preview_clock=1;
static double hwm_now(void) { return preview_clock; }
static double horizontal_ease(double t) { return hstrip_ease(t); }
static CGRect hwm_preview_from,hwm_preview_target,hwm_preview_current;
static double hwm_preview_start,hwm_preview_alpha,hwm_preview_alpha_from,hwm_preview_alpha_start;
static bool hwm_preview_visible,hwm_preview_hiding;
static int mouse_disable_calls;
#define move_calls transform_calls
#define move_ok transform_result
static CGError SLSSetMouseEventEnableFlags(int cid,uint32_t wid,bool enabled)
{ (void)cid; (void)wid; assert(!enabled); ++mouse_disable_calls; return kCGErrorSuccess; }
/* Paints run in place; a deferred mode holds one to test the frame in between. */
static bool defer_preview; static void (*held_preview)(void *);
static void preview_schedule(void (*work)(void *)) { if(defer_preview) held_preview=work; else work(NULL); }
#define HWM_PREVIEW_SCHEDULE(work) preview_schedule(work)
static int preview_batches;
static void hwm_batch_end_as(bool deferred) { assert(deferred); ++preview_batches; hwm_batch_end(); }
#include "../src/plane_preview.m"

/* With a 12-point gutter a seam is a 4-point line in the gutter's middle,
 * 6 points out from the window, inset 8 from the ends of its span; its halo
 * and antialiasing reach 6 points around the line. The surface covers just
 * that: for a right seam over the whole 300-point edge, a 12 x 296 strip. */
static CGRect right_seam(CGRect frame) { return CGRectMake(frame.origin.x+400,frame.origin.y+2,12,296); }
/* Right seam plus a bottom one over 40..400: its line runs x 48..392 at
 * y 306, so together they reach x 42..412 and y 2..312. */
static CGRect corner_seams(CGRect frame) { return CGRectMake(frame.origin.x+42,frame.origin.y+2,370,310); }

int main(void) { @autoreleasepool {
    CGRect frame=CGRectMake(100,100,400,300);
    HWMPlaneSnapSeam right[]={{0,0,300}},corner[]={{0,0,300},{2,40,400}};
    hwm_preview_snap_show(frame,right,1,12);
    assert(hwm_preview_visible && hwm_preview_ordered && hwm_preview_draws==1 && mouse_disable_calls==1);
    assert(CGRectEqualToRect(hwm_preview_current,right_seam(frame)));
    assert(CGSizeEqualToSize(hwm_preview_surface()->canvas,CGSizeMake(12,296))); // Never the whole window.
    int shapes=shape_calls; uint64_t draws=hwm_preview_draws;
    for(int i=0;i<240;i++) {
        preview_clock+=1.0/120;
        frame.origin.y+=.5;
        hwm_preview_snap_show(frame,right,1,12);
        assert(CGRectEqualToRect(hwm_preview_current,right_seam(frame)));
    }
    assert(shape_calls==shapes && hwm_preview_draws==draws && move_calls==241);
    /* A stationary preview never flushes an empty batch behind a drag. */
    int sent=preview_batches; assert(hwm_preview_alpha==1);
    for(int i=0;i<120;i++) { preview_clock+=1.0/120; hwm_preview_render(preview_clock); }
    assert(move_calls==241 && hwm_preview_draws==draws && preview_batches==sent);
    /* Gaining a contact paints the other surface off the frame thread. Until
     * that lands the surface on screen keeps following the pointer. */
    uint32_t first=hwm_preview_id;
    defer_preview=true;
    hwm_preview_snap_show(frame,corner,2,12);
    assert(held_preview && hwm_preview_draws==draws && hwm_preview_id==first && hwm_preview_visible);
    frame.origin.x+=3; preview_clock+=1.0/120; hwm_preview_snap_show(frame,corner,2,12);
    assert(hwm_preview_id==first && CGRectEqualToRect(hwm_preview_current,corner_seams(frame)));
    held_preview(NULL); held_preview=NULL; defer_preview=false;
    preview_clock+=1.0/120; hwm_preview_render(preview_clock);
    assert(hwm_preview_draws==draws+1 && hwm_preview_id!=first && mouse_disable_calls==2);
    // The same contacts translated paint nothing.
    frame.origin.x+=3; hwm_preview_snap_show(frame,corner,2,12);
    assert(hwm_preview_draws==draws+1);
    /* Returning to the first contacts reuses the surface that still has them. */
    hwm_preview_snap_show(frame,right,1,12);
    assert(hwm_preview_draws==draws+1 && hwm_preview_id==first);
    move_ok=false; frame.origin.x+=10; hwm_preview_snap_show(frame,corner,2,12);
    assert(!hwm_preview_visible && !hwm_preview_ordered);
    move_ok=true; hwm_preview_snap_show(frame,corner,2,12);
    assert(hwm_preview_visible && hwm_preview_ordered && CGRectEqualToRect(hwm_preview_current,corner_seams(frame)));
    /* Sliding along a neighbour the window only partly shares an edge with:
     * the seam's length changes every frame. Each change repaints only the
     * seam's own strip, never a window-sized surface. */
    uint64_t sliding=hwm_preview_draws;
    for(int i=0;i<60;i++) {
        preview_clock+=1.0/120; frame.origin.y+=1;
        HWMPlaneSnapSeam partial[]={{0,0,(double)(200-i)}};
        uint64_t before=hwm_preview_draws;
        hwm_preview_snap_show(frame,partial,1,12);
        hwm_preview_render(preview_clock);
        if(hwm_preview_draws>before) assert(hwm_preview_job.canvas.width==12 && hwm_preview_job.canvas.height<=196);
        assert(hwm_preview_current.size.width==12 && hwm_preview_current.origin.x==frame.origin.x+400);
    }
    assert(hwm_preview_draws>sliding && hwm_preview_draws-sliding<=7);
    assert(hwm_preview_current.size.height==137); // Follows every point despite paint reuse.
    // No seam left: nothing to show.
    hwm_preview_snap_show(frame,NULL,0,12); assert(hwm_preview_hiding);
    hwm_preview_hide(); preview_clock+=.1; hwm_preview_render(preview_clock);
    assert(!hwm_preview_visible && !hwm_preview_ordered && batch_depth==0);

    /* Rasterize the seams: both bars of a corner are drawn in the gutter,
     * and the docked window's interior is left untinted. */
    hwm_border_active[0]=.40; hwm_border_active[1]=.72; hwm_border_active[2]=1; hwm_border_active[3]=1;
    double m=hwm_preview_margin(12);
    CGSize size=CGSizeMake(400+2*m,300+2*m);
    CGColorSpaceRef colors=CGColorSpaceCreateDeviceRGB();
    CGContextRef canvas=CGBitmapContextCreate(NULL,(size_t)size.width,(size_t)size.height,8,0,colors,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colors); assert(canvas);
    hwm_preview_draw_seams(canvas,size,corner,2,12,true);
    CGImageRef rendered=CGBitmapContextCreateImage(canvas);
    NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc]initWithCGImage:rendered];
    // NSBitmapImageRep is top-down. Right seam: x=m+400+6. Bottom seam: y=m+300+6.
    assert([[bitmap colorAtX:(NSInteger)(m+406) y:(NSInteger)(m+150)] alphaComponent]>.9);
    assert([[bitmap colorAtX:(NSInteger)(m+220) y:(NSInteger)(m+306)] alphaComponent]>.9);
    assert([[bitmap colorAtX:(NSInteger)(m+20) y:(NSInteger)(m+306)] alphaComponent]<.01); // Before the shared span.
    assert([[bitmap colorAtX:(NSInteger)(m+200) y:(NSInteger)(m+150)] alphaComponent]<.01);
    assert([[bitmap colorAtX:(NSInteger)(m-6) y:(NSInteger)(m+150)] alphaComponent]<.01);   // No left contact.
    if(getenv("TANA2D_RENDER_PREVIEW"))
        assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                writeToFile:@"build/snap-preview-seams.png" atomically:YES]);
    [bitmap release]; CGImageRelease(rendered); CGContextRelease(canvas);
    // The tiling offer has its own cached, click-through surface and label.
    hwm_preview_tile_show(CGRectMake(100,100,400,300));
    preview_clock+=.3; hwm_preview_render(preview_clock);
    assert(hwm_preview_visible && hwm_preview_tile_mode && !hwm_preview_snap_mode);
    assert(hwm_preview_surface()->drawn.tile);
    draws=hwm_preview_draws;
    for(int i=0;i<120;i++) { preview_clock+=1.0/120; hwm_preview_tile_show(CGRectMake(100,100,400,300)); hwm_preview_render(preview_clock); }
    assert(hwm_preview_draws==draws);
    colors=CGColorSpaceCreateDeviceRGB();
    canvas=CGBitmapContextCreate(NULL,400,300,8,0,colors,(CGBitmapInfo)kCGImageAlphaPremultipliedLast); CGColorSpaceRelease(colors);
    hwm_preview_draw_tile(canvas,CGSizeMake(400,300)); rendered=CGBitmapContextCreateImage(canvas);
    bitmap=[[NSBitmapImageRep alloc]initWithCGImage:rendered];
    assert([[bitmap colorAtX:200 y:24] alphaComponent]>.8);
    if(getenv("TANA2D_RENDER_PREVIEW"))
        assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]writeToFile:@"build/tile-preview.png" atomically:YES]);
    [bitmap release];CGImageRelease(rendered);CGContextRelease(canvas);
    CGRect halves[]={CGRectMake(0,0,594,900),CGRectMake(606,0,594,900)};
    const char labels[2][HWM_PREVIEW_LABEL]={"Firefox","Ghostty"};
    hwm_preview_hide_immediately(); draws=hwm_preview_draws;
    hwm_preview_split_prepare(halves,2,0,labels);
    hwm_preview_collect();
    assert(!hwm_preview_visible && hwm_preview_draws==draws+1);
    hwm_preview_split_prepare(halves,2,0,labels);
    assert(hwm_preview_draws==draws+1);
    hwm_preview_split_show(halves,2,0,labels); preview_clock+=.3; hwm_preview_render(preview_clock);
    assert(hwm_preview_draws==draws+1); // The offer needs no new paint.
    assert(hwm_preview_split_mode && hwm_preview_surface()->drawn.split);
    assert(hwm_preview_surface()->drawn.slot_count==2 && !strcmp(hwm_preview_surface()->drawn.labels[1],"Ghostty"));
    draws=hwm_preview_draws;
    for(int i=0;i<120;i++) {
        preview_clock+=1.0/120;
        CGRect moved[]={CGRectOffset(halves[0],10,20),CGRectOffset(halves[1],10,20)};
        hwm_preview_split_show(moved,2,0,labels);
        hwm_preview_render(preview_clock);
    }
    assert(hwm_preview_draws==draws); // Pair geometry translates without repainting.
    // Choosing the other side repaints the same surface with the columns swapped.
    hwm_preview_split_show(halves,2,1,labels); preview_clock+=.1; hwm_preview_render(preview_clock);
    for(int i=0;i<4 && hwm_preview_draws==draws;i++) { preview_clock+=1.0/120; hwm_preview_render(preview_clock); }
    assert(hwm_preview_draws>draws);
    /* The other side painted ahead: once the shown side is on screen, the
     * spare surface takes the other, and choosing it is only a swap. */
    hwm_preview_hide_immediately();
    hwm_preview_split_show(halves,2,0,labels); hwm_preview_split_ahead(halves,2,1,labels);
    for(int i=0;i<3;i++) { preview_clock+=.1; hwm_preview_render(preview_clock); }
    draws=hwm_preview_draws; int shown=hwm_preview_front;
    assert(hwm_preview_surfaces[1-shown].painted && hwm_preview_surfaces[1-shown].drawn.moving_slot==1);
    hwm_preview_split_show(halves,2,1,labels); hwm_preview_split_ahead(halves,2,0,labels);
    preview_clock+=1.0/120; hwm_preview_render(preview_clock);
    assert(hwm_preview_draws==draws && hwm_preview_front==1-shown); // At once, painting nothing.
    hwm_preview_split_show(halves,2,0,labels); hwm_preview_split_ahead(halves,2,1,labels);
    preview_clock+=1.0/120; hwm_preview_render(preview_clock);
    assert(hwm_preview_draws==draws && hwm_preview_front==shown);
    // A block of another size is never painted ahead.
    CGRect wider[]={CGRectMake(0,0,700,900),CGRectMake(712,0,700,900)};
    hwm_preview_split_ahead(wider,2,1,labels); assert(!hwm_preview_ahead_set);
    // Any other preview drops what was to be painted ahead.
    hwm_preview_split_ahead(halves,2,1,labels); assert(hwm_preview_ahead_set);
    hwm_preview_tile_show(CGRectMake(100,100,400,300)); assert(!hwm_preview_ahead_set);
    colors=CGColorSpaceCreateDeviceRGB();
    canvas=CGBitmapContextCreate(NULL,1200,900,8,0,colors,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);CGColorSpaceRelease(colors);
    hwm_preview_draw_split(canvas,CGSizeMake(1200,900),halves,2,0,labels);
    rendered=CGBitmapContextCreateImage(canvas);bitmap=[[NSBitmapImageRep alloc]initWithCGImage:rendered];
    // The held window's column is the stronger one; both are visible; the gap stays clear.
    double held=[[bitmap colorAtX:150 y:200]alphaComponent],other=[[bitmap colorAtX:750 y:200]alphaComponent];
    assert(held>.25 && other>.08 && held>other+.1);
    assert([[bitmap colorAtX:600 y:450]alphaComponent]<.01);
    assert([[bitmap colorAtX:297 y:450]alphaComponent]>.85); // The label pill is opaque enough to read.
    if(getenv("TANA2D_RENDER_PREVIEW"))
        assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]writeToFile:@"build/screen-share-preview.png" atomically:YES]);
    [bitmap release];CGImageRelease(rendered);CGContextRelease(canvas);
    CGRect thirds[]={CGRectMake(0,0,392,900),CGRectMake(404,0,392,900),CGRectMake(808,0,392,900)};
    const char three[3][HWM_PREVIEW_LABEL]={"Firefox","Ghostty","Ghostty"};
    colors=CGColorSpaceCreateDeviceRGB();
    canvas=CGBitmapContextCreate(NULL,1200,900,8,0,colors,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);CGColorSpaceRelease(colors);
    hwm_preview_draw_split(canvas,CGSizeMake(1200,900),thirds,3,1,three);
    rendered=CGBitmapContextCreateImage(canvas);bitmap=[[NSBitmapImageRep alloc]initWithCGImage:rendered];
    assert([[bitmap colorAtX:600 y:200]alphaComponent]>[[bitmap colorAtX:200 y:200]alphaComponent]+.1);
    assert([[bitmap colorAtX:398 y:450]alphaComponent]<.01 && [[bitmap colorAtX:802 y:450]alphaComponent]<.01);
    if(getenv("TANA2D_RENDER_PREVIEW"))
        assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]writeToFile:@"build/screen-share-preview-3.png" atomically:YES]);
    [bitmap release];CGImageRelease(rendered);CGContextRelease(canvas);
    for(int i=0;i<2;i++) if(hwm_preview_surfaces[i].context) CGContextRelease(hwm_preview_surfaces[i].context);
    puts("preview translation cache, seam-sized surfaces, split paint-ahead, multi-contact seams, click-through, retry, and fade tests passed");
} return 0; }
