/* Exercise the production layout/renderer with deterministic OS boundaries.
 * No Accessibility permission, real windows, or running daemon are needed. */
#import <Cocoa/Cocoa.h>
#pragma clang diagnostic ignored "-Wunused-function"
#include <assert.h>
#include <stdio.h>
#include <stdatomic.h>
#include <os/lock.h>
#include "../src/strip_columns.h"
#include "../src/plane_click_runtime.h"
static _Atomic bool hwm_workspace_browsing;
#include "../src/plane_mouse.h"
#include "../src/plane_commands.h"
static bool hwm_plane_pan_press;
static void hwm_menu_status(void) {}
#include "../src/plane_geometry.h"
#include "../src/focus_policy.h"

#define VIEW_STRIP 1
#define VIEW_IS_DIRTY 1
#define LAYER_AUTO 0
#define LAYER_BELOW -1
#define LAYER_NORMAL 0
#define MOUSE_MODE_NONE 0
#define MOUSE_MODE_MOVE 1
#define MOUSE_MODE_RESIZE 2
#define HANDLE_LEFT 4
#define HANDLE_RIGHT 8
#define HANDLE_TOP 1
#define HANDLE_BOTTOM 2
#define WINDOW_RESIZABLE 8
#define WINDOW_MINIMIZE 1
#define WINDOW_FULLSCREEN 2
#define WINDOW_FLOAT 4
#define table_for(declaration,table,body) for(int slot=0;slot<4;slot++) { declaration=&windows[slot]; body; }
#define AX_ENHANCED_UI_WORKAROUND(ref, body) do { (void)(ref); body; } while(0)
struct area { double x,y,w,h; };
struct application { int ref; bool is_hidden; pid_t pid; char *name; };
struct window {
    double strip_native_verified_at; uint64_t strip_native_verified_epoch;
    uint32_t id; struct application *application;
    uint64_t strip_launch_space;
    uint32_t strip_launch_opener;
    pid_t strip_launch_opener_pid;
    double strip_added,strip_launch_opener_added;
    CGPoint strip_launch_camera;
    bool strip_launch_camera_valid;
    CGRect frame,strip_last_frame;
    uint64_t strip_column;
    double strip_min_width;
    double strip_weight,strip_width,strip_height,strip_world_x,strip_world_y;
    double strip_from_x,strip_from_y,strip_from_width,strip_from_height;
    double strip_vel_x,strip_vel_y,strip_vel_width,strip_vel_height;
    double strip_start,strip_last_offset,strip_last_camera_y,strip_last_plane_scale,strip_size_sent_at;
    double strip_native_resize_until;
    unsigned int strip_native_resize_events;
    bool strip_size_confirmed,strip_native_resize_pending,strip_native_move_pending,strip_native_move_confirmed,strip_transform_dirty;
    bool strip_initialized,strip_placed,strip_full_width,strip_size_pending,strip_offscreen;
    int layer;
    bool floating,strip_float_animating,strip_close_pending;
    CGRect strip_float_from,strip_float_last,strip_float_target;
    double strip_float_start,strip_close_start;
    float strip_close_alpha;
    double strip_fade_start,strip_fade_duration;
    uint64_t strip_fade_delivery;
    float strip_fade_from,strip_fade_to;
    double strip_close_restore_at;
    bool strip_plane_scaled,strip_close_ghost;
    int strip_shelf; double strip_last_shift; float strip_rule_alpha,strip_alpha;
    int strip_native_failures; bool strip_native_riding;
    uint32_t strip_plane_display; double strip_plane_pinned; bool strip_plane_carried;
};
struct window_node { int window_count; uint32_t window_list[1]; struct window_node *next; struct area area; };
struct view { int layout,window_gap; struct window_node *root; double strip_offset,strip_projected_until; bool strip_scrolling; uint64_t sid; };
static struct { int unused; uint32_t focused_window_id; } g_window_manager;
static struct { struct window *window; CGPoint down_location; CGRect window_frame; int current_action,direction; } g_mouse_state;
static int g_connection;
static bool hwm_ready=true,hwm_paused,hwm_overview_active,hwm_state_pending,hwm_backend_ok=true;
static bool __pending_gesture;
static uint32_t hwm_drag_window,hwm_close_source,hwm_feedback_focus_id;
static uint64_t hwm_close_space;
static uint64_t hwm_mouse_pointer_generation;
static int hwm_mouse_pointer_button=-1;
static double hwm_duration=.24,hwm_close_time,hwm_last_input;
static double hwm_plane_scale=1;
static bool hwm_plane_y_scrolling,hwm_plane_fit_active,hwm_camera_animating,hwm_camera_wheel;
static double test_camera_y;
static double hwm_plane_camera_y(double now) { (void)now; return test_camera_y; }
static uint64_t hwm_move_failures,hwm_resize_operations;
static struct window windows[4];
static struct window_node nodes[4];
static struct application application;
static struct view view;
static struct view *hwm_view(void) { return &view; }
static CGRect actual[4],projected[4];
static double test_scales[4];
static double clock_now=10;
static int ax_calls,moves,disable_calls,update_depth;
static bool move_fails,clamp_native_sizes;
static float alphas[4];
static int close_calls;
static double hwm_now(void) { return clock_now; }
static double horizontal_ease(double p) { return hstrip_ease(p); }
static void hwm_wake(void) {}
static CGRect hwm_bounds(struct view *v) { (void)v; return CGRectMake(12,51,1200,900); }
static CGRect hwm_screen(struct view *v) { (void)v; return CGRectMake(0,0,1224,963); }
static double surface_top;
static CGRect hwm_display_surface(struct view *v) {
    CGRect r=hwm_screen(v); r.origin.y-=surface_top; r.size.height+=surface_top; return r;
}
static double hwm_offset(struct view *v,double now) { (void)now; return v->strip_offset; }
static struct window_node *window_node_find_first_leaf(struct window_node *n) { return n; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { return n->next; }
static struct window *window_manager_find_window(void *manager,uint32_t id) { (void)manager; return id>=1 && id<=4 ? &windows[id-1] : NULL; }
static struct view *window_manager_find_managed_window(void *manager,struct window *w) { (void)manager; return w->floating?NULL:&view; }
static bool window_check_flag(struct window *w,int flag) { (void)w; return flag==WINDOW_RESIZABLE; }
static CGError SLSGetWindowAlpha(int connection,uint32_t id,float *alpha) { (void)connection; *alpha=alphas[id-1]; return kCGErrorSuccess; }
static double fade_duration[4];
static bool plane_alpha_supported,ordered_fade=true;
static bool scripting_addition_ordered_fade_supported(void) { return ordered_fade; }
static bool scripting_addition_plane_alpha_supported(void) { return plane_alpha_supported; }
static int opacity_writes[4];
static bool fail_opacity;
static bool scripting_addition_set_opacity(uint32_t id,float alpha,double duration) { ++opacity_writes[id-1]; if(fail_opacity) return false; fade_duration[id-1]=duration; alphas[id-1]=alpha; return true; }
static int scale_calls;
static int plane_transform_calls[4];
static bool scripting_addition_scale_window(uint32_t id,float x,float y,float w,float h) { (void)id; (void)x; (void)y; (void)w; (void)h; ++scale_calls; return true; }
static bool scripting_addition_set_plane_transform(uint32_t id,double x,double y,double scale) {
    ++plane_transform_calls[id-1];
    ++scale_calls; if(move_fails) return false;
    if(!isfinite(x)) x=actual[id-1].origin.x;
    if(!isfinite(y)) y=actual[id-1].origin.y;
    test_scales[id-1]=scale;
    projected[id-1]=CGRectMake(x,y,actual[id-1].size.width*scale,actual[id-1].size.height*scale);
    return true;
}
static uint32_t restoring_id;
static bool hwm_zoom_size_restoring(uint32_t id) { return id==restoring_id; }
static bool scripting_addition_set_plane_transform_xy(uint32_t id,double x,double y,double sx,double sy) {
    if(!scripting_addition_set_plane_transform(id,x,y,sx)) return false;
    projected[id-1].size.height=actual[id-1].size.height*sy;
    return true;
}
static bool native_ride_supported;
static int native_ride_calls[4];
static bool scripting_addition_plane_native_supported(void) { return native_ride_supported; }
static bool scripting_addition_set_plane_native(uint32_t id,double x,double y) {
    ++native_ride_calls[id-1]; if(move_fails) return false;
    actual[id-1].origin=CGPointMake(x,y); projected[id-1]=actual[id-1]; test_scales[id-1]=1;
    return true;
}
static int test_hit_level;
static CGError SLSGetWindowLevel(int cid,uint32_t wid,int *level) { (void)cid; (void)wid; *level=test_hit_level; return kCGErrorSuccess; }
static bool window_manager_close_window(struct window *w) { (void)w; ++close_calls; return false; }
static struct window_node *view_find_window_node(struct view *v,uint32_t id) { for(struct window_node *n=v->root;n;n=n->next) if(n->window_list[0]==id) return n; return NULL; }
static void view_clear_flag(struct view *v,int flag) { (void)v; (void)flag; }
static int bounds_reads;
static CGError SLSGetWindowBounds(int connection,uint32_t id,CGRect *frame) { ++bounds_reads; (void)connection; *frame=actual[id-1]; return kCGErrorSuccess; }
static CGPoint test_cursor;
static void SLSDisableUpdate(int connection) { (void)connection; assert(update_depth==0); ++update_depth; ++disable_calls; }
static void SLSReenableUpdate(int connection) { (void)connection; assert(update_depth==1); --update_depth; }
static int test_layer[4];
static unsigned tile_raise_count;
static bool scripting_addition_order_window(uint32_t id,int order,uint32_t relative) {
    assert(id>=1 && id<=4 && order==1 && relative==0); ++tile_raise_count; return true;
}
static bool scripting_addition_set_layer(uint32_t id,int layer) { test_layer[id-1]=layer; return true; }
static int sa_batch_depth, sa_batch_flushes;
static bool sa_batch_fails;
static void (*sa_batch_barrier)(void);
static void scripting_addition_batch_set_barrier(void (*barrier)(void)) { sa_batch_barrier=barrier; }
static void scripting_addition_batch_begin(void) { ++sa_batch_depth; }
static bool scripting_addition_batch_flush(void) { if(sa_batch_depth>0 && sa_batch_barrier) sa_batch_barrier(); ++sa_batch_flushes; return !sa_batch_fails; }
static bool scripting_addition_batch_end(void) { assert(sa_batch_depth>0); --sa_batch_depth; return sa_batch_depth>0?true:scripting_addition_batch_flush(); }
// The fake helper applies everything at once, so a deferred reply is already in.
static bool scripting_addition_batch_end_deferred(void) { return scripting_addition_batch_end(); }
static bool scripting_addition_move_window(uint32_t id,double x,double y) { ++moves; if(move_fails) return false; actual[id-1].origin=CGPointMake(x,y); return true; }
static void window_manager_resize_window(struct window *w,double width,double height) {
    ++ax_calls;
    if(clamp_native_sizes) { width=fmin(width,1224-actual[w->id-1].origin.x); height=fmin(height,963-actual[w->id-1].origin.y); }
    actual[w->id-1].size=CGSizeMake(width,height);
    projected[w->id-1].size=CGSizeMake(width*test_scales[w->id-1],height*test_scales[w->id-1]);
}
static void hwm_column_width(struct view *v,struct window *w,double width) { (void)v; w->strip_width=width; }
static uint32_t hidden_tab;
static __attribute__((unused)) bool hwm_workflow_tab_geometry(struct view *v,struct window *w,double *y,double *height) { (void)v; (void)w; (void)y; (void)height; return false; }
static bool hwm_workflow_tab_hidden(struct window *w) { return w->id==hidden_tab; }
static void hwm_resize_submit(struct window *w,CGRect f,bool full) { (void)full; window_manager_resize_window(w,f.size.width,f.size.height); }
static bool resize_busy;
static unsigned resize_cancellations;
static bool hwm_ax_cancel_resize(uint32_t id) { (void)id; ++resize_cancellations; return !resize_busy; }
static bool hwm_resize_busy(struct window *w) { (void)w; return resize_busy; }
static void hwm_close_submit(struct window *w) { window_manager_close_window(w); }
static bool hwm_window_left_strip(struct window *w) { (void)w; return false; }
/* Native fullscreen has its own test (plane_fullscreen_test.m); here no
 * tile goes fullscreen and every frame may be adopted. */
static int fullscreen_deferred,fullscreen_queries;
static void hwm_fullscreen_defer(struct window *w) { (void)w; ++fullscreen_deferred; }
static bool hwm_fullscreen_began(struct window *w,struct view *v) { (void)w; (void)v; ++fullscreen_queries; return false; }
static bool hwm_fullscreen_frame_adoptable(struct window *w,CGRect f) { (void)w; (void)f; return true; }
static void hwm_plane_border_batch_failed(void) {}
static void hwm_plane_labels_batch_failed(void) {}
/* One display: the plane is the only one (plane_displays.m). */
static bool hwm_view_live(struct view *v) { return v==&view; }
static HWMPlaneCamera hwm_view_camera(struct view *v,double now) { return (HWMPlaneCamera){v->strip_offset,hwm_plane_camera_y(now),hwm_plane_scale}; }
static uint32_t hwm_planes_display_of(uint64_t sid) { (void)sid; return 0; }
static bool test_screen_left;
static bool hwm_planes_spills(CGRect f) { (void)f; return false; }
static bool hwm_planes_overlaps_other(CGRect f) { return test_screen_left && CGRectGetMinX(f)<0; }
static bool hwm_planes_make_live(struct view *v) { return v==&view; }
static HWMPlaneRect hwm_planes_live_display(void) { return (HWMPlaneRect){0,0,0,0}; }
static bool test_other_display;
static bool hwm_planes_drag_elsewhere(CGPoint p) { (void)p; return test_other_display; }
static void hwm_planes_drag_hop(struct window *w,CGPoint p) { (void)w; (void)p; }
static void hwm_planes_drag_hop_end(struct window *w) { (void)w; }
static bool hwm_planes_carry(struct window *w,struct view *v,CGPoint p) { (void)w; (void)v; (void)p; return false; }
static uint64_t hwm_planes_hop_space;
#include "../src/strip_layout.m"
static bool hwm_borders_external;
static CGError SLSGetWindowOwner(int connection,uint32_t wid,int *owner) { (void)connection; (void)wid; *owner=1; return kCGErrorSuccess; }
static CGError SLSConnectionGetPID(int owner,pid_t *pid) { (void)owner; *pid=application.pid; return kCGErrorSuccess; }
static CFArrayRef SLSCopyAssociatedWindows(int connection,uint32_t wid) { (void)connection; (void)wid; return NULL; }
static CFArrayRef test_border_list(CGWindowListOption option,CGWindowID wid) {
    (void)option; (void)wid;
    CFDictionaryRef bounds=CGRectCreateDictionaryRepresentation(actual[3]);
    NSArray *list=@[@{(id)kCGWindowOwnerName:@"borders",(id)kCGWindowNumber:@4,
                     (id)kCGWindowOwnerPID:@(application.pid),(id)kCGWindowBounds:(id)bounds}];
    CFRelease(bounds); return (CFArrayRef)[list copy];
}
#define CGWindowListCopyWindowInfo test_border_list
#define HWM_VISIBILITY_SCHEDULE(work) (work)()
#include "../src/strip_visibility.m"
#undef HWM_VISIBILITY_SCHEDULE
#undef CGWindowListCopyWindowInfo
static int undo_captures;
static void hwm_undo_capture(void) { ++undo_captures; }
static void hwm_hold_focus(void) {}
static CGPoint hwm_drag_world_origin,hwm_drag_world_start,hwm_drag_pointer_origin,hwm_drag_point,hwm_drag_move;
static double hwm_drag_camera_x,hwm_drag_camera_y,hwm_drag_scale;
static bool hwm_drag_shadow,hwm_drag_move_pending,hwm_drag_cancelled,hwm_plane_pick_automatic,hwm_drag_native,hwm_drag_native_moved;
static _Atomic bool hwm_drag_release_pending;
#include "../src/plane_pointer_sample.h"
static uint64_t hwm_prof_drag_events;
static uint32_t hwm_plane_pick_window;
static CGPoint hwm_plane_pick_origin;
static void scripting_addition_set_shadow(uint32_t id,bool shadow) { (void)id; (void)shadow; }
static bool hwm_drag_camera_owned;
static bool hwm_plane_selecting,hwm_nav_pending,hwm_nav_automatic,hwm_settle_pending,hwm_magnetic_centering=true,hwm_auto_center=true;
static double hwm_auto_center_radius=120,hwm_scroll_omega=22,hwm_scroll_current_velocity,hwm_plane_y_current_velocity;
static bool hwm_pan_momentum=true;
static uint32_t hwm_nav_window;
static double hwm_nav_time;
static double hwm_drag_tick_time;
static HWMPlaneEdgePan hwm_drag_edge_pan;
static double hwm_drag_edge_panned_at=-10;
static void hwm_plane_set_camera(struct view *v,double x,double y,bool animate);
static bool presentation_unavailable;
static CFArrayRef test_presentation_list(CGWindowListOption option,CGWindowID wid) {
    (void)option;
    if(presentation_unavailable) return NULL;
    CGRect f=wid>=1 && wid<=4 ? projected[wid-1] : CGRectZero;
    CFDictionaryRef bounds=CGRectCreateDictionaryRepresentation(f);
    NSArray *list=@[@{(id)kCGWindowNumber:@(wid),(id)kCGWindowBounds:(id)bounds}];
    CFRelease(bounds); return (CFArrayRef)[list copy];
}
static int test_presentation_rects(const uint32_t *wids,int count,uint32_t *ids,CGRect *rects) {
    int found=0;
    for(int i=0;i<count;i++) {
        CFArrayRef list=test_presentation_list(kCGWindowListOptionIncludingWindow,wids[i]);
        if(!list) continue;
        ids[found]=wids[i];
        CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)((NSArray *)list)[0][(id)kCGWindowBounds],&rects[found++]);
        CFRelease(list);
    }
    return found;
}
#define HWM_PRESENTATION_SCREEN_RECTS
#define hwm_plane_screen_rects test_presentation_rects
#include "../src/plane_presentation.h"
#undef hwm_plane_screen_rects
static bool drag_read_late;
static int hwm_drag_read_frames(uint32_t wid,CGRect *native,CGRect *displayed)
{
    if(drag_read_late) return -1;
    return SLSGetWindowBounds(0,wid,native)==kCGErrorSuccess && hwm_plane_displayed_frame(wid,displayed);
}
#define WINDOW_SHADOW 16
// This fixture isolates a single drag. Multi-window cases use plane_groups_test.
static bool hwm_group_is_marked(uint32_t id) { (void)id; return false; }
static bool hwm_group_tile_selected(void) { return false; }
static bool hwm_group_drag_active(void) { return false; }
static void hwm_group_drag_begin(struct view *v,struct window *w) { (void)v;(void)w; }
static void hwm_group_drag_move(struct view *v,struct window *w,CGPoint p) { (void)v;(void)w;(void)p; }
static void hwm_group_drag_finish(struct view *v,struct window *w,bool c) { (void)v;(void)w;(void)c; }
static void hwm_group_resize_begin(struct view *v,struct window *w,unsigned e) { (void)v;(void)w;(void)e; }
static CGRect hwm_group_resize_limit(CGRect f) { return f; }
static void hwm_group_resize_finish(struct view *v,struct window *w) { (void)v;(void)w; }
#include "../src/plane_drag_begin.m"
#include "../src/strip_interaction.m"
static int event_settles;
static void horizontal_event_settle(void) { ++event_settles; }
#include "../src/strip_renderer.m"
static uint64_t hwm_alpha_resyncs;
static bool window_manager_is_plane_window(struct window *w) { return w->application!=NULL; }
static bool window_manager_is_window_eligible(struct window *w) { return w->application!=NULL; }
#include "../src/window_transitions.m"
static double hwm_motion_scale=1,hwm_drag_present_total_ms,hwm_drag_present_max_ms;
static uint64_t hwm_drag_present_count;
static int drag_border_calls;
static CGRect drag_border_frame;
static bool drag_border_fails;
static bool hwm_plane_border_drag(uint32_t wid,CGRect projected_frame) {
    (void)wid; drag_border_frame=projected_frame; assert(sa_batch_depth>0); assert(update_depth==0); ++drag_border_calls; return !drag_border_fails;
}
static void hwm_plane_border_drag_failed(void) {}
static struct window *hwm_tile(uint32_t id) { return window_manager_find_window(&g_window_manager,id); }
static bool test_preview_visible,hwm_preview_hiding;
#define hwm_preview_visible test_preview_visible
static int test_prepared,test_shown;
static void hwm_preview_split_prepare(const CGRect *slots,size_t count,size_t moving,const char (*labels)[48]) {
    assert(slots && count>=2 && moving<count && labels && !test_preview_visible); ++test_prepared;
}
static CGRect test_preview_frame;
static int test_preview_edge,test_haptic_engages,test_haptic_commits;
static void hwm_haptic(int kind) { if(kind) ++test_haptic_commits; else ++test_haptic_engages; }
static HWMPlaneSnapSeam test_preview_seams[HWM_PLANE_SNAP_SEAMS];
static size_t test_preview_seam_count;
static double test_preview_gutter;
static void hwm_preview_snap_show(CGRect frame,const HWMPlaneSnapSeam *seams,size_t count,double gutter) {
    test_preview_frame=frame; test_preview_edge=count?seams[0].edge:-1; test_preview_visible=true;
    test_preview_seam_count=count; test_preview_gutter=gutter;
    for(size_t i=0;i<count;i++) test_preview_seams[i]=seams[i];
}
#define HWM_PREVIEW_LABEL 48
static CGRect test_preview_slots[4];
static size_t test_preview_slot_count,test_preview_moving,test_preview_ahead_count;
static char test_preview_labels[4][HWM_PREVIEW_LABEL];
static void hwm_preview_split_show(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL]) {
    ++test_shown; test_preview_frame=slots[0];
    for(size_t i=0;i<count && i<4;i++) {
        test_preview_frame=CGRectUnion(test_preview_frame,slots[i]); test_preview_slots[i]=slots[i];
        snprintf(test_preview_labels[i],HWM_PREVIEW_LABEL,"%s",labels[i]);
    }
    test_preview_slot_count=count; test_preview_moving=moving; test_preview_visible=true;
    test_preview_ahead_count=0;
}
/* The arrangement painted ahead: what choosing the other side would show. */
static CGRect test_preview_ahead_slots[4];
static size_t test_preview_ahead_moving;
static char test_preview_ahead_labels[4][HWM_PREVIEW_LABEL];
static void hwm_preview_split_ahead(const CGRect *slots,size_t count,size_t moving,const char (*labels)[HWM_PREVIEW_LABEL]) {
    for(size_t i=0;i<count && i<4;i++) {
        test_preview_ahead_slots[i]=slots[i];
        snprintf(test_preview_ahead_labels[i],HWM_PREVIEW_LABEL,"%s",labels[i]);
    }
    test_preview_ahead_count=count; test_preview_ahead_moving=moving;
}
static void hwm_preview_hide(void) { test_preview_visible=false; }
static void hwm_preview_hide_immediately(void) { test_preview_visible=false; }
#include "../src/plane_split.m"
#include "../src/plane_snap.m"
#include "../src/plane_drag.m"
static void hwm_hud(NSString *text) { (void)text; }
#define HWM_NATIVE_ZOOM 1
static _Atomic uint64_t hwm_zoom_epoch=1;
static bool hwm_zoom_native_busy(uint32_t id) { (void)id; return false; }
#include "../src/plane_tile_commit.m"
#undef HWM_NATIVE_ZOOM
static bool hwm_suspended;
static uint32_t hwm_preserve_focus_window;
static double hwm_preserve_focus_until;
static struct window *hwm_action_window(void) { return &windows[0]; }
static void hwm_plane_set_camera(struct view *v,double x,double y,bool animate) { (void)animate; v->strip_offset=x; test_camera_y=y; }
static void hwm_plane_transition_to(struct view *v,double x,double y,double scale,bool animate) {
    hwm_plane_set_camera(v,x,y,animate); hwm_plane_scale=scale; hwm_plane_fit_active=fabs(scale-1)>.001;
}
static void hwm_plane_actual_size(struct view *v) { hwm_plane_transition_to(v,v->strip_offset,test_camera_y,1,true); }
#include "../src/plane_actions.m"
static struct window *selection_hit;

static struct window *window_manager_find_window_at_point(void *manager,CGPoint point) { (void)manager; (void)point; return selection_hit; }
static void hwm_feedback_focus(void *old,struct window *next) { (void)old; (void)next; }
#define HWM_PINCH_FLOOR .2
#include "../src/plane_selection.m"
static void hwm_plane_camera_stop(struct view *v,double now) { (void)v; (void)now; hwm_camera_animating=false; }
#include "../src/plane_pointer.m"
#define hwm_plane_y test_camera_y
static void window_manager_resize_window_relative_internal(struct window *w,CGRect frame,int direction,double dx,double dy,bool animate) { (void)w; (void)frame; (void)direction; (void)dx; (void)dy; (void)animate; assert(!"unexpected native modifier resize in pointer regression"); }
/* The renderer polls the physical Command key; tests own that state. */
static CGEventFlags test_modifier_flags;
static CGEventFlags test_flags_state(CGEventSourceStateID state) { (void)state; return test_modifier_flags; }
#define CGEventSourceFlagsState test_flags_state
static bool test_item_layer;
static int test_item_probes;
static bool test_item_probe(uint64_t generation,CGPoint point,double now)
{
    (void)point; (void)now; assert(generation); ++test_item_probes;
    return test_item_layer;
}
static void hwm_plane_clear_legacy_pointer(struct window *w)
{
    assert(!w); g_mouse_state.window=NULL; hwm_mouse_pointer_button=-1; hwm_mouse_pointer_generation=0;
}
#pragma push_macro("CGEventSourceButtonState")
#undef CGEventSourceButtonState
#define CGEventSourceButtonState(source,button) true
#define HWM_ITEM_DRAG_PROBE test_item_probe
#include "../src/plane_motion.m"
#undef HWM_ITEM_DRAG_PROBE
#pragma pop_macro("CGEventSourceButtonState")
#undef CGEventSourceFlagsState
static uint32_t hwm_plane_border_id,test_hit_id=1;
static bool hwm_plane_border_owns(uint32_t id) { return id && id==hwm_plane_border_id; }
static int test_hit_owner=1,g_event_loop;
enum { HORIZONTAL_INPUT, HWM_PLANE_RESIZE, HWM_PLANE_PICK, HWM_MIDDLE_PAN };
static bool hwm_plane_select_click;
static _Atomic bool hwm_plane_pick_drag_queued;
static int test_action;
static void *test_input;
static void event_loop_post(void *loop,int type,void *input,int action) {
    (void)loop; assert(type==HORIZONTAL_INPUT); assert(!test_input); test_input=input; test_action=action;
}
static void SLSFindWindowAndOwner(int cid,uint32_t relative,int direction,int flags,CGPoint *point,CGPoint *local,uint32_t *wid,int *owner) {
    (void)cid; (void)relative; (void)direction; (void)flags; (void)point; (void)local; *wid=test_hit_id; *owner=test_hit_owner;
}
/* Window labels are covered by plane_labels_test.m; here the outline is the only overlay. */
static bool hwm_plane_overlay_owns(uint32_t id) { return hwm_plane_border_owns(id); }
static void hwm_plane_overlay_look_through(CGPoint *point,CGPoint *local,uint32_t *id,int *owner)
{
    if(*owner==g_connection && hwm_plane_overlay_owns(*id)) SLSFindWindowAndOwner(g_connection,*id,-1,0,point,local,id,owner);
}
#include "../src/plane_resize.m"
#include "../src/plane_pick_event.m"
#include "../src/plane_feedback.m"
static bool hwm_zoom_workspace_contains(CGPoint p) { return p.x>=0; }
static _Atomic uint32_t hwm_live_display=2;
static struct view *hwm_planes_direct_view(CGPoint point,bool starting_middle)
{
    assert(starting_middle);
    if(test_other_display) {
        if(point.x>=0 || point.y<30) return NULL;
        test_other_display=false;
        view.sid=91;
        view.strip_offset=60;
        test_camera_y=45;
    }
    return hwm_view();
}
static bool mission_control_is_active(void) { return false; }
static bool hwm_window_pointer_owned(void) { return hwm_drag_window!=0; }
static void hwm_hover_reset(void) {}
static HWMPlaneCamera hwm_place_now(struct view *v) { return hwm_view_camera(v,clock_now); }
static struct { _Atomic bool down; } hwm_input_guard;
static struct { bool active; } hwm_plane_gesture;
static _Atomic bool hwm_native_touch_active,hwm_plane_hidden;
static bool hwm_zoom_detent_armed;
static CGError SLSGetCurrentCursorLocation(int c,CGPoint *p) { (void)c; *p=CGPointZero; return kCGErrorSuccess; }
#include "../src/plane_pinch_zone.m"
#include "../src/plane_mouse_pan.m"
static uint32_t hwm_close_target,hwm_previous_focus,last_handoff;
static double hwm_previous_focus_time;
static uint64_t hwm_close_generation;
static _Atomic uint64_t hwm_close_input;
static pid_t hwm_close_pid;
static bool close_menu;
static bool menu_focus_suppressed(void) { return close_menu; }
static bool hwm_plane_pointer_owned(void) { return hwm_middle_panning() || hwm_drag_window; }
#define EVENT_SECTION(name,body) do { body; } while(0)
#define window_manager_focus_window_with_raise(psn,id,ref) (last_handoff=(id))
#include "../src/plane_close.m"
#undef window_manager_focus_window_with_raise
#undef EVENT_SECTION
static bool resize_event(CGEventType type,CGPoint p,CGEventFlags flags) {
    CGEventRef event=CGEventCreateMouseEvent(NULL,type,p,kCGMouseButtonLeft); CGEventSetFlags(event,flags);
    hwm_pointer_sample_event(type,event);
    bool consumed=hwm_plane_resize_event(type,event); CFRelease(event);
    if(test_input) { void *input=test_input; test_input=NULL; hwm_plane_resize_input(input); }
    return consumed;
}




static void reset(void)
{
    atomic_store(&hwm_workspace_browsing,false);
    atomic_store(&hwm_spring_active,false); atomic_store(&hwm_mouse_mode,false); hwm_plane_pan_press=false;
    hwm_plane_content_discard(); hwm_plane_content_cancelled=false;
    if(hwm_plane_replay_down) { CFRelease(hwm_plane_replay_down); hwm_plane_replay_down=NULL; }
    tile_raise_count=0; hwm_tile_reset(); hwm_tile_split.active=false; hwm_snap_declined=false;
    hwm_click_history_reset(); hwm_click_native_pending=0;
    resize_cancellations=0; hwm_drag_snap_reset(); hwm_snap_ease_reset(); hwm_snap_free=false; test_haptic_engages=test_haptic_commits=0; test_preview_seam_count=0;
    test_preview_visible=false; test_preview_frame=CGRectNull; presentation_unavailable=false; sa_batch_fails=false;
    hwm_drag_native=false; hwm_drag_native_sampled_at=hwm_drag_edge_panned_at=-10;
    hwm_drag_native_press_sampled=false; hwm_drag_pointer_generation=0;
    test_item_probes=0; test_item_layer=test_other_display=false;
    hwm_item_drag=(HWMItemDrag){0}; atomic_store(&hwm_item_cancelled,0);
    hwm_pointer_sample_reset(); hwm_drag_edge_pan=(HWMPlaneEdgePan){0};
    hwm_plane_pick_automatic=false; hwm_plane_select_click=false; atomic_store(&hwm_drag_release_pending,false);
    atomic_store(&hwm_plane_pick_drag_queued,false);
    atomic_store(&hwm_plane_pick_drag_generation,0); hwm_plane_pick_queued_drag_allowed=false; hwm_plane_pick_dispatch_generation=0;
    atomic_store(&hwm_resize_captured,false); hwm_resize_owned=false; hwm_resize_releasing=false; resize_busy=false;
    hwm_paused=false; hwm_suspended=false; test_hit_owner=1; test_hit_id=1;
    hwm_drag_window=0; hwm_plane_pick_window=0; hwm_drag_move_pending=false; hwm_plane_selecting=false;
    hidden_tab=0; hwm_plane_scale=1; hwm_plane_fit_active=false; test_camera_y=0;
    memset(windows,0,sizeof(windows)); memset(nodes,0,sizeof(nodes));
    view=(struct view){.layout=VIEW_STRIP,.window_gap=12,.root=nodes};
    clock_now=10; hwm_last_input=0; __pending_gesture=false;
    hwm_move_failures=0; hwm_resize_operations=0; ax_calls=0; moves=0; disable_calls=0; update_depth=0;
    hwm_backend_ok=true; move_fails=false; clamp_native_sizes=false;
    hwm_shelf=0; hwm_shelf_from=0; hwm_shelf_start=-100; memset(hwm_shelf_offsets,0,sizeof(hwm_shelf_offsets));
    g_mouse_state.window=NULL; hwm_mouse_pointer_generation=0; hwm_mouse_pointer_button=-1; close_calls=0; hwm_edge_window=0; undo_captures=0;
    for(int i=0;i<4;i++) {
        windows[i].id=i+1; windows[i].application=&application;
        windows[i].frame=actual[i]=projected[i]=CGRectMake(100+i*80,100,400,600); test_scales[i]=1;
        windows[i].strip_width=400;
        alphas[i]=.85;
        nodes[i].window_count=1; nodes[i].window_list[0]=i+1;
        nodes[i].next=i<3 ? &nodes[i+1] : NULL;
    }
    hwm_layout(&view,false); hwm_render(&view,clock_now);
    clock_now+=1; hwm_render(&view,clock_now);
    ax_calls=0; moves=0; disable_calls=0; hwm_resize_operations=0;
}
/* At 100% a helper that can move native frames inside the transaction does
 * so: no transform is left on the window, and the frame stays atomic. A window
 * the camera carries above the top edge keeps the presentation transform. */
static void test_first_drag_preserves_restoring_size(void)
{
    reset(); restoring_id=1;
    struct window *w=&windows[0];
    actual[0].size=w->frame.size=CGSizeMake(w->strip_width-210,w->strip_height+24);
    for(int i=0;i<8;i++) {
        view.strip_offset+=10; hwm_plane_scale=i%2?.75:1;
        hwm_render(&view,clock_now+.01*i);
        assert(fabs(projected[0].size.width-w->strip_width*hwm_plane_scale)<.01);
        assert(fabs(projected[0].size.height-w->strip_height*hwm_plane_scale)<.01);
    }
    assert(hwm_resize_operations==0);
    restoring_id=0;
}

static void test_late_size(void)
{
    reset();
    struct window *w=&windows[0];
    w->strip_initialized=false; w->strip_placed=true;
    w->strip_width=840; w->strip_height=415;
    w->strip_world_x=-1304; w->strip_world_y=231;
    hwm_layout(&view,false);
    assert(w->strip_width==840 && w->strip_height==415 && w->strip_world_x==-1304 && w->strip_world_y==231);
}

static void test_close_handoff(void)
{
    for(int scenario=0;scenario<15;scenario++) {
        reset(); view.sid=7; g_window_manager.focused_window_id=1;
        hwm_close_source=hwm_close_target=last_handoff=0;
        hwm_previous_focus=0; application.pid=105; application.is_hidden=false; close_menu=false;
        windows[1].strip_last_frame=CGRectMake(200,120,800,700); hidden_tab=2;
        windows[2].strip_last_frame=CGRectMake(300,120,250,300);
        windows[3].strip_last_frame=CGRectMake(-9000,120,900,700);
        for(int i=1;i<=3;i++) windows[i].strip_offscreen=false;
        if(scenario==8) windows[2].strip_close_pending=true;
        if(scenario>=13) {
            hwm_previous_focus=1; hwm_previous_focus_time=clock_now;
            g_window_manager.focused_window_id=4;
            view.strip_scrolling=true;
        }
        hwm_close_prepare(&windows[0],false);
        if(scenario==8) { assert(!hwm_close_target); continue; }
        assert(hwm_close_target==3 && hwm_close_source==1);
        struct view other={.layout=VIEW_STRIP,.sid=42};
        hwm_layout(&other,false);
        assert(hwm_close_source==1 && hwm_close_tick(&view,clock_now+.08));
        // A refused close cannot raise another app.
        if(scenario==7) { assert(!hwm_close_tick(&view,clock_now+2) && !last_handoff); continue; }
        view.root=nodes+1; hwm_layout(&view,false); assert(!hwm_close_source);
        if(scenario>=10) {
            // The app briefly focused an offscreen sibling. The neighbor
            // receiving focus is only partly visible as that motion starts.
            view.strip_offset=0; test_camera_y=0;
            windows[2].strip_world_x=1000; windows[2].strip_world_y=200;
            windows[2].strip_width=600; windows[2].strip_height=400;
            windows[2].strip_last_frame=CGRectMake(1012,251,600,400);
            view.strip_scrolling=true;
            if(scenario==11) atomic_fetch_add(&hwm_close_input,1);
            if(scenario==12) hwm_scroll_pan_held=true;
            if(scenario>=13) {
                windows[2].strip_last_frame.origin.x=3200;
                windows[2].strip_offscreen=true;
                assert(hwm_close_tick(&view,clock_now+.055) && !last_handoff && view.strip_offset==400);
                if(scenario==14) atomic_fetch_add(&hwm_close_input,1);
                windows[2].strip_offscreen=false;
                windows[2].strip_last_frame.origin.x=612;
                view.strip_scrolling=false;
            }
        }
        switch(scenario) {
            case 1: atomic_fetch_add(&hwm_close_input,1); break;
            case 2: close_menu=true; break;
            case 3: view.sid=12; break;
            case 4: windows[2].application=NULL; break;
            case 5: application.pid++; break;
            case 6: hidden_tab=3; break;
            case 9: windows[2].strip_last_frame.origin.x=-8000; break;
        }
        assert(!hwm_close_tick(&view,clock_now+.06));
        assert(!hwm_close_target && last_handoff==(!scenario || scenario==10 || scenario==13 ? 3 : 0));
        if(scenario>=10) {
            assert(view.strip_offset==(scenario==10 || scenario>=13 ? 400 : 0) && test_camera_y==0);
            hwm_scroll_pan_held=false;
        }
    }
    application.pid=0; close_menu=false; g_window_manager.focused_window_id=0; hwm_preserve_focus_window=0;
}
static void test_terminal_return(void)
{
    // A new terminal can be the only tile visible. Ghostty may immediately
    // focus a distant sibling when this tile is closed.
    struct application browser={.pid=221};
    for(int scenario=0;scenario<=12;scenario++) {
        reset(); view.sid=7; g_window_manager.focused_window_id=1;
        hwm_close_source=hwm_close_target=last_handoff=hwm_previous_focus=0;
        struct window *terminal=&windows[0],*opener=&windows[1];
        opener->application=&browser;
        terminal->strip_launch_space=7; terminal->strip_launch_opener=opener->id;
        terminal->strip_launch_opener_pid=browser.pid;
        terminal->strip_launch_opener_added=opener->strip_added=2;
        for(int i=1;i<4;i++) windows[i].strip_offscreen=true;
        opener->strip_world_x=0; opener->strip_world_y=1024;
        opener->strip_width=1200; opener->strip_height=900;
        if(scenario==1) terminal->strip_launch_space++;
        if(scenario==2) terminal->strip_launch_opener_pid++;
        if(scenario==3) hidden_tab=opener->id;
        if(scenario==4) opener->strip_added++;
        if(scenario==5) terminal->strip_offscreen=true;
        if(scenario==6) atomic_store(&hwm_workspace_browsing,true);
        if(scenario==7) windows[2].strip_offscreen=false;
        if(scenario==8) opener->application=&application;
        if(scenario==11 || scenario==12) {
            opener->strip_height=842;
            terminal->strip_launch_camera_valid=true;
            terminal->strip_launch_camera=CGPointMake(0,scenario==11 ? 1024 : 2000);
        }
        hwm_close_prepare(terminal,scenario==8);
        if(scenario>=1 && scenario<=8) { assert(hwm_close_target==(scenario==7 ? 3 : 0)); continue; }
        assert(hwm_close_target==opener->id && hwm_close_source==1);
        view.root=nodes+1; hwm_layout(&view,false);
        g_window_manager.focused_window_id=4;
        if(scenario==9) atomic_fetch_add(&hwm_close_input,1);
        if(scenario==10) opener->strip_added++;
        if(scenario==9 || scenario==10) { assert(!hwm_close_tick(&view,clock_now+.05) && !last_handoff && !test_camera_y); continue; }
        assert(hwm_close_tick(&view,clock_now+.05) && !last_handoff && test_camera_y==(scenario==12 ? 966 : 1024));
        opener->strip_offscreen=false; opener->strip_last_frame=hwm_bounds(&view);
        assert(!hwm_close_tick(&view,clock_now+.1) && last_handoff==opener->id);
    }
    hwm_close_source=hwm_close_target=g_window_manager.focused_window_id=hwm_preserve_focus_window=0;
}
static void test_native_ride_at_full_size(void)
{
    reset(); native_ride_supported=true; __pending_gesture=true;
    memset(native_ride_calls,0,sizeof(native_ride_calls)); memset(plane_transform_calls,0,sizeof(plane_transform_calls));
    for(int step=1;step<=20;step++) {
        view.strip_offset=step*11.5; clock_now+=1.0/120; hwm_last_input=clock_now;
        hwm_render(&view,clock_now);
    }
    for(int i=0;i<4;i++) {
        if(windows[i].strip_offscreen) continue;
        assert(native_ride_calls[i]>0 && windows[i].strip_native_riding && !windows[i].strip_plane_scaled);
        assert(CGPointEqualToPoint(actual[i].origin,windows[i].strip_last_frame.origin));
    }
    assert(disable_calls==0 && update_depth==0);
    int transforms=plane_transform_calls[0];
    test_camera_y=windows[0].strip_world_y+300; clock_now+=1.0/120; hwm_last_input=clock_now;
    hwm_render(&view,clock_now);
    assert(windows[0].strip_last_frame.origin.y<0 && plane_transform_calls[0]==transforms+1);
    assert(windows[0].strip_plane_scaled && !windows[0].strip_native_riding);
    native_ride_supported=false; test_camera_y=0; __pending_gesture=false;
}
/* At 100% a window comes to rest on whole points: hwm_zoom_render_native
 * rounds its world and camera terms separately, as native frames are whole
 * points. Its motion frames are drawn on the same grid. A world position
 * ending in .5 otherwise rode half a point off its resting frame, and hopped
 * a device pixel when each pan or glide stopped (seen live: 860 -> 861). */
static void test_half_point_world_rests_where_it_rode(void)
{
    reset(); native_ride_supported=true; hwm_surface_scale=2; __pending_gesture=true;
    windows[0].strip_world_x=windows[0].strip_from_x=424.5; windows[0].strip_start=clock_now-10;
    const double cameras[]={100.25,100.5,101,101.75,102,102.4};
    int whole=0;
    for(unsigned k=0;k<sizeof cameras/sizeof *cameras;k++) {
        view.strip_offset=cameras[k]; clock_now+=1.0/60; hwm_last_input=clock_now;
        hwm_render(&view,clock_now);
        assert(!windows[0].strip_offscreen);
        double x=windows[0].strip_last_frame.origin.x;
        assert(x*2==round(x*2)); // Motion still moves a device pixel at a time.
        if(cameras[k]==round(cameras[k])) { assert(x==12+round(424.5)-cameras[k]); ++whole; }
    }
    assert(whole==2);
    /* A window flying from where it was drawn takes the rest offset on over
     * its flight: its first frame is exactly where it already was. */
    view.strip_offset=102; clock_now+=1; hwm_render(&view,clock_now);
    CGRect drawn=windows[0].strip_last_frame;
    windows[0].strip_from_x=(drawn.origin.x-12)+102; windows[0].strip_world_x=600.5; windows[0].strip_start=clock_now;
    windows[0].strip_vel_x=0;
    hwm_render(&view,clock_now);
    assert(fabs(windows[0].strip_last_frame.origin.x-drawn.origin.x)<=.5);
    clock_now+=5; hwm_render(&view,clock_now);
    assert(windows[0].strip_last_frame.origin.x==12+round(600.5)-102);
    __pending_gesture=false; hwm_surface_scale=1; native_ride_supported=false;
}
/* Frames walk the window table for transitions only while one can be live. */
static void test_transition_walks_skip_when_idle(void)
{
    reset(); struct window *w=&windows[1]; alphas[1]=1;
    hwm_transitions_live=false;
    assert(!hwm_render_transitions(clock_now));
    hwm_close_animated(w); assert(hwm_transitions_live);
    clock_now+=.07; assert(hwm_render_transitions(clock_now));
    clock_now+=.1; hwm_render_transitions(clock_now);
    assert(!w->strip_close_pending && w->strip_close_restore_at>0);
    hwm_visibility_set(w,true,CGRectNull); hwm_visibility_set(w,false,CGRectNull);
    assert(alphas[1]==0 && !hwm_plane_window_selectable(&view,w));
    hwm_visibility_set(w,true,CGRectNull);
    assert(hwm_visibility_defer_reveal(w)); hwm_visibility_flush_reveals();
    assert(alphas[1]==0);
    clock_now+=.31; hwm_render_transitions(clock_now); // A refused close is shown again.
    assert(alphas[1]==1 && hwm_plane_window_selectable(&view,w));
    assert(!hwm_render_transitions(clock_now) && !hwm_transitions_live);
}





static void test_visibility_owns_alpha(void)
{
    reset();
    struct window *w=&windows[0];
    hidden_tab=w->id; hwm_render(&view,clock_now);
    assert(w->strip_offscreen && alphas[0]==0);
    int before=opacity_writes[0];
    hwm_inactive_alpha=.7f; hwm_alpha_focus=2;
    hwm_alpha_apply(w,false);
    w->strip_rule_alpha=.6f; hwm_alpha_apply(w,false);
    assert(opacity_writes[0]==before && alphas[0]==0);
    hidden_tab=0; hwm_visibility_set(w,false,CGRectNull);
    assert(w->strip_alpha==.6f && alphas[0]==.6f);
    hwm_render(&view,clock_now+.1);
    assert(opacity_writes[0]==before+1 && !fade_duration[0]);
    w->strip_rule_alpha=0; w->strip_close_restore_at=clock_now+.3;
    hwm_alpha_apply(w,false);
    assert(opacity_writes[0]==before+1);
    w->strip_close_restore_at=0; fail_opacity=true; hwm_alpha_resync=false;
    hwm_alpha_apply(w,false);
    assert(w->strip_alpha==.6f && hwm_alpha_resync);
    fail_opacity=hwm_alpha_resync=false; hwm_alpha_apply(w,false);
    assert(w->strip_alpha==.7f && alphas[0]==.7f);
    hwm_inactive_alpha=1; hwm_alpha_focus=0;
}
static void test_layout_and_display_boundaries(void)
{
    reset(); plane_alpha_supported=true;
    struct window *w=&windows[0];
    test_screen_left=true;
    hwm_scroll_pan_until=clock_now+.09;
    view.strip_offset=500; hwm_render(&view,clock_now);
    assert(w->strip_offscreen && alphas[0]==0);
    view.strip_offset=350; hwm_render(&view,clock_now+.01);
    assert(!w->strip_offscreen && alphas[0]==1);
    // Leave 28 points behind a translucent 33-point menu bar. Even a
    // resting frame must keep it opaque until the actual display edge.
    surface_top=33;
    hwm_scroll_pan_until=0; hwm_last_input=0;
    test_camera_y=51+w->strip_world_y+w->strip_height+5;
    hwm_render(&view,clock_now+.02);
    assert(!w->strip_offscreen && alphas[0]==1);
    test_camera_y+=29;
    hwm_render(&view,clock_now+.03);
    assert(w->strip_offscreen && alphas[0]==0);
    test_camera_y=surface_top=0;
    hwm_render(&view,clock_now+.04);
    assert(!w->strip_offscreen && alphas[0]==1);
    plane_alpha_supported=test_screen_left=false;
    w->strip_from_x=w->strip_world_x;
    w->strip_world_x+=400; w->strip_start=clock_now;
    hwm_render(&view,clock_now+.02);
    struct view other={.layout=VIEW_STRIP,.sid=42};
    assert(hwm_native_placement_ready(&other,clock_now+.10));
    hwm_render(&other,clock_now+.10);
    assert(!hwm_native_placement_ready(&view,clock_now+.10));
    assert(hwm_native_placement_ready(&view,clock_now+hwm_duration+.01));
    hwm_scroll_pan_until=0;
}

/* A helper taking alpha in the transform transaction reveals a window in
 * the frame that moves it on screen, without suspending screen updates. */
static void test_alpha_reveal_joins_frame(void)
{
    reset(); plane_alpha_supported=true;
    struct window *w=&windows[0];
    view.strip_offset=500; clock_now+=1; hwm_last_input=clock_now-1;
    hwm_render(&view,clock_now);
    assert(w->strip_offscreen && alphas[0]==0);
    int freezes=disable_calls; double hidden_x=projected[0].origin.x;
    view.strip_offset=350; hwm_last_input=clock_now+.02;
    hwm_batch_hold=true; hwm_render(&view,clock_now+.02);
    assert(!w->strip_offscreen && alphas[0]==1 && hwm_visibility_reveal_count==0);
    hwm_batch_release(); hwm_visibility_flush_reveals();
    assert(disable_calls==freezes && update_depth==0);
    assert(projected[0].origin.x==hidden_x+150); // Moved and revealed together.
    plane_alpha_supported=false;
}


static void test_plane_camera_and_fit(void)
{
    reset();
    struct window *w=&windows[0];
    w->strip_world_x=-740; w->strip_world_y=420; w->strip_width=400; w->strip_height=300;
    hwm_layout(&view,false);
    view.strip_offset=-300; clock_now+=1; hwm_render(&view,clock_now);
    assert(projected[0].origin.x==round(12-740+300));
    assert(projected[0].origin.y==round(51+420));
    assert(w->strip_world_x==-740 && w->strip_world_y==420);
    ax_calls=0;
    hwm_plane_fit_active=true; hwm_plane_scale=.5; scale_calls=0;
    clock_now+=.02; hwm_render(&view,clock_now);
    assert(w->strip_plane_scaled && scale_calls>0);
    assert(w->strip_width==400 && w->strip_height==300 && ax_calls==0);
    int before=scale_calls;
    hwm_plane_scale=.8; clock_now+=.02; hwm_render(&view,clock_now);
    assert(scale_calls>before && w->strip_last_plane_scale==.8);
    hwm_plane_fit_active=false; hwm_plane_scale=1;
    test_camera_y=-800;
    clock_now+=.02; hwm_render(&view,clock_now);
    assert(w->strip_plane_scaled); // Unit zoom still has a plane translation.
    assert(projected[0].origin.y==round(51+420+800));
    test_camera_y=100000; clock_now+=1; hwm_render(&view,clock_now);
    assert(w->strip_offscreen && w->strip_world_y==420);
}

/* Zoomed out, fit to screen grows the window along its row toward open
 * space: here the others are stacked on its right, so it grows left, and
 * the stack is pushed right as one, keeping its offsets. */
static void test_maximize_at_actual_size(void)
{
    reset(); struct window *w=&windows[0];
    hwm_plane_scale=.5; hwm_plane_fit_active=true;
    view.strip_offset=1000; test_camera_y=-200;
    w->strip_world_x=42; w->strip_world_y=67;
    clamp_native_sizes=true;
    hwm_plane_maximize(&view); hwm_render(&view,clock_now);
    assert(hwm_plane_scale==1 && !hwm_plane_fit_active);
    assert(view.strip_offset==-758 && test_camera_y==67);
    assert(w->strip_world_x==-758 && w->strip_world_y==67);
    assert(w->strip_width==1200 && w->strip_height==900);
    for(int i=1;i<4;i++) assert(windows[i].strip_world_x==454+(i-1)*80 && windows[i].strip_world_y==49);
    clock_now+=1; hwm_render(&view,clock_now); clock_now+=.3; hwm_render(&view,clock_now);
    assert(CGRectEqualToRect(projected[0],hwm_bounds(&view)));
    assert(moves==1 && CGPointEqualToPoint(actual[0].origin,hwm_bounds(&view).origin));
    assert(undo_captures==1 && hwm_preserve_focus_window==w->id);
}
/* At 100% a window on screen fills exactly the screen in view, so the camera
 * stays put. What its right edge meets goes right, what its bottom edge meets
 * goes down, each just a gap clear; a window out of the way never moves. */
static void test_maximize_pushes_windows_aside(void)
{
    reset(); struct window *w=&windows[0];
    view.strip_offset=0; test_camera_y=0;
    const double at[4][4]={{100,100,500,400},{612,100,400,400},{100,512,500,300},{5000,0,400,300}};
    for(int i=0;i<4;i++) {
        windows[i].strip_world_x=at[i][0]; windows[i].strip_world_y=at[i][1];
        windows[i].strip_width=at[i][2]; windows[i].strip_height=at[i][3];
    }
    hwm_plane_maximize(&view);
    assert(view.strip_offset==0 && test_camera_y==0 && hwm_plane_scale==1);
    assert(w->strip_world_x==0 && w->strip_world_y==0 && w->strip_width==1200 && w->strip_height==900);
    assert(windows[1].strip_world_x==1212 && windows[1].strip_world_y==100);
    assert(windows[2].strip_world_x==100 && windows[2].strip_world_y==912);
    assert(windows[3].strip_world_x==5000 && windows[3].strip_world_y==0);
    assert(undo_captures==1);
}
static void test_final_resize_confirmation(void)
{
    reset(); struct window *w=&windows[0];
    w->strip_size_pending=true; w->strip_size_confirmed=false;
    w->strip_size_sent_at=clock_now-1;
    actual[0].size.width=417; clock_now+=1;
    hwm_render(&view,clock_now);
    assert(w->strip_width==400 && w->strip_size_confirmed && w->strip_size_pending);
    assert(actual[0].size.width==400);
    clock_now+=.3; hwm_render(&view,clock_now);
    assert(w->strip_width==400 && !w->strip_size_pending);
}

static void test_direct_drag_submission(void)
{
    const double zooms[]={.25,.5,1,2};
    for(int z=0;z<4;z++) {
        reset(); struct window *w=&windows[0];
        windows[1].strip_world_x=500; windows[1].strip_world_y=0;
        windows[2].strip_world_x=10000; windows[3].strip_world_x=20000;
        w->strip_world_x=0; w->strip_world_y=0;
        hwm_plane_scale=zooms[z]; hwm_plane_fit_active=hwm_plane_scale!=1;
        scale_calls=0; ax_calls=0; int before=moves,freezes=disable_calls,flushes=sa_batch_flushes;
        drag_border_calls=0;
        // Cross the former magnet zone repeatedly, in both directions and with
        // reversals. Every submitted point must be exact, before any frame tick.
        for(int step=0;step<120;step++) {
            double x=step<60?60+step:180-step,y=step%15-7;
            assert(hwm_drag_submit_plane(&view,w,CGPointMake(x,y)));
            assert(w->strip_world_x==x && w->strip_world_y==y);
            assert(projected[0].origin.x==12+round(x*hwm_plane_scale));
            assert(projected[0].origin.y==51+round(y*hwm_plane_scale));
            assert(disable_calls==freezes && update_depth==0 && sa_batch_depth==0);
        }
        assert(ax_calls==0 && moves==before && scale_calls==120 && drag_border_calls==120);
        assert(sa_batch_flushes==flushes+120);
        // Dropping at a former snap target does not reposition it.
        assert(hwm_drag_submit_plane(&view,w,CGPointMake(80,0)));
        assert(w->strip_world_x==80 && w->strip_world_y==0);
        hwm_layout(&view,false); hwm_render(&view,clock_now+1);
        assert(w->strip_world_x==80 && w->strip_world_y==0);
    }
}

static void test_scaled_pan_keeps_transform(void)
{
    reset(); hwm_plane_scale=.5; hwm_plane_fit_active=true;
    clock_now+=2; hwm_render(&view,clock_now);
    int before=scale_calls; ax_calls=0;
    for(int i=1;i<=120;i++) {
        view.strip_offset=i; test_camera_y=i*.5; clock_now+=1.0/120;
        hwm_render(&view,clock_now);
        assert(scale_calls>before && ax_calls==0 && moves==0);
        // World and camera terms snap to the pixel grid separately, so the
        // gap between two windows is the same on every frame of the pan.
        assert(projected[0].origin.x==12+round(windows[0].strip_world_x*.5)-round(i*.5));
        assert(projected[0].origin.y==51+round(windows[0].strip_world_y*.5)-round(i*.5*.5));
        assert(projected[1].origin.x-projected[0].origin.x==round(windows[1].strip_world_x*.5)-round(windows[0].strip_world_x*.5));
    }
    hwm_layout(&view,true);
    assert(fabs(windows[0].strip_from_x-windows[0].strip_world_x)<=1);
    assert(fabs(windows[0].strip_from_y-windows[0].strip_world_y)<=1);
}

/* A position echo while the camera moves is ignored without waiting on the
 * helper; one at rest waits before reading where the window is. */
static void test_moved_echo_settles_only_at_rest(void)
{
    reset(); clock_now+=2; hwm_render(&view,clock_now);
    struct window *w=&windows[0];
    hwm_last_input=clock_now; event_settles=0; int reads=bounds_reads;
    assert(horizontal_window_moved(w));
    assert(event_settles==0 && bounds_reads==reads);
    hwm_last_input=clock_now-1;
    (void)horizontal_window_moved(w);
    assert(event_settles==1 && bounds_reads>reads);
}

static void test_position_echo_does_not_resize(void)
{
    reset(); clock_now+=2; hwm_render(&view,clock_now);
    struct window *w=&windows[0];
    double wx=w->strip_world_x,wy=w->strip_world_y;
    actual[0].origin.x+=45; actual[0].origin.y+=30;
    ax_calls=0;
    assert(horizontal_window_changed(w,&view,false));
    clock_now+=.02; hwm_render(&view,clock_now);
    assert(ax_calls==0 && !w->strip_size_pending);
    assert(w->strip_world_x==wx && w->strip_world_y==wy);
    assert(projected[0].origin.x==round(12+wx) && projected[0].origin.y==round(51+wy));
}

static void test_plane_transform_cleanup(void)
{
    reset();
    struct window *w=&windows[0];
    hwm_plane_fit_active=true; hwm_plane_scale=2; scale_calls=0;
    clock_now+=.02; hwm_render(&view,clock_now);
    assert(w->strip_plane_scaled && scale_calls>0);
    int before=scale_calls;
    assert(hwm_plane_reset_transform(w));
    assert(!w->strip_plane_scaled && scale_calls==before+1);

    /* The reset request must remain owned until the helper acknowledges it.
     * A failed outer batch used to clear this flag before its queued locked-
     * bounds reset had reached the helper, letting a float/unmanage path
     * orphan the presentation override. */
    w->strip_plane_scaled=true; w->strip_transform_dirty=false;
    sa_batch_fails=true;
    before=scale_calls;
    assert(!hwm_plane_reset_transform(w));
    assert(w->strip_plane_scaled && w->strip_transform_dirty && scale_calls==before+1);
    sa_batch_fails=false;

    w->strip_plane_scaled=true; windows[1].strip_plane_scaled=true;
    windows[1].strip_last_frame=CGRectMake(92,72,400,600);
    before=scale_calls;
    hwm_plane_reset_all_transforms();
    assert(!w->strip_plane_scaled && !windows[1].strip_plane_scaled && scale_calls>before);
}

static void test_zoomed_edge_hit(void)
{
    reset(); struct window *w=&windows[0];
    g_mouse_state.window=w; g_mouse_state.window_frame=actual[0];
    hwm_plane_scale=.5; hwm_plane_fit_active=true;
    hwm_render(&view,clock_now);
    CGRect f=w->strip_last_frame;
    CGPoint edge=CGPointMake(f.origin.x+f.size.width*w->strip_last_plane_scale,
                             f.origin.y+f.size.height*w->strip_last_plane_scale*.25);
    horizontal_mouse_down(w,edge);
    assert(hwm_edge_window==w->id && (hwm_edge_direction&HANDLE_RIGHT));
    hwm_edge_window=0;
}

static void test_plane_native_initial_sizes(void)
{
    reset();
    windows[0].strip_initialized=false; windows[0].strip_last_frame=CGRectZero;
    actual[0]=CGRectMake(120,150,978,1049);
    hwm_layout(&view,false);
    assert(windows[0].strip_width==978 && windows[0].strip_height==1049);
    assert(windows[0].strip_world_x==108 && windows[0].strip_world_y==99);
    windows[0].strip_initialized=false; windows[0].strip_last_frame=CGRectZero;
    windows[0].frame=CGRectMake(30,60,978,519); actual[0]=CGRectZero;
    hwm_layout(&view,false);
    assert(windows[0].strip_width==978 && windows[0].strip_height==519);
    windows[0].strip_initialized=false; windows[0].strip_placed=true;
    windows[0].strip_world_x=-700; windows[0].strip_world_y=850;
    hwm_layout(&view,false);
    assert(windows[0].strip_world_x==-700 && windows[0].strip_world_y==850);

    /* A newly admitted startup window keeps its small native dimensions;
     * joining and rendering the plane must not try to resize it. */
    reset();
    windows[0].strip_initialized=false; windows[0].strip_last_frame=CGRectZero;
    actual[0]=CGRectMake(120,150,300,200);
    hwm_layout(&view,false);
    hwm_render(&view,clock_now);
    assert(windows[0].strip_width==300 && windows[0].strip_height==200);
    assert(actual[0].size.width==300 && actual[0].size.height==200);
    assert(ax_calls==0 && hwm_resize_operations==0);
}

static void test_plane_native_resize(void)
{
    reset(); struct window *w=&windows[1];
    double x=w->strip_world_x,y=w->strip_world_y;
    double other_x=windows[2].strip_world_x,other_y=windows[2].strip_world_y;
    CGRect original=actual[1];
    g_mouse_state.window=w; g_mouse_state.window_frame=original;
    horizontal_mouse_down(w,w->strip_last_frame.origin);
    assert(hwm_edge_window==w->id);
    actual[1].origin.x-=75; actual[1].origin.y-=40;
    actual[1].size.width+=75; actual[1].size.height+=40;
    hwm_edge_update(w,&view);
    assert(w->strip_world_x==x-75 && w->strip_world_y==y-40);
    assert(w->strip_width==original.size.width+75 && w->strip_height==original.size.height+40);
    assert(windows[2].strip_world_x==other_x && windows[2].strip_world_y==other_y);
    assert(view.strip_offset==0 && undo_captures==1);
    hwm_edge_finish(w,&view);
}

static void test_native_anchor_is_independent_of_projection(void)
{
    reset(); CGRect anchors[4]; memcpy(anchors,actual,sizeof(anchors));
    hwm_plane_scale=.75; hwm_plane_fit_active=true; __pending_gesture=true;
    for(int i=0;i<80;i++) {
        view.strip_offset=sin(i*.15)*600; test_camera_y=cos(i*.1)*700;
        clock_now+=1.0/120; hwm_render(&view,clock_now);
        for(int j=0;j<4;j++) assert(CGRectEqualToRect(actual[j],anchors[j]));
    }
    assert(moves==0 && ax_calls==0);
    // Reproduce a native y=38 correction. The displayed surface stays at its
    // projected point; the renderer never moves the anchor back offscreen.
    __pending_gesture=false; clock_now+=2;
    actual[0].origin.y=38;
    horizontal_window_changed(&windows[0],&view,false);
    hwm_render(&view,clock_now);
    assert(actual[0].origin.y==38 && moves==0 && ax_calls==0);
    assert(projected[0].origin.y==round(51+(windows[0].strip_world_y-test_camera_y)*.75));
}

static void test_plane_click_to_center(void)
{
    reset(); struct window *w=&windows[0];
    hwm_plane_scale=.5; hwm_plane_fit_active=true;
    w->strip_world_x=-740; w->strip_world_y=420;
    w->strip_width=400; w->strip_height=300;
    w->strip_last_frame=CGRectMake(50,60,400,300); w->strip_last_plane_scale=.5;
    w->strip_offscreen=false; hwm_plane_selecting=true; selection_hit=NULL;
    for(int i=1;i<4;i++) windows[i].strip_offscreen=true;
    hwm_plane_choose_at(CGPointMake(800,800));
    assert(hwm_plane_selecting); // Empty canvas does not choose a window.
    hwm_nav_automatic=true; // Explicit selection replaces any old inferred focus.
    hwm_plane_choose_at(CGPointMake(100,100));
    assert(!hwm_plane_selecting && hwm_nav_pending && !hwm_nav_automatic && hwm_nav_window==w->id);
    assert(hwm_plane_scale==1 && view.strip_offset==-1140 && test_camera_y==120);
    assert(w->strip_width==400 && w->strip_height==300 && ax_calls==0 && moves==0);
    // A real WindowServer hit selects the topmost window in overlapping surfaces.
    hwm_plane_selecting=true; selection_hit=&windows[1]; windows[1].strip_offscreen=false;
    windows[1].strip_last_frame=CGRectMake(90,90,300,220);
    hwm_plane_choose_at(CGPointMake(100,100));
    assert(!hwm_plane_selecting && hwm_nav_window==windows[1].id);
    // Stale hit at the native origin must not eclipse the visible tile.
    windows[1].strip_last_frame=CGRectMake(75,60,80,80); windows[1].strip_last_plane_scale=.25;
    assert(hwm_plane_window_at(&view,CGPointMake(100,100))==w);
    assert(!hwm_plane_window_at(&view,CGPointMake(400,190)));
    windows[1].strip_close_pending=true;
    assert(hwm_plane_window_at(&view,CGPointMake(80,70))==w);
    selection_hit=NULL;
    hwm_nav_pending=false; hwm_plane_selecting=false;
    hwm_plane_scale=.5; view.strip_offset=50; test_camera_y=80;
    HWMPlaneCamera origin={100,80,.5};
    hwm_plane_magnet_at(&view,CGPointMake(100,100),origin);
    assert(view.strip_offset==50 && test_camera_y==80); // No window, no pull.
    selection_hit=w; hwm_plane_magnet_at(&view,CGPointMake(100,100),origin);
    assert(view.strip_offset==50 && test_camera_y==80); // Far from center: free pan.
    view.strip_offset=-1640; test_camera_y=-330; origin=(HWMPlaneCamera){-1600,-330,.5};
    hwm_plane_magnet_at(&view,CGPointMake(100,100),origin);
    assert(view.strip_offset==-1660 && test_camera_y==-330 && hwm_plane_scale==.5);
    assert(!hwm_nav_pending && ax_calls==0 && moves==0); // 10 display points, no focus or resize.
    view.strip_offset=-1640; origin=(HWMPlaneCamera){-1700,-330,.5};
    hwm_plane_magnet_at(&view,CGPointMake(100,100),origin);
    assert(view.strip_offset==-1640); // Moving away never pulls back.
    hwm_plane_selecting=true; view.strip_offset=50;
    hwm_plane_magnet_at(&view,CGPointMake(100,100),origin); assert(view.strip_offset==50);
    hwm_plane_selecting=false; selection_hit=NULL;
}

static void test_pan_release_auto_center(void)
{
    reset(); struct window *w=&windows[0];
    hwm_plane_scale=1; hwm_plane_fit_active=false; hwm_plane_selecting=false; selection_hit=NULL;
    w->strip_world_x=-740; w->strip_world_y=420; w->strip_width=400; w->strip_height=300; w->strip_offscreen=false;
    for(int i=1;i<4;i++) windows[i].strip_offscreen=true;
    HWMPlanePoint still={0,0};
    HWMPlaneCamera target={-900,300,1};
    selection_hit=w;
    assert(hwm_wheel_center(&view,CGPointMake(320,380),&target));
    assert(target.x==-1140 && target.y==120 && target.scale==1 && !hwm_nav_pending && !ax_calls);
    w->strip_width=1758; w->strip_height=1047;
    assert(hwm_wheel_center(&view,CGPointMake(320,380),&target));
    assert(target.x==-740 && target.y==420 && !hwm_nav_pending && !ax_calls);
    w->strip_width=400; w->strip_height=300;
    target.scale=.75;
    assert(!hwm_wheel_center(&view,CGPointMake(320,380),&target));
    target.scale=1; hwm_auto_center=false;
    assert(!hwm_wheel_center(&view,CGPointMake(320,380),&target));
    hwm_auto_center=true; selection_hit=NULL;
    assert(!hwm_wheel_center(&view,CGPointMake(-9000,-9000),&target));
    // A pan that ends near a window's centered view finishes centering it.
    view.strip_offset=-1100; test_camera_y=150;
    assert(hwm_plane_pan_release(&view,(HWMPlaneCamera){-1400,120,1},still));
    assert(view.strip_offset==-1140 && test_camera_y==120 && hwm_plane_scale==1);
    assert(!hwm_nav_pending && ax_calls==0 && moves==0); // Camera only: no focus, move or resize.
    // Panning away from a centered window is left alone.
    view.strip_offset=-1100; test_camera_y=120;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){-1140,120,1},still));
    assert(view.strip_offset==-1100);
    // Too far from center, at rest: the camera stays where the pan left it.
    view.strip_offset=-1300;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){-1600,120,1},still));
    assert(view.strip_offset==-1300);
    // The same release with velocity glides into range and centers.
    assert(hwm_plane_pan_release(&view,(HWMPlaneCamera){-1600,120,1},(HWMPlanePoint){2200,0}));
    assert(view.strip_offset==-1140 && test_camera_y==120 && hwm_scroll_current_velocity==2200);
    // Empty canvas: a moving release glides v/omega and keeps its velocity.
    view.strip_offset=5000; test_camera_y=0;
    assert(hwm_plane_pan_release(&view,(HWMPlaneCamera){4000,0,1},(HWMPlanePoint){2200,-440}));
    assert(view.strip_offset==5100 && test_camera_y==-20 && hwm_plane_y_current_velocity==-440);
    // A slow release does not glide; disabled settings do nothing.
    view.strip_offset=5000; test_camera_y=0;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){4000,0,1},(HWMPlanePoint){100,0}));
    hwm_pan_momentum=false; hwm_auto_center=false;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){4000,0,1},(HWMPlanePoint){2200,0}));
    view.strip_offset=-1100; test_camera_y=150;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){-1400,120,1},still));
    hwm_pan_momentum=true; hwm_auto_center=true;
    // Zoomed out, a pan never auto-centers.
    hwm_plane_scale=.5;
    assert(!hwm_plane_pan_release(&view,(HWMPlaneCamera){-1400,120,.5},still));
    hwm_plane_scale=1; hwm_scroll_current_velocity=hwm_plane_y_current_velocity=0;
}

static void test_overview_pointer(void)
{
    reset(); struct window *w=&windows[0];
    hwm_plane_scale=.5; hwm_plane_selecting=true; selection_hit=w;
    hwm_motion_scale=0; hwm_render(&view,clock_now);
    CGRect viewport=hwm_bounds(&view);
    double x=(projected[0].origin.x-viewport.origin.x)/hwm_plane_scale,y=(projected[0].origin.y-viewport.origin.y)/hwm_plane_scale,width=w->strip_width,height=w->strip_height;
    hwm_plane_pointer(kCGEventLeftMouseDown,CGPointMake(200,200));
    assert(hwm_plane_selecting && !hwm_drag_window);
    hwm_plane_pointer(kCGEventLeftMouseDragged,CGPointMake(202,201));
    assert(!hwm_drag_window);
    hwm_plane_pointer(kCGEventLeftMouseDragged,CGPointMake(350,290));
    assert(hwm_drag_window==w->id && !hwm_drag_move_pending && undo_captures==1);
    assert(w->strip_world_x==x+300 && w->strip_world_y==y+180);
    hwm_plane_pointer(kCGEventLeftMouseUp,CGPointMake(360,300));
    assert(hwm_plane_selecting && !hwm_drag_window && !hwm_plane_pick_window);
    assert(w->strip_world_x==x+300 && w->strip_world_y==y+180);
    assert(w->strip_width==width && w->strip_height==height && ax_calls==0 && moves==0);
    // A later click, without a drag, still centers at 100 percent.
    hwm_plane_pointer(kCGEventLeftMouseDown,CGPointMake(360,300));
    assert(hwm_plane_selecting);
    hwm_plane_pointer(kCGEventLeftMouseUp,CGPointMake(360,300));
    assert(!hwm_plane_selecting && hwm_plane_scale==1 && hwm_nav_window==w->id);
    hwm_motion_scale=1; selection_hit=NULL;
}
static bool pick_event_flags(CGEventType type,CGPoint point,CGEventFlags flags)
{
    CGEventRef event=CGEventCreateMouseEvent(NULL,type,point,kCGMouseButtonLeft);
    CGEventSetFlags(event,flags);
    hwm_pointer_sample_event(type,event);
    if(type==kCGEventLeftMouseDown) hwm_click_native_cancel(false);
    if(type==kCGEventLeftMouseUp) hwm_plane_native_click_finish();
    bool consumed=hwm_plane_pick_event(type,event); CFRelease(event);
    if(test_input) {
        assert(test_action==HWM_PLANE_PICK);
        HWMPlanePickInput *queued=test_input; test_input=NULL;
        hwm_plane_pick_dispatch(queued);
        free(queued);
    }
    return consumed;
}
static bool pick_event(CGEventType type,CGPoint point) { return pick_event_flags(type,point,0); }
/* Below the threshold a click opens the window and a body drag stays native; at or above it the
 * application receives the click. */
static void test_low_zoom_click_ownership(void)
{
    double scales[]={.25,.49999,.50,.50001,1};
    for(size_t i=0;i<5;i++) {
        reset(); hwm_plane_scale=scales[i]; selection_hit=&windows[0];
        hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
        bool low=scales[i]<hwm_zoom_click_threshold;
        assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150))==low);
        assert(hwm_plane_pick_automatic==low && !hwm_plane_selecting);
        assert(pick_event(kCGEventLeftMouseUp,CGPointMake(80,150))==low);
        assert(!hwm_plane_pick_automatic && !hwm_plane_select_click);
        if(low) assert(hwm_plane_scale==1 && hwm_nav_window==windows[0].id);
        else assert(hwm_plane_scale==scales[i]);
        assert(ax_calls==0 && moves==0);
    }
    reset(); hwm_plane_scale=.4; selection_hit=&windows[0];
    hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    test_hit_id=999; assert(!pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    test_hit_id=1; test_hit_owner=g_connection; // Native manager panels remain interactive.
    assert(!pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    test_hit_owner=1;
    // A body drag hands off the exact original native down before the first
    // application drag. It never moves or zooms the source window.
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    assert(hwm_plane_content_down && !hwm_plane_replay_down);
    double x=windows[0].strip_world_x,y=windows[0].strip_world_y;
    assert(pick_event(kCGEventLeftMouseDragged,CGPointMake(82,151)));
    assert(!hwm_drag_window && hwm_plane_content_down);
    assert(!pick_event(kCGEventLeftMouseDragged,CGPointMake(250,220)));
    assert(!hwm_drag_window && !hwm_plane_pick_automatic && !hwm_plane_select_click);
    assert(hwm_plane_replay_down && !hwm_plane_content_down);
    assert(CGEventGetType(hwm_plane_replay_down)==kCGEventLeftMouseDown);
    assert(CGPointEqualToPoint(CGEventGetLocation(hwm_plane_replay_down),CGPointMake(80,150)));
    CFRelease(hwm_plane_replay_down); hwm_plane_replay_down=NULL;
    hwm_plane_scale=.8; hwm_plane_resize_publish(&view);
    assert(!pick_event(kCGEventLeftMouseDragged,CGPointMake(300,250)));
    assert(!pick_event(kCGEventLeftMouseUp,CGPointMake(300,250)));
    assert(windows[0].strip_world_x==x && windows[0].strip_world_y==y && hwm_plane_scale==.8);
    assert(!hwm_plane_replay_down); // Replay happens exactly once.
    reset(); hwm_plane_scale=.4; selection_hit=&windows[0]; hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    // A coalesced stream with only down/up also becomes native after movement.
    assert(!pick_event(kCGEventLeftMouseUp,CGPointMake(250,220)));
    assert(hwm_plane_replay_down && !hwm_drag_window && hwm_plane_scale==.4);
    CFRelease(hwm_plane_replay_down); hwm_plane_replay_down=NULL;
    /* 0 disables click-to-open: every press reaches the application. */
    reset(); hwm_zoom_click_threshold=0; hwm_plane_scale=.25; selection_hit=&windows[0];
    hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    assert(!pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    assert(!pick_event(kCGEventLeftMouseUp,CGPointMake(80,150)));
    assert(hwm_plane_scale==.25 && !hwm_plane_pick_automatic);
    hwm_zoom_click_threshold=.5; selection_hit=NULL;
}
static void test_content_drag_cancel_and_workspace_handoff(void)
{
    reset(); hwm_plane_scale=.4; selection_hit=&windows[0];
    hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    CGEventRef escape=CGEventCreateKeyboardEvent(NULL,53,true);
    CGEventSetFlags(escape,kCGEventFlagMaskCommand|kCGEventFlagMaskAlternate);
    assert(!hwm_plane_pick_event(kCGEventKeyDown,escape) && hwm_plane_content_down);
    CGEventSetFlags(escape,0);
    assert(hwm_plane_pick_event(kCGEventKeyDown,escape)); CFRelease(escape);
    assert(hwm_key_release(53)==HWM_KEY_ONCE && hwm_key_release(53)==HWM_KEY_APP);
    assert(test_input); HWMPlanePickInput *cancel=test_input; test_input=NULL;
    assert(cancel->type==kCGEventLeftMouseUp && cancel->dragged);
    hwm_plane_pointer_release_at(cancel->point,false); free(cancel);
    assert(pick_event(kCGEventLeftMouseDragged,CGPointMake(250,220)));
    assert(pick_event(kCGEventLeftMouseUp,CGPointMake(250,220)));
    assert(!hwm_plane_replay_down && !hwm_drag_window && hwm_plane_scale==.4);
    reset(); hwm_plane_scale=.4; selection_hit=&windows[0];
    hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    atomic_store(&hwm_workspace_browsing,true);
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    assert(!pick_event(kCGEventLeftMouseDragged,CGPointMake(250,220)));
    assert(hwm_plane_replay_down && !hwm_drag_window && hwm_plane_scale==.4);
    CFRelease(hwm_plane_replay_down); hwm_plane_replay_down=NULL;
    assert(!pick_event(kCGEventLeftMouseUp,CGPointMake(250,220)));
    reset(); hwm_plane_scale=.4; selection_hit=&windows[0];
    hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(80,150)));
    hwm_pointer_sample_abort_left_press();
    assert(pick_event(kCGEventLeftMouseDragged,CGPointMake(250,220)));
    assert(pick_event(kCGEventLeftMouseUp,CGPointMake(250,220)));
    assert(!hwm_plane_replay_down && !hwm_drag_window);
}
static void test_workspace_trackpad_pointer(void)
{
    reset(); selection_hit=NULL;
    atomic_store(&hwm_workspace_browsing,true);
    CGPoint background=CGPointMake(-10000,-10000);
    assert(pick_event(kCGEventLeftMouseDown,background));
    double x=view.strip_offset,y=test_camera_y;
    assert(pick_event(kCGEventLeftMouseDragged,CGPointMake(background.x+80,background.y+40)));
    assert(view.strip_offset==x-80 && test_camera_y==y-40);
    assert(pick_event(kCGEventLeftMouseUp,CGPointMake(background.x+80,background.y+40)));
    assert(atomic_load(&hwm_workspace_browsing)); // Background never chooses a window.
    selection_hit=&windows[0];
    assert(pick_event(kCGEventLeftMouseDown,CGPointMake(200,200)));
    assert(pick_event(kCGEventLeftMouseUp,CGPointMake(200,200)));
    assert(!atomic_load(&hwm_workspace_browsing) && hwm_plane_scale==1);
    hwm_plane_resize_publish(&view);
    assert(!pick_event(kCGEventLeftMouseDown,CGPointMake(200,200))); // App gets next press.
    selection_hit=NULL;
}
static void test_background_repair_hits(void)
{
    reset();
    HWMDisplayPlanes screens={.count=1,.plane={{.display=1,.space=91,.visible=true,.frame={0,0,1224,963}}}};
    hwm_workspace_publish_desktops(&screens);
    hwm_plane_resize_publish(&view);
    uint64_t revision=hwm_resize_hit_revision;
    size_t count=hwm_resize_hit_count;
    assert(count>0);
    CGRect original=hwm_resize_hits[0].frame;
    struct view other=view; other.sid=91;
    windows[0].strip_last_frame.origin.x+=33;
    windows[0].frame.size.width*=.5; // App accepted only half the requested size.
    windows[0].strip_plane_scaled=true;
    windows[0].strip_last_plane_scale=.5;
    atomic_store(&hwm_click_published_focus,77);
    hwm_plane_scale=.5;
    hwm_plane_resize_publish(&other);
    assert(hwm_resize_hit_revision==revision && hwm_resize_hit_count==count);
    assert(CGRectEqualToRect(original,hwm_resize_hits[0].frame));
    assert(atomic_load(&hwm_click_published_focus)==77 && hwm_published_scale==1);
    assert(hwm_desktop_hits[0].count==count && !hwm_desktop_hits[0].native);
    assert(hwm_desktop_hits[0].occupied[0].origin.x==original.origin.x+33);
    assert(CGRectContainsPoint(hwm_desktop_hits[0].occupied[0],
        CGPointMake(original.origin.x+33+original.size.width*.375,original.origin.y+20)));
    screens.count=0; hwm_workspace_publish_desktops(&screens);
    reset(); hwm_plane_resize_publish(&view);
}
static void test_mouse_browse(void)
{
    reset(); selection_hit=&windows[0];
    atomic_store(&hwm_mouse_mode,true);
    hwm_plane_resize_publish(&view);
    CGPoint down=CGPointMake(200,200),to=CGPointMake(260,164);
    // The preference alone must never claim a native click, drag, or modifier.
    assert(!pick_event(kCGEventLeftMouseDown,down));
    assert(!pick_event(kCGEventLeftMouseDragged,to));
    assert(!pick_event(kCGEventLeftMouseUp,to));
    assert(!pick_event_flags(kCGEventLeftMouseDown,down,kCGEventFlagMaskAlternate));
    assert(!pick_event_flags(kCGEventLeftMouseUp,down,kCGEventFlagMaskAlternate));
    hwm_plane_scale=.5; hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    atomic_store(&hwm_workspace_browsing,true);
    double x=view.strip_offset,y=test_camera_y,wx=windows[0].strip_world_x,wy=windows[0].strip_world_y;
    assert(pick_event(kCGEventLeftMouseDown,down));
    assert(hwm_plane_pan_press && !hwm_plane_content_down);
    assert(pick_event(kCGEventLeftMouseDragged,CGPointMake(201,201)));
    assert(view.strip_offset==x && test_camera_y==y);
    assert(pick_event(kCGEventLeftMouseDragged,to));
    assert(hwm_mouse_pan_active(clock_now));
    assert(pick_event(kCGEventLeftMouseUp,to));
    assert(!hwm_mouse_pan_active(clock_now));
    assert(view.strip_offset==x-120 && test_camera_y==y+72);
    assert(windows[0].strip_world_x==wx && windows[0].strip_world_y==wy && !hwm_drag_window);
    assert(!hwm_plane_replay_down && !hwm_plane_pan_press && !undo_captures && hwm_mouse_browsing());
    // A stationary press chooses the window, and the next press is native.
    assert(pick_event(kCGEventLeftMouseDown,down));
    assert(pick_event(kCGEventLeftMouseUp,down));
    assert(!hwm_mouse_browsing() && hwm_plane_scale==1 && hwm_nav_window==windows[0].id);
    hwm_plane_resize_publish(&view);
    assert(!pick_event(kCGEventLeftMouseDown,down));
    assert(!pick_event(kCGEventLeftMouseUp,down));

    // Option is a generous grab handle while browsing. Releasing it
    // mid-drag cannot switch a window move into a camera pan.
    reset(); selection_hit=&windows[0]; hwm_plane_resize_publish(&view);
    atomic_store(&hwm_mouse_mode,true); atomic_store(&hwm_workspace_browsing,true);
    assert(pick_event_flags(kCGEventLeftMouseDown,down,kCGEventFlagMaskAlternate));
    assert(pick_event(kCGEventLeftMouseDragged,to));
    assert(hwm_drag_window==windows[0].id && !hwm_plane_pan_press);
    assert(pick_event(kCGEventLeftMouseUp,to) && !hwm_drag_window && hwm_mouse_browsing());
    selection_hit=NULL;
}

static void drain_middle_pan(void)
{
    assert(test_action==HWM_MIDDLE_PAN && test_input);
    HWMMiddlePan *pending=test_input; test_input=NULL;
    hwm_middle_apply(pending);
}

static void test_retina_middle_release(void)
{
    reset(); view.sid=27;
    hwm_surface_scale=2; atomic_store(&hwm_mouse_mode,true);
    CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventOtherMouseDown,CGPointMake(500,500),kCGMouseButtonCenter);
    CGEventSetFlags(down,0);
    struct window *w=&windows[0];
    w->strip_world_x=w->strip_from_x=498; w->strip_world_y=w->strip_from_y=-989;
    view.strip_offset=534; test_camera_y=-989;
    assert(hwm_middle_begin(down));
    CGPoint p=CGPointMake(399.5,378.5);
    assert(hwm_middle_update(p,false)); drain_middle_pan(); hwm_render(&view,clock_now);
    // Keep the exact press delta in the model, but draw the same grid as
    // the native handoff, including a camera with a negative half point.
    assert(view.strip_offset==634.5 && test_camera_y==-867.5);
    CGRect held=w->strip_last_frame;
    assert(held.origin.x==12+498-round(634.5) && held.origin.y==51-989-round(-867.5));
    assert(hwm_middle_update(p,true)); drain_middle_pan(); hwm_render(&view,clock_now+.01);
    assert(CGRectEqualToRect(held,w->strip_last_frame));
    // A zoomed-out pan retains half-point motion on a Retina screen.
    hwm_plane_scale=.5; view.strip_offset=498; test_camera_y=-989;
    assert(hwm_middle_begin(down) && hwm_middle_update(CGPointMake(515.5,512.5),false));
    drain_middle_pan(); hwm_render(&view,clock_now+.02);
    assert(w->strip_last_frame.origin.x==27.5 && w->strip_last_frame.origin.y==63.5);
    assert(hwm_middle_release()); hwm_surface_scale=1;
    atomic_store(&hwm_middle_released_until,0); CFRelease(down);
}

static void test_middle_queue(void)
{
    reset();
    atomic_store(&hwm_mouse_mode,true);
    atomic_store(&hwm_workspace_browsing,false);
    CGPoint start=CGPointMake(500,500),delta;
    CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventOtherMouseDown,start,kCGMouseButtonCenter);
    CGEventSetFlags(down,0);
    assert(hwm_mouse_direct_allowed(down));
    // Isolate app exception routing from LaunchServices.
    pid_t pid=application.pid; application.pid=123;
    hwm_published_scale=1; hwm_click_published_animating=false;
    hwm_gesture_apps_set(&hwm_mouse_apps,@[@"com.example.Editor"]);
    hwm_mouse_apps.pids[0].pid=123; hwm_mouse_apps.pids[0].takes=true;
    assert(!hwm_mouse_direct_allowed(down));
    atomic_store(&hwm_workspace_browsing,true);
    assert(hwm_mouse_direct_allowed(down));
    atomic_store(&hwm_workspace_browsing,false);
    hwm_published_scale=.75; assert(hwm_mouse_direct_allowed(down));
    HWMDisplayPlanes screens={.count=1,.plane={{.display=1,.space=91,.visible=true,.frame={-1200,0,1200,900}}}};
    CGRect usable=CGRectMake(-1200,30,1200,870);
    hwm_workspace_publish_desktops(&screens);
    hwm_desktop_publish_hits(91,usable,NULL,0,true);
    CGEventSetLocation(down,CGPointMake(-300,300));
    assert(!hwm_mouse_direct_allowed(down)); // The previous display was zoomed out.
    hwm_desktop_publish_hits(91,usable,NULL,0,false);
    assert(hwm_mouse_direct_allowed(down));
    screens.plane[0].visible=false; hwm_workspace_publish_desktops(&screens);
    CGEventSetLocation(down,start);
    hwm_published_scale=1;
    hwm_pinch_apps.pids[2].pid=123;
    hwm_mouse_apps.pids[1].pid=124;
    horizontal_gesture_app_exited(123);
    assert(!hwm_mouse_apps.pids[0].pid && !hwm_pinch_apps.pids[2].pid && hwm_mouse_apps.pids[1].pid==124);
    assert(!hwm_gesture_pid_takes(&hwm_mouse_apps,INT_MAX));
    for(int i=0;i<16;i++) assert(hwm_mouse_apps.pids[i].pid!=INT_MAX);
    hwm_gesture_apps_set(&hwm_mouse_apps,@[]);
    assert(!hwm_mouse_apps.pids[0].pid && hwm_mouse_direct_allowed(down));
    application.pid=pid;
    // Fast reports, delayed delivery, a foreign rounded camera and a release
    // arriving before the model processes the last batch.
    for(int scale=1;scale<=4;scale++) {
        hwm_plane_scale=1./scale;
        view.strip_offset=18; test_camera_y=-30;
        assert(hwm_middle_begin(down));
        assert(hwm_middle_protects_camera(clock_now) && !hwm_middle_panning());
        for(int i=1;i<=240;i++) {
            CGPoint p=CGPointMake(start.x+8+i*.5,start.y-i);
            assert(hwm_middle_motion(p,&delta)); hwm_middle_enqueue(delta);
            assert(atomic_load(&hwm_middle_batches)==1);
            if(i%3) continue;
            drain_middle_pan();
            assert(view.strip_offset==18-(8+i*.5)*scale && test_camera_y==-30+i*scale);
            view.strip_offset+=7; test_camera_y-=15;
        }
        assert(hwm_middle_motion(start,&delta)); hwm_middle_enqueue(delta);
        assert(hwm_middle_release() && hwm_middle_panning());
        drain_middle_pan();
        assert(!hwm_middle_panning() && view.strip_offset==18 && test_camera_y==-30);
    }
    // No dragged report between down and up must still pan, never click.
    hwm_plane_scale=1; view.sid=27;
    assert(hwm_middle_begin(down));
    assert(hwm_middle_update(CGPointMake(520,510),true) && !hwm_middle_replay);
    clock_now+=.6; // Even a late drain needs protection from queued activations.
    drain_middle_pan();
    assert(view.strip_offset==-2 && test_camera_y==-40);
    assert(hwm_middle_draw_space==27);
    hwm_render(&view,clock_now);
    assert(!hwm_middle_draw_space);
    hwm_last_input=0; // Delayed application activation.
    assert(hwm_middle_protects_camera(clock_now+.32));
    assert(!hwm_middle_protects_camera(clock_now+.41));
    // The up position supersedes the queued intermediate drag.
    assert(hwm_middle_begin(down));
    assert(hwm_middle_update(CGPointMake(491,497),false));
    assert(hwm_middle_update(CGPointMake(480,490),true) && !hwm_middle_replay);
    atomic_store(&hwm_middle_released_until,0); // User pressed a key before draining.
    drain_middle_pan();
    assert(!hwm_middle_protects_camera(clock_now));
    assert(view.strip_offset==18 && test_camera_y==-30);
    assert(hwm_middle_begin(down));
    assert(hwm_middle_motion(CGPointMake(600,580),&delta)); hwm_middle_enqueue(delta);
    hwm_middle_cancel(); assert(hwm_middle_release()); drain_middle_pan();
    assert(view.strip_offset==18 && test_camera_y==-30 && !hwm_middle_panning());
    // A terminal has temporarily made another desktop live. A new drag
    // belongs to the display under the press, even after crossing the seam.
    CGEventSetLocation(down,CGPointMake(-30,500));
    assert(!hwm_mouse_direct_allowed(down));
    test_other_display=true;
    screens.plane[0].visible=true; hwm_workspace_publish_desktops(&screens);
    hwm_desktop_publish_hits(91,usable,NULL,0,true);
    CGEventSetLocation(down,CGPointMake(-30,10));
    assert(!hwm_mouse_direct_allowed(down));
    CGEventSetLocation(down,CGPointMake(-30,500));
    assert(hwm_mouse_direct_allowed(down) && hwm_middle_begin(down));
    assert(hwm_middle_update(CGPointMake(-10,485),false));
    drain_middle_pan();
    assert(view.sid==91 && view.strip_offset==40 && test_camera_y==60);
    assert(hwm_middle_update(CGPointMake(6,524),true));
    drain_middle_pan();
    assert(view.sid==91 && view.strip_offset==24 && test_camera_y==21 && !hwm_middle_panning());
    screens.count=0; hwm_workspace_publish_desktops(&screens);
    CFRelease(down);
}

static void test_middle_pan(void)
{
    reset();
    CGPoint start=CGPointMake(100,100),delta;
    CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventOtherMouseDown,start,kCGMouseButtonCenter);
    CGEventSetFlags(down,0);
    assert(!hwm_middle_begin(down));
    atomic_store(&hwm_mouse_mode,true);
    CGEventSetFlags(down,kCGEventFlagMaskShift);
    assert(!hwm_middle_begin(down));
    CGEventSetFlags(down,0);
    assert(hwm_native_placement_ready(&view,clock_now));
    assert(hwm_middle_begin(down) && atomic_load(&hwm_middle_state));
    assert(!hwm_middle_motion(CGPointMake(103,102),&delta));
    assert(!hwm_middle_release() && !atomic_load(&hwm_middle_state));
    assert(hwm_middle_replay && CGPointEqualToPoint(CGEventGetLocation(hwm_middle_replay),start));
    assert(CGEventGetIntegerValueField(hwm_middle_replay,kCGMouseEventButtonNumber)==kCGMouseButtonCenter);
    CFRelease(hwm_middle_replay); hwm_middle_replay=NULL;

    assert(hwm_middle_begin(down));
    assert(!hwm_middle_motion(CGPointMake(100,103),&delta));
    assert(hwm_middle_motion(CGPointMake(103,104),&delta) && delta.x==3 && delta.y==4);
    assert(!__pending_gesture && !view.strip_scrolling && !hwm_plane_y_scrolling);
    assert(!hwm_native_placement_ready(&view,clock_now+.5) && hwm_view_in_motion(&view,clock_now+.5));
    assert(hwm_middle_motion(CGPointMake(103,105),&delta) && delta.x==3 && delta.y==5);
    assert(hwm_middle_motion(start,&delta) && delta.x==0 && delta.y==0);
    native_ride_supported=true;
    int rides=native_ride_calls[0],transforms=plane_transform_calls[0];
    for(int i=0;i<20;i++) {
        test_camera_y=windows[0].strip_world_y+(i%2?100:-100);
        clock_now+=1./120;
        hwm_render(&view,clock_now);
        assert(!windows[0].strip_native_riding && windows[0].strip_plane_scaled);
    }
    assert(native_ride_calls[0]==rides && plane_transform_calls[0]==transforms+20);
    native_ride_supported=false; test_camera_y=0;
    assert(hwm_middle_release() && !hwm_middle_replay && !hwm_middle.down);
    assert(!hwm_middle_panning());
    assert(hwm_native_placement_ready(&view,clock_now));
    hwm_scroll_pan_until=clock_now+.09;
    assert(!hwm_native_placement_ready(&view,clock_now+.05));
    assert(hwm_native_placement_ready(&view,clock_now+.10));
    hwm_wheel_project_until=clock_now+.18;
    assert(!hwm_native_placement_ready(&view,clock_now+.15));
    assert(hwm_native_placement_ready(&view,clock_now+.20));
    native_ride_supported=true;
    hwm_render(&view,clock_now+.13);
    assert(!windows[0].strip_native_riding && windows[0].strip_plane_scaled);
    hwm_wheel_project_until=0;
    native_ride_supported=false;
    hwm_scroll_pan_held=true;
    assert(hwm_scroll_pan_active(clock_now+1) && !hwm_native_placement_ready(&view,clock_now+1));
    hwm_scroll_pan_held=false;
    assert(!hwm_scroll_pan_active(clock_now+1) && hwm_native_placement_ready(&view,clock_now+1));
    hwm_scroll_pan_until=0;

    assert(hwm_middle_begin(down));
    hwm_middle_cancel();
    assert(!hwm_middle_motion(CGPointMake(115,100),&delta));
    assert(hwm_middle_release() && !hwm_middle_replay && !atomic_load(&hwm_middle_state));
    CFRelease(down);
}

static void test_mouse_wheel(void)
{
    reset();
    CGEventRef wheel=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitLine,1,1);
    CGEventSetFlags(wheel,0);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CGEventSetFlags(wheel,kCGEventFlagMaskCommand);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    atomic_store(&hwm_mouse_mode,true);
    assert(hwm_mouse_wheel_steps(wheel)==1 && !hwm_mouse_browsing());
    for(int sign=-1;sign<=1;sign+=2) {
        assert(hwm_wheel_directed(sign,HWM_WHEEL_DEVICE,false)==sign);
        assert(hwm_wheel_directed(-sign,HWM_WHEEL_DEVICE,true)==sign);
        assert(hwm_wheel_directed(sign,HWM_WHEEL_REVERSE,true)==-sign);
        assert(hwm_wheel_directed(sign,HWM_WHEEL_FOLLOW,true)==sign);
    }
    hwm_wheel_direction=HWM_WHEEL_REVERSE;
    assert(hwm_mouse_zoom_steps(wheel)==-1);
    hwm_invert_command_wheel=true;
    assert(hwm_mouse_zoom_steps(wheel)==1);
    CGEventSetFlags(wheel,0);
    assert(hwm_mouse_zoom_steps(wheel)==0);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    atomic_store(&hwm_workspace_browsing,true);
    assert(hwm_mouse_history_direction(3,wheel)==-1 && hwm_mouse_history_direction(4,wheel)==1);
    assert(hwm_mouse_history_direction(2,wheel)==0);
    CGEventFlags modified[]={kCGEventFlagMaskCommand,kCGEventFlagMaskAlternate,kCGEventFlagMaskControl,
                             kCGEventFlagMaskShift,kCGEventFlagMaskSecondaryFn};
    for(int i=0;i<5;i++) {
        CGEventSetFlags(wheel,modified[i]);
        assert(!hwm_mouse_history_direction(3,wheel) && !hwm_mouse_history_direction(4,wheel));
    }
    CGEventSetFlags(wheel,0);
    atomic_store(&hwm_spring_active,true);
    assert(!hwm_mouse_history_direction(3,wheel));
    atomic_store(&hwm_mouse_mode,false);
    assert(hwm_mouse_browsing());
    atomic_store(&hwm_spring_active,false);
    assert(!hwm_mouse_browsing() && !hwm_mouse_history_direction(4,wheel));
    atomic_store(&hwm_mouse_mode,true);
    assert(hwm_mouse_zoom_steps(wheel)==-1);
    hwm_wheel_direction=HWM_WHEEL_FOLLOW;
    assert(hwm_mouse_zoom_steps(wheel)==1);
    CGEventSetFlags(wheel,kCGEventFlagMaskCommand);
    assert(hwm_mouse_zoom_steps(wheel)==-1);
    hwm_invert_command_wheel=false;
    hwm_wheel_direction=HWM_WHEEL_REVERSE;
    CGEventFlags flags[]={kCGEventFlagMaskShift,kCGEventFlagMaskCommand|kCGEventFlagMaskShift,kCGEventFlagMaskControl,
                          kCGEventFlagMaskAlternate,kCGEventFlagMaskSecondaryFn};
    for(int i=0;i<5;i++) {
        CGEventSetFlags(wheel,flags[i]); assert(hwm_mouse_wheel_steps(wheel)==0);
    }
    CGEventSetFlags(wheel,kCGEventFlagMaskCommand);
    assert(hwm_mouse_wheel_steps(wheel)==1);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,1);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventMomentumPhase,2);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CFRelease(wheel);
    wheel=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,2,-6,0);
    CGEventSetFlags(wheel,0);
    assert(hwm_mouse_wheel_steps(wheel)==-.5 && hwm_mouse_zoom_steps(wheel)==.5);
    atomic_store(&hwm_workspace_browsing,false);
    CGEventSetFlags(wheel,kCGEventFlagMaskCommand);
    assert(hwm_mouse_wheel_steps(wheel)==-.5 && hwm_mouse_zoom_steps(wheel)==.5);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis2,12);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis2,0);
    // Some high-resolution mouse drivers mark a wheel as continuous but
    // provide line deltas alone. Do not lose them or take sideways rolls.
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1,2);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis1,0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2,0);
    assert(hwm_mouse_wheel_steps(wheel)==2);
    assert(CGPointEqualToPoint(hwm_mouse_pan_points(wheel),CGPointMake(0,24)));
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2,-67);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis2,0);
    assert(CGPointEqualToPoint(hwm_mouse_pan_points(wheel),CGPointMake(-144,24)));
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,4);
    assert(CGPointEqualToPoint(hwm_mouse_pan_points(wheel),CGPointZero));
    atomic_store(&hwm_middle_released_until,clock_now+.4);
    hwm_middle_scroll_intent(wheel);
    assert(hwm_middle_protects_camera(clock_now));
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventMomentumPhase,2);
    hwm_middle_scroll_intent(wheel);
    assert(hwm_middle_protects_camera(clock_now));
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventMomentumPhase,0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,1);
    hwm_middle_scroll_intent(wheel);
    assert(!hwm_middle_protects_camera(clock_now));
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventScrollPhase,0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2,3);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2,0);
    atomic_store(&hwm_mouse_mode,false);
    assert(hwm_mouse_wheel_steps(wheel)==0);
    CFRelease(wheel);
    hwm_wheel_direction=HWM_WHEEL_DEVICE;
    HWMWheelLanding landing={1,{300,90},1};
    for(int i=1;i<=15;i++) assert(hwm_wheel_same_landing(&landing,1,CGPointMake(303,91),1+i*.17));
    assert(!hwm_wheel_same_landing(&landing,2,CGPointMake(300,90),3.6));
    assert(!hwm_wheel_same_landing(&landing,1,CGPointMake(305,90),3.6));
    assert(!hwm_wheel_same_landing(&landing,1,CGPointMake(300,90),4));
    assert(hwm_mouse_wheel_scale(.5,5,.2)==1);
    for(int n=1;n<=10;n++) {
        double scale=1;
        for(int i=0;i<n;i++) scale=hwm_mouse_wheel_scale(scale,-1,.2);
        for(int i=0;i<n;i++) scale=hwm_mouse_wheel_scale(scale,1,.2);
        assert(scale==1);
    }
    assert(hwm_mouse_wheel_scale(1,1,.2)==1);
    assert(hwm_mouse_wheel_scale(.25,-5,.2)==.2);
    assert(hwm_mouse_wheel_scale(.1,-1,.2)==.1);
}
static void test_modified_low_zoom_clicks(void)
{
    reset(); hwm_plane_scale=.25; hwm_plane_resize_publish(&view);
    CGEventFlags flags[]={kCGEventFlagMaskControl,kCGEventFlagMaskCommand,kCGEventFlagMaskAlternate,kCGEventFlagMaskShift};
    for(size_t i=0;i<sizeof flags/sizeof *flags;i++) {
        CGEventRef event=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,CGPointMake(200,200),kCGMouseButtonLeft);
        CGEventSetFlags(event,flags[i]);
        assert(!hwm_plane_center_click(event)); CFRelease(event);
    }
}
static bool center_click_at(CGPoint point,CGEventFlags flags,int clicks)
{
    CGEventRef event=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,point,kCGMouseButtonLeft);
    CGEventSetFlags(event,flags); CGEventSetIntegerValueField(event,kCGMouseEventClickState,clicks);
    bool captured=hwm_plane_center_click(event); CFRelease(event); return captured;
}
static void test_click_intent_history_integration(void)
{
    reset(); hwm_plane_scale=.7; hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    CGPoint body=CGPointMake(200,200);
    assert(!center_click_at(body,0,1)); // Unknown intent does not steal content clicks.
    hwm_click_navigation(clock_now);
    assert(center_click_at(body,0,1)); // Recent workspace browsing selects even above 50%.
    hwm_click_interaction(windows[0].id,clock_now);
    assert(!center_click_at(body,0,1)); // Continued work in the same window stays native.
    hwm_click_interaction(windows[1].id,clock_now);
    assert(center_click_at(body,0,1)); // Deliberate window switching selects.
    assert(!center_click_at(body,kCGEventFlagMaskCommand,1));
    assert(!center_click_at(body,kCGEventFlagMaskControl,1));
    assert(!center_click_at(body,0,2)); // Native repeated interaction.
    hwm_click_navigation(clock_now);
    CGRect frame=hwm_resize_hits[0].frame;
    assert(!center_click_at(CGPointMake(CGRectGetMidX(frame),frame.origin.y+2),0,1));
    assert(!center_click_at(CGPointMake(CGRectGetMaxX(frame),CGRectGetMidY(frame)),0,1));
    clock_now+=31;
    assert(!center_click_at(body,0,1)); // Stale browsing does not steal a later click.
    hwm_click_navigation(clock_now);
    hwm_click_selection(windows[0].id,clock_now);
    hwm_click_published_animating=true;
    assert(center_click_at(body,0,2)); // Consume the tail of a focus double-click during landing.
    hwm_click_published_animating=false;
    assert(!center_click_at(body,0,2));
    reset(); hwm_plane_scale=.7; hwm_render(&view,clock_now); hwm_plane_resize_publish(&view);
    hwm_click_navigation(clock_now); selection_hit=&windows[0];
    assert(pick_event(kCGEventLeftMouseDown,body));
    selection_hit=&windows[1];
    assert(pick_event(kCGEventLeftMouseUp,body));
    assert(hwm_plane_scale==.7 && !hwm_plane_pick_window); // Release changed target: cancel.
    selection_hit=NULL;
}
static void test_release_never_repositions(void)
{
    double scales[]={.25,.5947448417940966,.7,1,2};
    for(size_t i=0;i<5;i++) for(int overview=0;overview<2;overview++) {
        reset(); struct window *w=&windows[0]; hwm_plane_scale=scales[i];
        view.strip_offset=1170.211; test_camera_y=-482.125;
        hwm_drag_started(w); hwm_drag_pointer_origin=CGPointMake(727.4453125,146.12109375);
        hwm_drag_point=CGPointMake(746.18359375,147.4375);
        assert(hwm_drag_submit_plane(&view,w,CGPointMake(1776.75,-343.72)));
        CGRect before=projected[0]; double x=w->strip_world_x,y=w->strip_world_y;
        // Captured failure: mouse-up implied +379 screen px and +121 px y.
        CGPoint remapped=CGPointMake(hwm_drag_point.x+379,hwm_drag_point.y+121);
        if(overview) {
            hwm_plane_selecting=true; hwm_plane_pick_window=w->id;
            hwm_plane_pointer(kCGEventLeftMouseUp,remapped);
        } else assert(horizontal_drop(w,remapped));
        assert(w->strip_world_x==x && w->strip_world_y==y && !hwm_drag_window);
        assert(CGRectEqualToRect(projected[0],before));
        for(int frame=0;frame<120;frame++) { clock_now+=1./120; hwm_render(&view,clock_now); }
        assert(CGRectEqualToRect(projected[0],before));
        assert(w->strip_world_x==x && w->strip_world_y==y && ax_calls==0 && moves==0);
    }
}
static void test_recorded_cursor_stall(void)
{
    NSData *data=[NSData dataWithContentsOfFile:@"tests/fixtures/drag_cursor_stall.json"];
    NSArray *trace=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]; assert(trace.count>20);
    double scales[]={.25,.5947448417940966,.7,1,2};
    for(size_t z=0;z<5;z++) for(int mode=0;mode<3;mode++) {
        reset(); struct window *w=&windows[0]; hwm_plane_scale=scales[z];
        /* This replay tests cursor sampling, independently of nearby magnets. */
        for(int i=1;i<4;i++) windows[i].strip_world_y=10000;
        hwm_render(&view,clock_now); hwm_plane_resize_publish(&view); selection_hit=w;
        CGPoint recorded=CGPointMake([trace[0][@"event"][0] doubleValue],[trace[0][@"event"][1] doubleValue]);
        CGPoint down=mode==2?CGPointMake(CGRectGetMaxX(projected[0]),CGRectGetMaxY(projected[0])):CGPointMake(CGRectGetMidX(projected[0]),CGRectGetMidY(projected[0]));
        CGRect viewport=hwm_bounds(&view);
    double x=(projected[0].origin.x-viewport.origin.x)/hwm_plane_scale,y=(projected[0].origin.y-viewport.origin.y)/hwm_plane_scale,width=w->strip_width,height=w->strip_height;
        g_mouse_state.window=w; g_mouse_state.down_location=down; g_mouse_state.current_action=MOUSE_MODE_MOVE;
        hwm_plane_selecting=mode==1;
        CGRect last=projected[0]; double max_stall=0;
        for(NSDictionary *row in trace) {
            CGEventType type=[row[@"type"] unsignedIntValue];
            CGPoint point=CGPointMake(down.x+[row[@"event"][0] doubleValue]-recorded.x,down.y+[row[@"event"][1] doubleValue]-recorded.y);
            test_cursor=CGPointMake(down.x+[row[@"cursor"][0] doubleValue]-recorded.x,down.y+[row[@"cursor"][1] doubleValue]-recorded.y);
            max_stall=fmax(max_stall,hypot(point.x-test_cursor.x,point.y-test_cursor.y));
            CGEventRef event=CGEventCreateMouseEvent(NULL,type,point,kCGMouseButtonLeft);
            hwm_pointer_sample_event(type,event);
            if(mode==2) {
                assert(resize_event(type,point,0)); hwm_plane_resize_tick(&view,clock_now);
                if(type==kCGEventLeftMouseDragged) {
                    assert(fabs(w->strip_width-round(width+(point.x-down.x)/scales[z]))<.01);
                    assert(fabs(w->strip_height-round(height+(point.y-down.y)/scales[z]))<.01);
                }
            } else {
                if(type==kCGEventLeftMouseDown && mode==1) hwm_plane_pointer(type,point);
                if(type==kCGEventLeftMouseDragged) {
                    if(mode==0) assert(horizontal_drag(event)); else hwm_plane_pointer(type,point);
                    if(hwm_drag_window) {
                        assert(fabs(w->strip_world_x-(x+(point.x-down.x)/scales[z]))<.01);
                        assert(fabs(w->strip_world_y-(y+(point.y-down.y)/scales[z]))<.01);
                        last=projected[0];
                        // A render tick with a frozen system cursor must not undo the event.
                        hwm_drag_autoscroll(&view,clock_now); assert(CGRectEqualToRect(projected[0],last));
                    }
                }
                if(type==kCGEventLeftMouseUp) {
                    // Queue contains old drag events after release; neither they nor ticks move it.
                    assert(horizontal_drag(event)); hwm_drag_autoscroll(&view,clock_now);
                    if(mode==0) assert(horizontal_drop(w,point)); else hwm_plane_pointer(type,point);
                    assert(CGRectEqualToRect(projected[0],last));
                }
            }
            CFRelease(event); clock_now+=.004;
        }
        assert(max_stall>329); assert(!hwm_drag_window);
        if(mode<2) assert(ax_calls==0 && moves==0);
    }
    selection_hit=NULL;
}
static void test_native_titlebar_keeps_surface_ownership(void)
{
    double scales[]={.5,.7,1,2};
    for(size_t z=0;z<4;z++) {
        reset(); struct window *w=&windows[0]; hwm_plane_scale=scales[z]; hwm_render(&view,clock_now);
        CGRect original=projected[0];
        g_mouse_state.window=w; g_mouse_state.window_frame=actual[0]; g_mouse_state.current_action=MOUSE_MODE_NONE;
        g_mouse_state.down_location=CGPointMake(original.origin.x+100,original.origin.y+15);
        CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,g_mouse_state.down_location,kCGMouseButtonLeft);
        hwm_pointer_sample_event(kCGEventLeftMouseDown,down); CFRelease(down);
        int calls=scale_calls;
        for(int i=2;i<=61;i++) {
            // The native tracking loop owns both actual bounds and visible pixels.
            CGPoint origin=CGPointMake(original.origin.x+i*2,original.origin.y+i);
            actual[0].origin=CGPointMake(origin.x+73,origin.y-41);
            projected[0].origin=origin;
            CGPoint point=CGPointMake(g_mouse_state.down_location.x+i*2,g_mouse_state.down_location.y+i);
            CGEventRef event=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDragged,point,kCGMouseButtonLeft);
            hwm_pointer_sample_event(kCGEventLeftMouseDragged,event); horizontal_drag(event); CFRelease(event);
            assert(hwm_drag_native && hwm_drag_window==w->id);
            assert(hypot(w->strip_last_frame.origin.x-origin.x,w->strip_last_frame.origin.y-origin.y)<1e-9);
            assert(scale_calls==calls && moves==0); // No competing surface transform or native move.
            hwm_drag_autoscroll(&view,clock_now); hwm_render(&view,clock_now);
            assert(scale_calls==calls && CGPointEqualToPoint(projected[0].origin,origin));
        }
        CGPoint held=projected[0].origin;
        horizontal_drop(w,CGPointMake(9999,9999));
        assert(hwm_drag_native && hwm_drag_window==w->id);
        clock_now+=.16; hwm_drag_autoscroll(&view,clock_now); hwm_render(&view,clock_now);
        assert(!hwm_drag_native && !hwm_drag_window);
        assert(hypot(projected[0].origin.x-held.x,projected[0].origin.y-held.y)<1);
        w->strip_transform_dirty=true; hwm_render(&view,clock_now+.2);
        assert(hypot(projected[0].origin.x-held.x,projected[0].origin.y-held.y)<1);
    }
}
static void test_drag_start_clears_pending_scroll_settle(void)
{
    reset();
    struct window *w=&windows[0];
    g_mouse_state.window=w; g_mouse_state.window_frame=actual[0];
    g_mouse_state.current_action=MOUSE_MODE_NONE;
    g_mouse_state.down_location=CGPointMake(160,120);
    hwm_settle_pending=true;
    hwm_drag_started(w);
    assert(hwm_drag_window==w->id && !hwm_settle_pending);
    hwm_drag_force_finalize(&view,false);
}
static void test_resize_notification_after_release(void)
{
    reset(); struct window *w=&windows[0];
    hwm_plane_scale=.5; hwm_render(&view,clock_now);
    double x=w->strip_world_x,y=w->strip_world_y;
    CGRect before=actual[0];
    g_mouse_state.window=w; g_mouse_state.window_frame=before; g_mouse_state.current_action=0;
    g_mouse_state.current_action=MOUSE_MODE_RESIZE;
    horizontal_mouse_down(w,w->strip_last_frame.origin);
    assert(hwm_edge_window==w->id);
    actual[0].origin.x-=80; actual[0].origin.y-=60;
    actual[0].size.width+=80; actual[0].size.height+=60;
    hwm_edge_update(w,&view);
    assert(w->strip_world_x==x-80 && w->strip_world_y==y-60); // No double zoom conversion.
    hwm_edge_finish(w,&view);
    hwm_render(&view,clock_now);
    // AppKit's final update arrives after mouse-up, during a camera animation.
    actual[0].size.width+=37; actual[0].size.height+=19;
    w->strip_last_plane_scale=.5;
    __pending_gesture=true;
    assert(horizontal_resize_event(w));
    assert(w->strip_native_resize_pending && w->strip_transform_dirty && w->strip_last_plane_scale==.5);
    int before_calls=scale_calls;
    hwm_render(&view,clock_now+.01);
    assert(w->strip_native_resize_pending && scale_calls>before_calls);
    assert(w->strip_width==actual[0].size.width && w->strip_height==actual[0].size.height);
    assert(w->strip_last_frame.size.width==actual[0].size.width);
    assert(ax_calls==0 && moves==0); // No resize echo into the app.
    assert(projected[0].size.width==actual[0].size.width*.5);
    // A notification can precede the native bounds update. The old first read
    // must not discard a second size published on the next frame.
    actual[0].size.width+=23; actual[0].size.height+=17;
    hwm_render(&view,clock_now+.04);
    assert(w->strip_width==actual[0].size.width && w->strip_native_resize_pending);
    hwm_render(&view,clock_now+.2);
    assert(!w->strip_native_resize_pending);
    __pending_gesture=false; g_mouse_state.window=NULL;
}

static void test_drag_feedback_cost_and_snap_axes(void)
{
    reset(); clock_now+=2; hwm_render(&view,clock_now);
    bounds_reads=0; int batches=disable_calls;
    for(int frame=0;frame<120;frame++) {
        clock_now+=1.0/120;
        hwm_render(&view,clock_now);
        for(int i=0;i<4;i++) hwm_feedback_plane_frame(&view,&windows[i]);
    }
    assert(bounds_reads==0 && disable_calls==batches);
    struct window *w=&windows[0];
    w->strip_size_pending=true; actual[0].size.width+=50;
    assert(hwm_feedback_plane_frame(&view,w).size.width==actual[0].size.width);
    assert(bounds_reads==1);
    w->strip_size_pending=false; w->frame=actual[0];
    assert(hwm_feedback_plane_frame(&view,w).size.width==actual[0].size.width && bounds_reads==1);

}

static void test_owned_edge_resize(void)
{
    unsigned directions[]={HANDLE_LEFT,HANDLE_RIGHT,HANDLE_TOP,HANDLE_BOTTOM,
        HANDLE_LEFT|HANDLE_TOP,HANDLE_RIGHT|HANDLE_TOP,HANDLE_LEFT|HANDLE_BOTTOM,HANDLE_RIGHT|HANDLE_BOTTOM};
    double scales[]={.25,.5,1,1.5};
    for(size_t z=0;z<4;z++) for(size_t d=0;d<8;d++) {
        reset(); hwm_plane_scale=scales[z]; hwm_render(&view,clock_now);
        struct window *w=&windows[0]; CGRect before=w->strip_last_frame;
        double width=w->frame.size.width,height=w->frame.size.height;
        double world_x=w->strip_world_x,world_y=w->strip_world_y;
        before.size=CGSizeMake(width*scales[z],height*scales[z]);
        unsigned direction=directions[d];
        CGPoint down=CGPointMake(direction&HANDLE_LEFT?CGRectGetMinX(before):direction&HANDLE_RIGHT?CGRectGetMaxX(before):CGRectGetMidX(before),
                                 direction&HANDLE_TOP?CGRectGetMinY(before):direction&HANDLE_BOTTOM?CGRectGetMaxY(before):CGRectGetMidY(before));
        hwm_plane_resize_publish(&view);
        assert(!resize_event(kCGEventLeftMouseDown,down,kCGEventFlagMaskCommand));
        assert(!resize_event(kCGEventLeftMouseDown,CGPointMake(CGRectGetMidX(before),CGRectGetMidY(before)),0));
        assert(resize_event(kCGEventLeftMouseDown,down,0));
        assert(hwm_resize_owned && hwm_edge_direction==direction && atomic_load(&hwm_resize_captured));
        CGPoint delta=CGPointMake(direction&HANDLE_LEFT?-25:25,direction&HANDLE_TOP?-18:18);
        test_cursor=CGPointMake(down.x+delta.x,down.y+delta.y);
        assert(resize_event(kCGEventLeftMouseDragged,test_cursor,0));
        hwm_plane_resize_tick(&view,clock_now);
        assert(hwm_drag_window==0 && undo_captures==1);
        double expected_width=width+((direction&(HANDLE_LEFT|HANDLE_RIGHT))?25/scales[z]:0);
        double expected_height=height+((direction&(HANDLE_TOP|HANDLE_BOTTOM))?18/scales[z]:0);
        assert(fabs(w->strip_width-expected_width)<=.5 && fabs(w->strip_height-expected_height)<=.5);
        if(direction&HANDLE_LEFT) {
            assert(fabs(w->strip_world_x+w->strip_width-world_x-width)<.01);
            assert(fabs(projected[0].origin.x-test_cursor.x)<=1+.5*scales[z]);
        } else if(direction&HANDLE_RIGHT) {
            assert(w->strip_world_x==world_x);
            assert(fabs(CGRectGetMaxX(projected[0])-test_cursor.x)<=1+.5*scales[z]);
        }
        if(direction&HANDLE_TOP) {
            assert(fabs(w->strip_world_y+w->strip_height-world_y-height)<.01);
            assert(fabs(projected[0].origin.y-test_cursor.y)<=1+.5*scales[z]);
        } else if(direction&HANDLE_BOTTOM) {
            assert(w->strip_world_y==world_y);
            assert(fabs(CGRectGetMaxY(projected[0])-test_cursor.y)<=1+.5*scales[z]);
        }
        CGPoint held_origin=projected[0].origin;
        assert(resize_event(kCGEventLeftMouseUp,test_cursor,0));
        assert(!atomic_load(&hwm_resize_captured));
        resize_busy=true; hwm_plane_resize_tick(&view,clock_now+.2); assert(hwm_resize_owned);
        resize_busy=false; hwm_plane_resize_tick(&view,clock_now+.21);
        assert(!hwm_resize_owned && hwm_edge_window==0 && w->strip_native_resize_pending);
        hwm_render(&view,clock_now+.22);
        assert(CGPointEqualToPoint(projected[0].origin,held_origin));
        assert(undo_captures==1);
    }
    reset(); hwm_plane_resize_publish(&view);
    CGPoint down=CGPointMake(CGRectGetMaxX(windows[0].strip_last_frame),CGRectGetMidY(windows[0].strip_last_frame));
    assert(resize_event(kCGEventLeftMouseDown,down,0));
    hwm_paused=true; hwm_plane_resize_tick(&view,clock_now);
    assert(!hwm_resize_owned && hwm_edge_window==0 && atomic_load(&hwm_resize_captured));
    assert(resize_event(kCGEventLeftMouseUp,down,0));
    assert(!atomic_load(&hwm_resize_captured));
    HWMPlaneRect start={0,0,400,300};
    HWMPlaneRect small=hwm_plane_resize_target(start,(HWMPlanePoint){1000,1000},.5,HANDLE_LEFT|HANDLE_TOP);
    assert(small.width==160 && small.height==100 && small.x+small.width==400 && small.y+small.height==300);
    assert(hwm_plane_resize_hit(start,(HWMPlanePoint){-10,20})==0);
    reset(); hwm_plane_resize_publish(&view); test_hit_id=99;
    assert(!resize_event(kCGEventLeftMouseDown,windows[0].strip_last_frame.origin,0));
}

static void test_resize_mismatch_only_learns_an_actual_width_minimum(void)
{
    for(int width_refused=0;width_refused<2;width_refused++) {
        reset();struct window *w=&windows[0];
        w->strip_width=w->strip_from_width=400;
        w->strip_height=w->strip_from_height=800;
        w->strip_last_frame.size=CGSizeMake(400,800);
        actual[0].size=CGSizeMake(width_refused?480:400,780);
        w->frame=actual[0];w->strip_size_pending=true;w->strip_size_confirmed=true;
        w->strip_size_sent_at=clock_now-1;w->strip_start=clock_now-1;
        hwm_render(&view,clock_now);
        assert(w->strip_min_width==(width_refused?480:0));
    }
}
static void test_zoom_defers_geometry_reads(void)
{
    reset();
    struct window *w=&windows[0];
    CGRect screen=hwm_screen(&view),shown=CGRectMake(240,220,150,100);
    assert(hwm_projection_missing(shown,shown,screen,true));
    assert(hwm_projection_missing(shown,CGRectOffset(shown,0,1112),screen,false));
    assert(!hwm_projection_missing(shown,CGRectOffset(shown,.5,0),screen,false));
    assert(hwm_projection_missing(shown,CGRectOffset(shown,-37,28),screen,false));
    assert(hwm_projection_missing(shown,CGRectMake(240,220,88,100),screen,false));
    assert(!hwm_projection_missing(CGRectOffset(shown,0,1112),shown,screen,true));
    assert(hwm_projection_missing(CGRectMake(40,40,1,1),CGRectNull,screen,true));
    plane_alpha_supported=true;
    w->strip_offscreen=true; alphas[0]=0;
    w->strip_native_resize_pending=true; w->strip_native_resize_until=clock_now;
    windows[1].strip_size_pending=true; windows[1].strip_size_sent_at=clock_now-1;
    int reads=bounds_reads; event_settles=0;
    hwm_camera_animating=true;
    for(int i=1;i<=24;i++) {
        hwm_plane_scale=1-i*.03; clock_now+=1./120;
        hwm_render(&view,clock_now);
        assert(!CGRectIsNull(hwm_feedback_plane_frame(&view,w)));
        hwm_plane_resize_publish(&view);
        assert(!w->strip_offscreen && alphas[0]==1 && test_scales[0]==hwm_plane_scale);
    }
    assert(!event_settles && bounds_reads==reads && w->strip_native_resize_pending && windows[1].strip_size_pending);
    hwm_camera_animating=false;
    atomic_store(&hwm_middle_state,HWM_MIDDLE_PANNING);
    fullscreen_queries=fullscreen_deferred=0;
    assert(horizontal_resize_event(w) && fullscreen_deferred==1 && !fullscreen_queries);
    for(int i=0;i<30;i++) hwm_render(&view,clock_now+=1./120);
    assert(!event_settles && bounds_reads==reads && w->strip_native_resize_pending && windows[1].strip_size_pending);
    atomic_store(&hwm_middle_state,HWM_MIDDLE_IDLE);
    hwm_render(&view,clock_now+.1);
    assert(!w->strip_native_resize_pending && !windows[1].strip_size_pending && bounds_reads>=reads+2);
    plane_alpha_supported=false;
}

int main(void)
{
    @autoreleasepool {
    reset();
    windows[3].strip_world_x=80000; windows[3].strip_offscreen=true;
    assert(hwm_pinch_floor_for(&view)<.1 && !hwm_plane_window_selectable(&view,&windows[3]));
    windows[3].strip_close_pending=true;
    assert(hwm_pinch_floor_for(&view)==HWM_PINCH_FLOOR);
    windows[0].strip_initialized=false; windows[0].strip_last_frame=CGRectMake(312,151,400,600);
    hwm_plane_scale=.5; view.strip_offset=2900; test_camera_y=1200;
    hwm_layout(&view,true);
    assert(windows[0].strip_from_x==3500 && windows[0].strip_from_y==1400);
    test_first_drag_preserves_restoring_size();
    test_late_size(); test_close_handoff(); test_terminal_return(); test_zoom_defers_geometry_reads();
    test_resize_mismatch_only_learns_an_actual_width_minimum();
    test_drag_feedback_cost_and_snap_axes();
    test_visibility_owns_alpha();
    test_layout_and_display_boundaries(); test_native_ride_at_full_size(); test_half_point_world_rests_where_it_rode();
    test_owned_edge_resize();
    test_overview_pointer();
    test_low_zoom_click_ownership();
    test_modified_low_zoom_clicks();
    test_click_intent_history_integration();
    test_content_drag_cancel_and_workspace_handoff();
    test_workspace_trackpad_pointer();
    test_background_repair_hits(); test_mouse_browse(); test_middle_pan(); test_retina_middle_release(); test_middle_queue(); test_mouse_wheel();
    test_release_never_repositions();
    test_recorded_cursor_stall();
    test_native_titlebar_keeps_surface_ownership();
    test_drag_start_clears_pending_scroll_settle();
    test_resize_notification_after_release();
    test_plane_click_to_center();
    test_pan_release_auto_center();
    test_native_anchor_is_independent_of_projection();
    test_plane_camera_and_fit();
    test_position_echo_does_not_resize();
    test_moved_echo_settles_only_at_rest();
    test_scaled_pan_keeps_transform();
    test_alpha_reveal_joins_frame();
    test_direct_drag_submission();
    test_maximize_at_actual_size();
    test_maximize_pushes_windows_aside();
    test_final_resize_confirmation();
    test_plane_transform_cleanup();
    test_plane_native_resize();
    test_plane_native_initial_sizes();
    test_zoomed_edge_hit();
    test_transition_walks_skip_when_idle();
    puts("plane runtime tests passed");
    }
    return 0;
}
