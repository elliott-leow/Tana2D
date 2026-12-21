#include "plane_presentation.h"
static void hwm_drag_snap_reset(void);
static void hwm_tile_reset(void);
static void hwm_drag_docking_begin(void);
static void hwm_snap_ease_reset(void);
/* Set only from the event that opened a normal titlebar/controller drag.
 * A queued callback is then matched to that original press, not whichever
 * button happened most recently at the event tap. */
static uint64_t hwm_drag_pointer_generation;
typedef struct {
    uint64_t generation;
    HWMPlanePoint press;
    HWMPlaneEdgePan edge;
    uint32_t source;
    CGPoint anchor;
    double stationary;
    bool confirmed,panned,waiting,inspected;
} HWMItemDrag;
static HWMItemDrag hwm_item_drag;
static _Atomic uint64_t hwm_item_cancelled;
static bool hwm_drag_native_recovered;
static bool hwm_drag_native_finishing;
static bool hwm_drag_native_projected;
static bool hwm_drag_native_unscaled;
static bool hwm_drag_committed;
static int hwm_drag_restore_layer;
static CGRect hwm_drag_native_displayed;
/* AppKit alone moves a window during a native title-bar drag; the observer
 * only follows. A body selection must therefore read as stationary however
 * the compositor's rectangle relates to the renderer's cache: device-pixel
 * rounding leaves a half-point gap, and a placement the application clamped
 * leaves a large one. The displayed origin is sampled at the press as a
 * second baseline, and both comparisons allow a small slack. A real drag
 * moves the surface well beyond it before the session opens. */
static const double hwm_drag_native_slack=1.5;
static CGPoint hwm_drag_native_press_shown;
static bool hwm_drag_native_press_sampled;
static bool hwm_drag_native_near(CGPoint a,CGPoint b)
{
    return isfinite(a.x) && isfinite(a.y) && isfinite(b.x) && isfinite(b.y) &&
           hypot(a.x-b.x,a.y-b.y)<=hwm_drag_native_slack;
}
static void hwm_drag_native_press_sample(struct window *window)
{
    CGRect displayed;
    hwm_drag_native_press_sampled=window && hwm_plane_displayed_frame(window->id,&displayed);
    hwm_drag_native_press_shown=hwm_drag_native_press_sampled ? displayed.origin : CGPointZero;
}
/* The surface is where the press found it: at the renderer's cached origin,
 * or at the origin sampled when the button went down. */
static bool hwm_drag_native_shown_still(struct window *window,CGPoint displayed)
{
    return hwm_drag_native_near(displayed,window->strip_last_frame.origin) ||
           (hwm_drag_native_press_sampled && hwm_drag_native_near(displayed,hwm_drag_native_press_shown));
}
static void hwm_drag_commit_interaction(struct window *window)
{
    if(hwm_drag_committed) return;
    hwm_drag_committed=true;
#ifdef HORIZONTAL_WM_H
    hwm_reconnect_forget(window->id);
#endif
    hwm_undo_capture();
    bool resizing=window->strip_size_pending || hwm_resize_busy(window);
    (void)hwm_ax_cancel_resize(window->id);
    if(resizing) {
        CGRect native=CGRectNull;
        if(SLSGetWindowBounds(g_connection,window->id,&native)==kCGErrorSuccess &&
           native.size.width>0 && native.size.height>0) {
            window->frame=native;
            window->strip_width=window->strip_from_width=native.size.width;
            window->strip_height=window->strip_from_height=native.size.height;
        }
        window->strip_size_pending=false;
    }
    scripting_addition_set_shadow(window->id,true);
    scripting_addition_set_layer(window->id,LAYER_NORMAL);
}
static void hwm_drag_started(struct window *window)
{
    if(hwm_drag_window) return;
    struct view *view=window_manager_find_managed_window(&g_window_manager,window);
    if(!view) return;
    // Only the live plane's camera can carry a drag (plane_displays.m).
    if(!hwm_view_live(view) && !hwm_planes_make_live(view)) return;
    // Sample and freeze all camera springs at the displayed frame before grab.
    double now=hwm_now(),cx=hwm_offset(view,now),cy=hwm_plane_camera_y(now);
    hwm_plane_set_camera(view,cx,cy,false);
    hwm_nav_pending=false; hwm_nav_window=0; hwm_settle_pending=false;
    hwm_last_input=now; hwm_hold_focus();
    hwm_drag_committed=false;
    hwm_drag_shadow=window_check_flag(window,WINDOW_SHADOW);
    hwm_drag_restore_layer=window->layer==LAYER_AUTO ? LAYER_BELOW : window->layer;
    hwm_drag_native_moved=false;
    hwm_drag_native_recovered=false;
    hwm_drag_native_projected=false;
    hwm_drag_docking_begin(); hwm_tile_reset(); hwm_drag_snap_reset(); hwm_snap_ease_reset();
    /* Assigned by the controller that owns a concrete queued drag event.
     * Other entry points leave this at zero rather than consulting the newest
     * global press, which could belong to a later physical click. */
    hwm_drag_pointer_generation=0;
    hwm_drag_native=g_mouse_state.window==window && g_mouse_state.current_action==MOUSE_MODE_NONE && !hwm_plane_pick_window;
    hwm_drag_native_unscaled=hwm_drag_native && hwm_plane_scale==1 && !window->strip_plane_scaled;
    hwm_drag_window=window->id;
    /* The caller seeded hwm_drag_point from its own queued event/generation.
     * Do not replace it with the event tap's newer global sample here. */
    hwm_drag_pointer_origin=g_mouse_state.window==window ? g_mouse_state.down_location : hwm_drag_point;
    hwm_drag_camera_x=view?hwm_offset(view,hwm_now()):0;
    hwm_drag_camera_y=hwm_plane_camera_y(hwm_now());
    hwm_drag_world_origin=hwm_drag_world_start=CGPointMake(window->strip_world_x,window->strip_world_y);
    hwm_group_drag_begin(view,window);
    /* This cache stores the last displayed origin and unscaled size. Use it
     * rather than the independent native anchor to keep the grab point stable. */
    CGRect actual=window->strip_last_frame;
    CGRect displayed;
    // A native drag immediately samples the anchor and surface together.
    // Reuse the press here instead of blocking on a second surface read.
    if(hwm_drag_native && hwm_drag_native_press_sampled) actual.origin=hwm_drag_native_press_shown;
    else if(hwm_plane_displayed_frame(window->id,&displayed)) actual=displayed;
    hwm_drag_native_displayed=actual;
    if(view && !CGRectIsNull(actual) && !hwm_drag_native_unscaled) {
        CGRect bounds=hwm_bounds(view);
        // AppKit may have already applied the first (coalesced) move.
        // Project from the press, or the first edge pan adds that move twice.
        CGPoint origin=actual.origin;
        if(hwm_drag_native && !hwm_drag_native_press_sampled && !CGRectIsNull(window->strip_last_frame))
            origin=window->strip_last_frame.origin;
        hwm_drag_world_origin=CGPointMake((origin.x-bounds.origin.x)/hwm_plane_scale+hwm_drag_camera_x,
                                          (origin.y-bounds.origin.y)/hwm_plane_scale+hwm_drag_camera_y);
    }
    hwm_drag_scale=hwm_plane_scale;
    hwm_drag_tick_time=hwm_now(); hwm_drag_edge_panned_at=-10; hwm_drag_edge_pan=(HWMPlaneEdgePan){0};
    if(!hwm_drag_native) hwm_drag_commit_interaction(window);
}
