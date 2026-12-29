/* Exercise the production native handoff with a deterministic AX boundary. */
#import <Cocoa/Cocoa.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <assert.h>
#define kAXEnhancedUserInterface CFSTR("AXEnhancedUserInterface")
struct application { pid_t pid; AXUIElementRef ref; bool firefox_ax_unavailable; };
struct area { double x,y,w,h; };
struct window_node { int window_count; uint32_t window_list[1]; struct window_node *next; struct area area; };
struct view { struct window_node *root; bool strip_scrolling; };
struct window {
    uint32_t id; struct application *application; AXUIElementRef ref;
    double strip_world_x,strip_world_y,strip_width,strip_height,strip_last_offset,strip_last_camera_y,strip_last_plane_scale,strip_start;
    double strip_from_width,strip_from_height,strip_size_sent_at,strip_native_resize_until;
    bool strip_initialized,strip_plane_scaled,strip_transform_dirty,strip_native_move_pending,strip_native_move_confirmed,strip_size_pending,strip_native_resize_pending,strip_offscreen;
    CGRect frame,strip_last_frame;
    double strip_native_verified_at; uint64_t strip_native_verified_epoch;
    CGPoint strip_server_moved; int strip_native_failures; bool strip_native_riding; bool strip_plane_carried;
    bool strip_fullscreen_probe;
};
static struct { uint32_t focused_window_id; } g_window_manager={1};
static struct application app={.pid=123};
static struct window windows[2];
static struct window_node nodes[2];
static int g_connection;
static uint32_t hwm_drag_window,hwm_edge_window;
static bool hwm_zoom_workspace,hwm_plane_selecting,hwm_plane_fit_active;
static bool hwm_camera_animating,hwm_plane_y_scrolling;
static bool hwm_backend_ok=true;
static double job_clock;
static double hwm_now(void) { return job_clock; }
static double hwm_duration=.36;
static double hwm_rendered_offset;
static unsigned hwm_resize_operations;
static CGRect native[2],shown[2];
static CGPoint app_position[2];
static unsigned deferred_native_reads, snapshot_count;
static _Atomic unsigned single_reads;
static bool ax_fail,display_disagrees,ax_clamp_top;
static _Atomic unsigned position_calls,size_calls;
static dispatch_queue_t hwm_ax_queue(void) { static dispatch_queue_t q;static dispatch_once_t once;dispatch_once(&once,^{q=dispatch_queue_create("native-zoom-test",DISPATCH_QUEUE_SERIAL);});return q; }
static void hwm_wake(void) {}
static int batch_depth;
static void hwm_batch_begin_plane(void) { ++batch_depth; }
static void hwm_batch_end(void) { assert(batch_depth>0); --batch_depth; }
static bool hwm_batch_settle(void) { return true; }
static unsigned projections;
static bool scripting_addition_set_plane_transform_xy(uint32_t id,double x,double y,double sx,double sy) {
    ++projections;shown[id-1]=CGRectMake(x+(display_disagrees?80:0),y,native[id-1].size.width*sx,native[id-1].size.height*sy);return true;
}
static CGRect hwm_bounds(struct view *v) { (void)v;return CGRectMake(12,51,1200,900); }
static CGRect hwm_screen(struct view *v) { (void)v;return CGRectMake(0,0,1224,963); }
static double surface_top;
static CGRect hwm_display_surface(struct view *v) {
    CGRect r=hwm_screen(v); r.origin.y-=surface_top; r.size.height+=surface_top; return r;
}
static double hwm_offset(struct view *v,double t) { (void)v;(void)t;return 0; }
static double hwm_plane_camera_y(double t) { (void)t;return 0; }
static struct window_node *window_node_find_first_leaf(struct window_node *n) { return n; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { return n->next; }
static struct window *window_manager_find_window(void *m,uint32_t id) { (void)m;return id>=1&&id<=2?&windows[id-1]:NULL; }
static bool hwm_workflow_tab_hidden(struct window *w) { (void)w;return false; }
static void hwm_visibility_prepare(struct view *v,double t) { (void)v;(void)t; }
static bool hwm_visibility_has_companion(uint32_t wid) { (void)wid;return false; }
static bool refuse_visibility;
static void hwm_visibility_set(struct window *w,bool hidden,CGRect f) {
    (void)f;
    if(w->strip_offscreen!=hidden) {
        assert(batch_depth>0);
        if(!hidden) assert(CGRectEqualToRect(w->strip_last_frame,shown[w->id-1]));
    }
    if(!refuse_visibility) w->strip_offscreen=hidden;
}
static bool hwm_plane_reset_transform(struct window *w) { w->strip_plane_scaled=false;shown[w->id-1]=native[w->id-1];if(display_disagrees)shown[w->id-1].origin.x+=80;return true; }
static void hwm_plane_reset_transforms(struct window **list,int count) { for(int i=0;i<count;i++) (void)hwm_plane_reset_transform(list[i]); }
static CGError SLSGetWindowBounds(int c,uint32_t id,CGRect *out) {
    (void)c; ++single_reads;
    if(deferred_native_reads && --deferred_native_reads==0)native[id-1].origin=app_position[id-1];
    *out=native[id-1];return 0;
}
#define HWM_ZOOM_READ_BOUNDS
static void hwm_zoom_read_bounds(const uint32_t *ids,int count,CGRect *out,CGRect *displayed,bool *found)
{ snapshot_count=count; for(int i=0;i<count;i++) { found[i]=true; out[i]=native[ids[i]-1];displayed[i]=shown[ids[i]-1]; } }
static unsigned server_moves;
static void hwm_batch_begin(void) { ++batch_depth; }
static bool scripting_addition_move_window(uint32_t id,double x,double y) { ++server_moves;native[id-1].origin=CGPointMake(x,y);return true; }
static bool hwm_resize_busy(struct window *w) { (void)w;return false; }
/* No fixture frame fills the display: native fullscreen detection is not exercised here. */
static bool hwm_fullscreen_frame_adoptable(struct window *w,CGRect frame) { (void)w;(void)frame;return true; }
static unsigned indexFor(AXUIElementRef e) { int value=0;assert(CFNumberGetValue((CFNumberRef)e,kCFNumberIntType,&value));assert(value>=1&&value<=2);return (unsigned)value-1; }
static AXError mockTimeout(AXUIElementRef e,float t) { (void)e;assert(t<=.2f);return 0; }
typedef struct { int unused; } TanaAXAppBurst;
static TanaAXAppBurst test_burst;
static _Atomic unsigned burst_begins,burst_ends;
static bool block_burst; static dispatch_semaphore_t burst_entered,burst_continue;
static TanaAXAppBurst *hwm_ax_app_begin(AXUIElementRef e) { if(!e)return NULL; ++burst_begins; if(block_burst) { dispatch_semaphore_signal(burst_entered); dispatch_semaphore_wait(burst_continue,DISPATCH_TIME_FOREVER); } return &test_burst; }
static void hwm_ax_app_end(TanaAXAppBurst *burst) { if(burst)++burst_ends; }
static AXError mockSet(AXUIElementRef e,CFStringRef attr,CFTypeRef value) {
    if(CFEqual(attr,kAXSizeAttribute)) {
        unsigned i=indexFor(e);CGSize size;assert(AXValueGetValue(value,kAXValueTypeCGSize,&size));
        assert(native[i].origin.x+size.width<=1224&&native[i].origin.y+size.height<=963);
        ++size_calls;native[i].size=size;shown[i].size=size;return 0;
    }
    assert(CFEqual(attr,kAXPositionAttribute));++position_calls;if(ax_fail)return kAXErrorCannotComplete;
    unsigned i=indexFor(e);CGPoint point;assert(AXValueGetValue(value,kAXValueTypeCGPoint,&point));
    if(ax_clamp_top && point.y<51)point.y=51;
    app_position[i]=point;
    if(!deferred_native_reads)native[i].origin=point;
    if(!windows[i].strip_plane_scaled) { shown[i]=native[i];if(display_disagrees)shown[i].origin.x+=80; }return 0;
}
static AXError mockCopy(AXUIElementRef e,CFStringRef attr,CFTypeRef *out) { assert(CFEqual(attr,kAXPositionAttribute));CGPoint point=app_position[indexFor(e)];*out=AXValueCreate(kAXValueTypeCGPoint,&point);return 0; }
#define AXUIElementSetMessagingTimeout mockTimeout
#define AXUIElementSetAttributeValue mockSet
#define AXUIElementCopyAttributeValue mockCopy
static bool across_seam,center_on_other;
static bool hwm_planes_overlaps_other(CGRect frame) { return across_seam && frame.origin.x<50; }
static bool hwm_planes_spills(CGRect frame) { return center_on_other && frame.origin.x<0; }
static bool tile_transaction_active;
static double tile_assigned_width,tile_assigned_height;
static unsigned tile_adoption_begins,tile_adoption_ends;
static bool hwm_tile_split_begin_renderer_adoption(struct view *v,struct window *w)
{
    (void)v;
    if(!tile_transaction_active || w!=&windows[0] || w->strip_width!=tile_assigned_width || w->strip_height!=tile_assigned_height) return false;
    ++tile_adoption_begins; return true;
}
static void hwm_tile_split_end_renderer_adoption(struct view *v)
{
    (void)v; ++tile_adoption_ends;
    tile_assigned_width=windows[0].strip_width; tile_assigned_height=windows[0].strip_height;
}
#include "../src/native_zoom.m"
#undef AXUIElementSetMessagingTimeout
#undef AXUIElementSetAttributeValue
#undef AXUIElementCopyAttributeValue

static struct view view={.root=nodes};
static void reset(void) {
    hwm_zoom_cancel_native();if(hwm_zoom_group)dispatch_group_wait(hwm_zoom_group,DISPATCH_TIME_FOREVER);[hwm_zoom_jobs removeAllObjects];
    [hwm_zoom_restore_sizes removeAllObjects];
    for(int i=0;i<2;i++) {
        if(windows[i].ref)CFRelease(windows[i].ref);
        int id=i+1;windows[i]=(struct window){.id=id,.application=&app,.strip_initialized=true,.strip_world_x=i*450,.strip_world_y=80,.strip_width=400,.strip_height=600,.strip_from_width=400,.strip_from_height=600,.strip_plane_scaled=true};
        windows[i].ref=(AXUIElementRef)CFNumberCreate(NULL,kCFNumberIntType,&id);
        native[i]=CGRectMake(100+i*50,100,400,600);app_position[i]=native[i].origin;shown[i]=CGRectMake(200,200,200,300);
        nodes[i]=(struct window_node){.window_count=1,.window_list={id},.next=i==0?&nodes[1]:NULL};
    }
    position_calls=0;size_calls=0;burst_begins=0;burst_ends=0;block_burst=false;ax_fail=false;display_disagrees=false;ax_clamp_top=false;deferred_native_reads=0;job_clock=0;projections=0;
    hwm_zoom_workspace=false;hwm_plane_selecting=true;hwm_plane_fit_active=true;
    hwm_camera_animating=false;hwm_plane_y_scrolling=false;view.strip_scrolling=false;
    tile_transaction_active=false;tile_adoption_begins=tile_adoption_ends=0;
}
static void drain(void) { assert(dispatch_group_wait(hwm_zoom_group,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0); }
static void test_reveal_repairs_lost_presentation(void) {
    reset();
    // Matching metadata with a displaced visible projection used to loop
    // waiting for a native frame to line up with a permanently stale image.
    windows[0].strip_last_frame=CGRectMake(12,131,400,600);
    windows[0].strip_last_plane_scale=1;
    windows[1].strip_world_y=-700;
    assert(hwm_zoom_render_native(&view,10)); drain();
    assert(shown[0].origin.x==12 && windows[1].strip_offscreen && batch_depth==0);
    shown[0].origin.x+=45;
    assert(hwm_zoom_render_native(&view,10.1));
    assert(shown[0].origin.x==12);
    windows[0].strip_transform_dirty=true;
    windows[0].strip_offscreen=true;
    refuse_visibility=true;
    assert(hwm_zoom_render_native(&view,10.2) && windows[0].strip_offscreen);
    refuse_visibility=false;
    assert(hwm_zoom_render_native(&view,10.3));
    assert(!windows[0].strip_offscreen && !windows[0].strip_transform_dirty && batch_depth==0);
    assert(!hwm_zoom_render_native(&view,11)); assert(!windows[0].strip_plane_scaled);
    surface_top=33; windows[1].strip_world_y=-656;
    assert(hwm_zoom_render_native(&view,12));drain();
    assert(!windows[1].strip_offscreen && batch_depth==0);
    surface_top=0;
}
static void test_handoff_waits_and_preserves_sizes(void) {
    reset();assert(hwm_zoom_render_native(&view,10));assert(!hwm_plane_selecting);
    assert(hwm_zoom_waiting_only); // Only placements in flight: they wake the clock themselves.
    drain();assert(!hwm_zoom_render_native(&view,11));assert(!hwm_plane_selecting);
    assert(!hwm_zoom_waiting_only);
    assert(position_calls==2&&size_calls==0);
    for(int i=0;i<2;i++) { assert(!windows[i].strip_plane_scaled&&!windows[i].strip_offscreen);assert(CGRectEqualToRect(native[i],shown[i]));assert(native[i].size.width==400&&native[i].size.height==600); }
    assert(!hwm_zoom_render_native(&view,12));assert(position_calls==2);
}
static void test_native_failure_does_not_block_input(void) {
    reset();assert(hwm_zoom_render_native(&view,10));drain();assert(!hwm_zoom_render_native(&view,11));
    ax_fail=true;windows[0].strip_world_x+=30;
    assert(hwm_zoom_render_native(&view,12));drain();
    assert(!hwm_zoom_render_native(&view,13));
    assert(!hwm_plane_selecting&&!windows[0].strip_offscreen&&!windows[1].strip_offscreen);
}
static void test_native_job_waits_for_appkit_and_server_agreement(void) {
    reset();windows[0].strip_plane_scaled=false;deferred_native_reads=3;
    CGRect accepted=CGRectNull;CGPoint target=CGPointMake(220,260);
    assert(hwm_zoom_native_position(&windows[0],target,CGSizeZero,CGPointZero,&accepted)==0);drain();
    assert(hwm_zoom_native_position(&windows[0],target,CGSizeZero,CGPointZero,&accepted)==1);
    assert(CGPointEqualToPoint(accepted.origin,target)&&deferred_native_reads==0);
}
static void test_failed_placement_recovers_without_blocking_other_apps(void) {
    reset();ax_fail=true;CGRect accepted;
    CGPoint point=CGPointMake(200,200);
    assert(hwm_zoom_native_position(&windows[0],point,CGSizeZero,CGPointZero,&accepted)==0);drain();
    assert(hwm_zoom_native_position(&windows[0],point,CGSizeZero,CGPointZero,&accepted)==-1);
    ax_fail=false;job_clock=.11;
    assert(hwm_zoom_native_position(&windows[0],point,CGSizeZero,CGPointZero,&accepted)==0);drain();
    assert(hwm_zoom_native_position(&windows[0],point,CGSizeZero,CGPointZero,&accepted)==1);
}
static void test_partial_seam_keeps_native_on_home_display(void) {
    reset();
    // Only a lower-right corner belongs on this display. The window's
    // center is above both screens, so a midpoint test alone misses it.
    across_seam=true; ax_clamp_top=true;
    windows[0].strip_world_x=-350; windows[0].strip_world_y=-480;
    CGPoint old=native[0].origin;
    (void)hwm_zoom_render_native(&view,10); drain();
    assert(CGPointEqualToPoint(native[0].origin,old));
    assert(!hwm_zoom_render_native(&view,11));
    assert(windows[0].strip_plane_scaled && !windows[0].strip_offscreen);
    assert(CGPointEqualToPoint(shown[0].origin,CGPointMake(-338,-429)));
    across_seam=false; ax_clamp_top=false;
}
static void test_delayed_pullback_after_release(void) {
    reset(); server_moves=0; ax_clamp_top=true;
    windows[0].strip_world_y=-243;
    assert(hwm_zoom_render_native(&view,10)); drain();
    (void)hwm_zoom_render_native(&view,10.075);
    (void)hwm_zoom_render_native(&view,10.085);
    // Recorded trace: 183 ms after middle-up the app reasserted its own
    // anchor 637 points right of where the camera had stopped. Only a
    // retained projection can hold the image until the next event.
    CGRect held=shown[0];
    assert(held.origin.y==-192);
    native[0].origin=CGPointMake(held.origin.x+637,30);
    if(!windows[0].strip_plane_scaled) shown[0]=native[0];
    assert(CGRectEqualToRect(shown[0],held));
    assert(!hwm_zoom_render_native(&view,10.4));
    assert(CGRectEqualToRect(shown[0],held) && windows[0].strip_plane_scaled);
    // Once completely safe again, hand ownership back to the app.
    ax_clamp_top=false;windows[0].strip_world_y=80;
    assert(hwm_zoom_render_native(&view,11));drain();
    assert(!hwm_zoom_render_native(&view,12) && !windows[0].strip_plane_scaled);
    // The same risk exists at a seam with a visible title bar.
    across_seam=true;windows[0].strip_transform_dirty=true;
    (void)hwm_zoom_render_native(&view,13);drain();
    assert(windows[0].strip_plane_scaled);
    assert(!hwm_zoom_render_native(&view,14) && windows[0].strip_plane_scaled);
    across_seam=false;
}
static void test_top_edge_clamp_keeps_the_window_visible(void) {
    reset();server_moves=0;windows[1].strip_world_y=-500;ax_clamp_top=true;
    assert(hwm_zoom_render_native(&view,10));drain();
    // The native app keeps its accepted origin. Only its presentation
    // extends above the menu bar, and no forced server move fights it.
    assert(!hwm_zoom_render_native(&view,11));
    assert(server_moves==0 && native[1].origin.y==51 && windows[1].strip_plane_scaled && shown[1].origin.y==-449);
    assert(!windows[1].strip_offscreen);
    windows[1].strip_native_resize_pending=true; windows[1].strip_native_resize_until=12.15;
    assert(hwm_zoom_render_native(&view,12) && windows[1].strip_native_resize_pending);
    assert(!hwm_zoom_render_native(&view,12.2) && !windows[1].strip_native_resize_pending);
    assert(windows[1].strip_plane_scaled && shown[1].origin.y==-449);
    unsigned writes=position_calls;
    assert(!hwm_zoom_render_native(&view,13));assert(position_calls==writes && !server_moves);
}
static void test_pixel_rounding_does_not_restart_projection(void) {
    reset();assert(hwm_zoom_render_native(&view,10));drain();assert(!hwm_zoom_render_native(&view,11));
    native[0].origin.x+=.8;native[0].origin.y+=.8;shown[0]=native[0];
    unsigned count=projections;
    for(int i=0;i<8;i++)assert(!hwm_zoom_render_native(&view,12+i*.01));
    assert(projections==count&&!windows[0].strip_plane_scaled);
}
static void test_cancelled_queue_never_issues_position(void) {
    reset();dispatch_semaphore_t gate=dispatch_semaphore_create(0);
    dispatch_async(hwm_ax_queue(),^{dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);});
    CGRect accepted;assert(hwm_zoom_native_position(&windows[0],CGPointMake(200,200),CGSizeZero,CGPointMake(12,51),&accepted)==0);
    assert(hwm_zoom_native_busy(1));
    double waitStart=NSProcessInfo.processInfo.systemUptime;
    assert(!hwm_zoom_wait_native(1));
    assert(NSProcessInfo.processInfo.systemUptime-waitStart<.05);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_MSEC),dispatch_get_global_queue(0,0),^{dispatch_semaphore_signal(gate);});
    double start=NSProcessInfo.processInfo.systemUptime;
    hwm_zoom_cancel_native();assert(NSProcessInfo.processInfo.systemUptime-start<.01);
    assert(hwm_zoom_native_busy(1));drain();assert(position_calls==0&&!hwm_zoom_native_busy(1));dispatch_release(gate);
}
static void test_slow_window_does_not_block_ready_window(void) {
    reset();CGRect accepted;
    assert(hwm_zoom_native_position(&windows[0],CGPointMake(12,131),CGSizeZero,CGPointZero,&accepted)==0);drain();
    dispatch_semaphore_t gate=dispatch_semaphore_create(0);
    dispatch_async(hwm_ax_queue(),^{dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);});
    assert(hwm_zoom_render_native(&view,12));
    assert(!windows[0].strip_offscreen&&!hwm_plane_selecting);
    hwm_zoom_cancel_native();dispatch_semaphore_signal(gate);drain();dispatch_release(gate);
}
static void test_native_camera_animation_keeps_input_live(void) {
    reset();assert(hwm_zoom_render_native(&view,10));drain();assert(!hwm_zoom_render_native(&view,11));
    dispatch_semaphore_t gate=dispatch_semaphore_create(0);
    dispatch_async(hwm_ax_queue(),^{dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);});
    windows[0].strip_world_x+=30;hwm_camera_animating=true;
    CGRect before=shown[0];
    assert(hwm_zoom_render_native(&view,12));
    assert(!hwm_plane_selecting&&!windows[0].strip_offscreen);
    assert(shown[0].origin.x==before.origin.x+30); // One camera projection stays visible during placement.
    dispatch_semaphore_signal(gate);drain();
    hwm_camera_animating=false;assert(!hwm_zoom_render_native(&view,13));
    assert(shown[0].origin.x==before.origin.x+30&&!windows[0].strip_offscreen);
    dispatch_release(gate);
}
static void test_native_paint_lag_never_hides_or_reissues_placement(void) {
    reset();assert(hwm_zoom_render_native(&view,10));drain();assert(!hwm_zoom_render_native(&view,11));
    unsigned writes=position_calls;
    shown[0].origin.x-=9;
    for(int i=0;i<8;i++) {
        (void)hwm_zoom_render_native(&view,12+i*.008);
        assert(!windows[0].strip_offscreen&&!hwm_plane_selecting);
        assert(position_calls==writes);
    }
    shown[0]=native[0];assert(!hwm_zoom_render_native(&view,13));
    assert(position_calls==writes&&!windows[0].strip_offscreen);
}
static void test_zoom_never_resizes_an_app_changed_window(void) {
    reset();native[0].size=CGSizeMake(420,650);
    assert(hwm_zoom_render_native(&view,10));drain();assert(!hwm_zoom_render_native(&view,11));
    assert(size_calls==0&&windows[0].strip_width==420&&windows[0].strip_height==650);
}
static void test_saved_layout_size_is_restored_explicitly(void) {
    reset();native[0].size=CGSizeMake(420,650);
    windows[0].strip_size_pending=true;
    if(!hwm_zoom_restore_sizes)hwm_zoom_restore_sizes=[NSMutableSet new];
    [hwm_zoom_restore_sizes addObject:@1];
    assert(hwm_zoom_size_restoring(1));native[0].origin=CGPointMake(1100,800);
    assert(hwm_zoom_render_native(&view,10));drain();
    assert(!hwm_zoom_render_native(&view,11));
    assert(size_calls==1&&windows[0].strip_width==400&&native[0].size.width==400);
}
static void test_early_native_notification_remains_pending(void) {
    reset(); assert(hwm_zoom_render_native(&view,10)); drain(); assert(!hwm_zoom_render_native(&view,11));
    windows[0].strip_native_resize_pending=true; windows[0].strip_native_resize_until=12.15;
    windows[0].strip_transform_dirty=true;
    assert(hwm_zoom_render_native(&view,12));
    assert(windows[0].strip_native_resize_pending);
    native[0].size=CGSizeMake(420,650); shown[0].size=native[0].size;
    (void)hwm_zoom_render_native(&view,12.1);
    assert(windows[0].strip_width==420 && windows[0].strip_height==650);
    (void)hwm_zoom_render_native(&view,12.2);
    assert(!windows[0].strip_native_resize_pending);
}
static void test_pending_async_size_is_not_adopted_early(void) {
    reset(); assert(hwm_zoom_render_native(&view,10)); drain(); assert(!hwm_zoom_render_native(&view,11));
    windows[0].strip_width=500; windows[0].strip_from_width=500;
    windows[0].strip_size_pending=true; windows[0].strip_size_sent_at=12;
    assert(hwm_zoom_render_native(&view,12.1));
    assert(windows[0].strip_width==500 && windows[0].strip_size_pending);
    native[0].size.width=500; shown[0].size.width=500;
    (void)hwm_zoom_render_native(&view,12.3);
    assert(windows[0].strip_width==500);
}
static void test_native_resize_releases_shared_app_burst_on_failure(void) {
    reset(); app.ref=CFRetain(windows[0].ref); ax_fail=true;
    CGRect accepted=CGRectNull;
    assert(hwm_zoom_native_position(&windows[0],CGPointMake(200,200),CGSizeMake(500,600),CGPointMake(12,51),&accepted)==0);
    drain();
    assert(burst_begins==1 && burst_ends==1);
    CFRelease(app.ref); app.ref=NULL;
}
static void test_cancel_while_waiting_for_app_gate(void) {
    reset(); app.ref=CFRetain(windows[0].ref); block_burst=true;
    burst_entered=dispatch_semaphore_create(0); burst_continue=dispatch_semaphore_create(0);
    CGRect accepted=CGRectNull;
    assert(hwm_zoom_native_position(&windows[0],CGPointMake(200,200),CGSizeMake(500,600),CGPointMake(12,51),&accepted)==0);
    assert(dispatch_semaphore_wait(burst_entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    hwm_zoom_cancel_native(); dispatch_semaphore_signal(burst_continue); drain();
    assert(position_calls==0 && size_calls==0 && burst_ends==1);
    CFRelease(app.ref); app.ref=NULL; block_burst=false;
}
static void test_two_window_screen_split_resizes_both_apps(void) {
    reset();
    for(int i=0;i<2;i++) {
        windows[i].strip_from_width=windows[i].strip_width;
        windows[i].strip_from_height=windows[i].strip_height;
        windows[i].strip_world_x=i?606:0; windows[i].strip_world_y=0;
        windows[i].strip_width=594;windows[i].strip_height=900;
    }
    assert(hwm_zoom_render_native(&view,10));drain();
    assert(!hwm_zoom_render_native(&view,11));
    assert(size_calls==2);
    assert(native[0].size.width==594 && native[1].size.width==594);
    assert(native[0].size.height==900 && native[1].size.height==900);
    assert(native[0].origin.x==12 && native[1].origin.x==618);
    assert(!windows[0].strip_plane_scaled && !windows[1].strip_plane_scaled);
}
static void test_visible_snapshot(void) {
    reset();windows[0].strip_world_x=-700;
    assert(hwm_zoom_render_native(&view,10));drain();
    assert(snapshot_count==1 && windows[0].strip_offscreen);
    assert(!hwm_zoom_render_native(&view,11));
    windows[1].strip_world_x=1400;
    assert(!hwm_zoom_render_native(&view,12));
    assert(windows[1].strip_offscreen);
    windows[0].strip_world_x=0;
    assert(hwm_zoom_render_native(&view,13));drain();
    assert(!hwm_zoom_render_native(&view,188170.7));
    assert(!windows[0].strip_offscreen && 188170.7-windows[0].strip_start>=hwm_duration);
    assert(snapshot_count==1 && position_calls==2);
    snapshot_count=0;
    assert(!hwm_zoom_render_native(&view,188170.72) && snapshot_count==0);
    windows[0].strip_transform_dirty=true;
    assert(!hwm_zoom_render_native(&view,188170.74) && snapshot_count==1);
    // The same app-clamped frame in both reads needs no individual retry.
    ax_clamp_top=true; windows[0].strip_world_y=-50;
    assert(hwm_zoom_render_native(&view,188171));drain();single_reads=0;
    assert(!hwm_zoom_render_native(&view,188172));
    assert(!single_reads && windows[0].strip_plane_scaled);
}
static void test_firefox_without_accessibility(void) {
    for(unsigned retained=0;retained<=1;retained++) {
        reset();
        if(!retained) { CFRelease(windows[0].ref); windows[0].ref=NULL; }
        app.firefox_ax_unavailable=retained;
        windows[0].strip_width=560; // A stale saved size cannot be applied via AX.
        windows[0].strip_height=690;
        unsigned prior=server_moves;
        assert(hwm_zoom_render_native(&view,10));
        drain();
        for(int i=0;i<3;i++) if(!hwm_zoom_render_native(&view,11+i)) break;
        assert(server_moves-prior==1+retained);
        assert(windows[0].strip_width==400 && windows[0].strip_height==600);
        assert(!windows[0].strip_plane_scaled && !windows[0].strip_offscreen);
        assert(CGRectEqualToRect(native[0],shown[0]));
        assert(!size_calls && position_calls==1-retained);
        app.firefox_ax_unavailable=false;
    }
}
static void test_duplicate_visible_leaf(void)
{
    reset(); nodes[1].window_list[0]=1;
    assert(hwm_zoom_render_native(&view,10)); drain();
    assert(snapshot_count==1 && projections==1 && position_calls==1);
    assert(!hwm_zoom_render_native(&view,11));
    assert(!windows[0].strip_plane_scaled && !windows[0].strip_offscreen);
}

static void test_split_owned_native_size_adoption(void)
{
    reset();
    tile_transaction_active=true;tile_assigned_width=400;tile_assigned_height=600;
    native[0].size=CGSizeMake(500,600);
    (void)hwm_zoom_render_native(&view,10);
    assert(windows[0].strip_width==500);
    assert(tile_adoption_begins==1 && tile_adoption_ends==1 && tile_assigned_width==500);
    if(hwm_zoom_group) drain();

    reset();
    tile_transaction_active=true;tile_assigned_width=400;tile_assigned_height=600;
    CFRelease(windows[0].ref); windows[0].ref=NULL;
    native[0].size=CGSizeMake(500,600);
    (void)hwm_zoom_render_native(&view,10);
    assert(windows[0].strip_width==500);
    assert(tile_adoption_begins==1 && tile_adoption_ends==1 && tile_assigned_width==500);
    if(hwm_zoom_group) drain();

    reset();
    tile_transaction_active=true;tile_assigned_width=400;tile_assigned_height=600;
    hwm_zoom_native_adopt(&view,&windows[0],CGRectMake(100,100,500,600),10);
    assert(tile_adoption_begins==1 && tile_adoption_ends==1 && tile_assigned_width==500);

    /* A subsequent explicit resize is not claimed by the transaction. */
    reset();
    tile_transaction_active=true;tile_assigned_width=400;tile_assigned_height=600;
    windows[0].strip_width=450;
    hwm_zoom_native_adopt(&view,&windows[0],CGRectMake(100,100,500,600),10);
    assert(tile_adoption_begins==0 && tile_assigned_width==400);
}

int main(void) { @autoreleasepool {
    test_split_owned_native_size_adoption();
    test_reveal_repairs_lost_presentation();
    test_duplicate_visible_leaf();
    test_firefox_without_accessibility();
    test_visible_snapshot();
    test_handoff_waits_and_preserves_sizes();test_native_failure_does_not_block_input();
    test_native_job_waits_for_appkit_and_server_agreement();
    test_failed_placement_recovers_without_blocking_other_apps();
    reset(); center_on_other=true;
    windows[0].strip_world_x=-320;
    windows[0].strip_width=windows[0].strip_from_width=610;
    windows[0].strip_height=windows[0].strip_from_height=576;
    if(!hwm_zoom_restore_sizes) hwm_zoom_restore_sizes=[NSMutableSet new];
    [hwm_zoom_restore_sizes addObject:@1];
    assert(hwm_zoom_render_native(&view,10));drain();
    assert(!hwm_zoom_render_native(&view,11));
    assert(windows[0].strip_plane_scaled && !hwm_zoom_size_restoring(1));
    assert(CGPointEqualToPoint(native[0].origin,hwm_bounds(&view).origin));
    assert(native[0].size.width==610 && native[0].size.height==576 && shown[0].origin.x==-308);
    center_on_other=false;
    test_partial_seam_keeps_native_on_home_display();
    test_delayed_pullback_after_release();
    test_top_edge_clamp_keeps_the_window_visible();
    test_pixel_rounding_does_not_restart_projection();
    test_cancelled_queue_never_issues_position();
    test_zoom_never_resizes_an_app_changed_window();
    test_saved_layout_size_is_restored_explicitly();
    reset(); app.ref=CFRetain(windows[0].ref);
    assert(hwm_zoom_render_native(&view,10));drain();
    assert(position_calls==2 && burst_begins==2 && burst_ends==2);
    CFRelease(app.ref); app.ref=NULL;
    test_native_resize_releases_shared_app_burst_on_failure();
    test_cancel_while_waiting_for_app_gate();
    test_early_native_notification_remains_pending();
    test_pending_async_size_is_not_adopted_early();
    test_two_window_screen_split_resizes_both_apps();
    test_slow_window_does_not_block_ready_window();
    test_native_camera_animation_keeps_input_live();
    test_native_paint_lag_never_hides_or_reissues_placement();
    hwm_zoom_cancel_native();puts("native zoom: native input, failure isolation, cancellation, and handoff passed");
    assert(hwm_zoom_native_diagnostics().count>0);
}return 0; }
