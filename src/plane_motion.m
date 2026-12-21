#include "plane_pinch_zone.h"
/* Zoomed out, an application that draws its own title bar may never move its
 * window from it. Firefox's toolbar does at 100%, but not while the window is
 * drawn through a scale transform: measured 2026-11-28, the press reached the
 * exact toolbar point (a gap that drags at 100%) and nothing moved. The
 * native session then waited for a move that never came, so the window
 * dragged only when the press happened to be captured (a pan or pinch in the
 * last 30 s). A press in the title-bar band that the pointer has carried
 * away, with the window still where it was, is a drag of the window: the
 * plane moves it from then on, as it does any press it captured. Below the
 * band a window that stays put is a selection in its content, left alone;
 * an application that moves its own window has done so by now. */
#define HWM_DRAG_TAKEOVER_DISTANCE 6.0
static uint64_t hwm_drag_takeovers; // Reported by `strip status`.
static bool hwm_drag_native_takeover(struct window *window,CGPoint point)
{
    if(!hwm_drag_native || hwm_drag_native_moved || hwm_drag_native_unscaled || hwm_drag_native_finishing ||
       hwm_drag_native_recovering || !(hwm_drag_scale>0) || hwm_drag_scale>=1 || !window->strip_plane_scaled) return false;
    if(hypot(point.x-hwm_drag_pointer_origin.x,point.y-hwm_drag_pointer_origin.y)<HWM_DRAG_TAKEOVER_DISTANCE) return false;
    // Where in the window the press was, in window points.
    CGPoint shown=hwm_drag_native_press_sampled ? hwm_drag_native_press_shown : window->strip_last_frame.origin;
    double x=(hwm_drag_pointer_origin.x-shown.x)/hwm_drag_scale, y=(hwm_drag_pointer_origin.y-shown.y)/hwm_drag_scale;
    if(!(x>=0 && x<window->strip_width && y>=0 && y<HWM_PINCH_TITLE_BAND)) return false;
    hwm_drag_native=false;
    hwm_drag_commit_interaction(window);
    ++hwm_drag_takeovers;
    return true;
}

#include "plane_item_drag.m"

static bool horizontal_drag(CGEventRef event)
{
    int button=hwm_pointer_sample_button(CGEventGetType(event));
    /* MOUSE_DOWN can reject a second button while the legacy state belongs to
     * the first. Its queued drags must not subsequently move that owner. */
    if(hwm_mouse_pointer_button!=-1 && button!=hwm_mouse_pointer_button) return true;
    struct window *window=g_mouse_state.window;
    struct view *view=window?window_manager_find_managed_window(&g_window_manager,window):NULL;
    if(!hwm_ready || hwm_paused || hwm_suspended || hwm_overview_active) return false;
    CGPoint point; uint64_t generation;
    if(!hwm_pointer_sample_drag_event(event,&point,&generation)) return true;
    if(hwm_drag_cancelled) return true;
    if(button==kCGMouseButtonLeft && g_mouse_state.current_action==MOUSE_MODE_NONE && !hwm_edge_window && !hwm_resize_owned &&
       (!hwm_drag_window || (hwm_drag_native && !hwm_drag_native_moved))) {
        if(hwm_item_drag.generation!=generation && hwm_pointer_sample_generation_is_active(generation)) {
            // Popovers and the desktop can start a transfer without a managed window.
            CGPoint press=g_mouse_state.down_location;
            if(!window && !hwm_pointer_sample_down_point(generation,&press)) return false;
            hwm_item_drag=(HWMItemDrag){.generation=generation,.source=window ? window->id : 0,.press={press.x,press.y}};
        }
        if(hwm_item_drag.generation==generation && hwm_item_drag.confirmed) return true;
        if(!view || view->layout!=VIEW_STRIP) hwm_wake();
    }
    if(!view || view->layout!=VIEW_STRIP) return false;
    /* The event queue deliberately retains one drag while the tap continues
     * sampling. Read the newest point for this exact press even if a later
     * left-down already cleared the legacy release fence. */
    (void)hwm_pointer_sample_drag_for_generation(generation,0,&point,NULL);
    /* Do this before starting or moving anything. A newer physical press must
     * not overwrite a held session's owner generation. If a native release is
     * still settling, finish its accepted frame before the new press opens. */
    if(hwm_drag_window && hwm_drag_pointer_generation &&
       hwm_drag_pointer_generation!=generation) {
        /* A different press interrupts a native settle before a trustworthy
         * final presentation sample exists. Preserve it, but do not snap it. */
        if(hwm_drag_native_finishing || hwm_drag_native_recovering) {
            /* This callback is already for the next physical press.  Do not
             * let recovery cleanup erase its freshly installed legacy owner. */
            if(hwm_drag_native_recovering) hwm_drag_native_recovered=false;
            hwm_drag_force_finalize(hwm_view(),false);
        }
        else return true;
    }
    hwm_drag_point=point; ++hwm_prof_drag_events;
    /* Over another display the window is being carried to that display's
     * plane: it neither docks nor tiles against this one's windows. */
    hwm_snap_free=hwm_snap_declined || (CGEventGetFlags(event)&kCGEventFlagMaskCommand)!=0 || hwm_planes_drag_elsewhere(point);
    if(hwm_edge_window==window->id) {
        if(g_mouse_state.current_action==MOUSE_MODE_RESIZE) {
            double dx=(point.x-g_mouse_state.down_location.x)/hwm_plane_scale,dy=(point.y-g_mouse_state.down_location.y)/hwm_plane_scale;
            window_manager_resize_window_relative_internal(window,hwm_edge_origin,g_mouse_state.direction,dx,dy,false);
        }
        hwm_edge_update(window,view); return true;
    }
    if(g_mouse_state.current_action==MOUSE_MODE_MOVE) {
        bool opened=!hwm_drag_window;
        hwm_drag_started(window);
        if(opened && hwm_drag_window==window->id) hwm_drag_pointer_generation=generation;
        // The input queue is coalesced; read the latest event point and present now.
        // Waiting for the next display callback would add a frame of latency.
    }
    if(!hwm_drag_window && g_mouse_state.current_action==MOUSE_MODE_NONE &&
       CGEventGetType(event)==kCGEventLeftMouseDragged) {
        /* Observe the native stream before waiting for AX/native bounds to
         * move. AppKit may publish those only after mouse-up; the public
         * displayed surface is sampled while the renderer leaves it alone.
         * Body selections also pass through, but never snap without a move. */
        if(hypot(point.x-g_mouse_state.down_location.x,point.y-g_mouse_state.down_location.y)>3) {
            bool opened=!hwm_drag_window;
            hwm_drag_started(window);
            if(opened && hwm_drag_window==window->id) hwm_drag_pointer_generation=generation;
        }
    }
    if(hwm_drag_window==window->id && hwm_drag_native) {
        // An unanswered query is not evidence of a stationary title bar.
        if(!hwm_drag_native_sync(view,window) || !hwm_drag_native_takeover(window,point)) { hwm_wake(); return true; }
    }
    if(hwm_drag_window==window->id) {
        hwm_drag_move=hwm_drag_world_at(view,point); hwm_drag_move_pending=false;
        hwm_drag_submit_plane(view,window,hwm_drag_move); hwm_wake();
        hwm_planes_drag_hop(window,point);
    }
    return true;
}
#include "plane_drop.m"

/* Both native title bars and captured drags carry the same raw rectangle.
 * A snapped seam or a visible split is deliberate placement, so only the
 * pointer itself can scroll past it. */
static bool hwm_drag_pan(struct view *view,struct window *w,CGPoint point,double now,double dt)
{
    CGRect b=hwm_bounds(view);
    double scale=hwm_drag_scale;
    HWMPlaneRect start={b.origin.x+(hwm_drag_world_origin.x-hwm_drag_camera_x)*scale,
                        b.origin.y+(hwm_drag_world_origin.y-hwm_drag_camera_y)*scale,
                        w->strip_width*scale,w->strip_height*scale};
    HWMPlanePoint velocity=hwm_plane_drag_pan(&hwm_drag_edge_pan,
        (HWMPlaneRect){b.origin.x,b.origin.y,b.size.width,b.size.height},hwm_planes_live_display(),
        (HWMPlanePoint){point.x,point.y},now,hwm_plane_scale,start,
        (HWMPlanePoint){hwm_drag_pointer_origin.x,hwm_drag_pointer_origin.y},
        !hwm_tile_holding(w->id) && !hwm_snap_window);
    if(hwm_planes_drag_elsewhere(point)) { hwm_drag_edge_pan=(HWMPlaneEdgePan){0}; return false; }
    return hwm_drag_pan_camera(view,velocity,point,w->id,now,dt);
}

static void hwm_drag_autoscroll(struct view *view,double now)
{
    if(hwm_plane_pick_window && !hwm_plane_selecting && !hwm_plane_pick_automatic) { hwm_plane_pointer_finish(false); return; }
    double dt=fmin(.04,fmax(0,now-hwm_drag_tick_time)); hwm_drag_tick_time=now;
    if(hwm_item_drag_tick(view,now,dt)) return;
    struct window *w=window_manager_find_window(&g_window_manager,hwm_drag_window);
    if(!w || hwm_drag_cancelled) return;
    /* Event-tap disable does not imply AppKit's native title-bar tracking has
     * released. Poll the physical button before any queued-input fences. */
    if(hwm_drag_native_recovering) {
        (void)hwm_drag_native_tap_disabled_recover(view);
        return;
    }
    if(hwm_drag_native_finishing) { hwm_drag_native_finish_tick(view,w,now); return; }
    /* Pressing or releasing Command without moving still updates the magnet. */
    bool free=hwm_snap_declined || (CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)&kCGEventFlagMaskCommand)!=0 ||
              hwm_planes_drag_elsewhere(hwm_drag_point);
    if(free!=hwm_snap_free) { hwm_snap_free=free; hwm_drag_move_pending=true; }
    /* A nonzero owner has a button-specific sampler record. Validate it before
     * every tick: this stops either button at its own up and lets an active
     * right drag run despite an unrelated previous left release. */
    CGPoint cursor;
    bool sampled=false;
    if(hwm_drag_pointer_generation) {
        sampled=hwm_pointer_sample_active_point_for_generation(hwm_drag_pointer_generation,&cursor);
        if(!sampled) return;
    } else {
        if(atomic_load(&hwm_drag_release_pending)) return;
        sampled=hwm_pointer_sample(&cursor);
    }
    /* AppKit owns the native surface, and keeps it under the pointer whatever
     * the camera does. A window that is really being moved (never a
     * selection in its body) pans the camera at the screen's edge like any
     * other drag: from then on it is presented from the pointer through the
     * plane (hwm_drag_native_projected), where its place in the world takes
     * the camera's travel into account, so it stays in hand while the plane
     * moves under it and is committed where it is seen. */
    /* A pointer event that sampled the surface moments ago leaves nothing for
     * the frame to learn; with the pointer still, the frame keeps sampling
     * for AppKit's own late moves. */
    if(hwm_drag_native) {
        bool panned=hwm_drag_native_moved && sampled && hwm_drag_pointer_generation && hwm_drag_pan(view,w,cursor,now,dt);
        if(panned) hwm_drag_native_projected=true;
        if((panned || hwm_now()-hwm_drag_native_sampled_at>.006) && hwm_drag_native_sync(view,w)) return;
        /* Projected, the sync already scored the raw pointer position;
         * scoring again from the magnet-shifted origin alternated the two
         * each frame, which read as a fast pointer and kept tiling off. */
        if(!hwm_group_drag_active() && hwm_drag_native_moved && !hwm_drag_native_projected) hwm_drag_preview_update(view,w);
        return;
    }
    // The tap publishes every drag before coalescing. Never poll the cursor
    // cache here: consuming drag events can leave that cache frozen.
    if(sampled && (g_mouse_state.window==w || hwm_plane_pick_window==w->id)) {
        hwm_drag_point=cursor;
        if(hwm_plane_pick_window==w->id || g_mouse_state.current_action==MOUSE_MODE_MOVE || g_mouse_state.current_action==MOUSE_MODE_NONE) {
            CGPoint to=hwm_drag_world_at(view,cursor);
            if(hwm_drag_move_pending || w->strip_transform_dirty || !CGPointEqualToPoint(to,hwm_drag_move)) { hwm_drag_move=to; hwm_drag_move_pending=true; }
        }
    }
    if(hwm_drag_pan(view,w,hwm_drag_point,now,dt)) {
        hwm_drag_move=hwm_drag_world_at(view,hwm_drag_point); hwm_drag_move_pending=true;
    }
    // Submission already scores the raw point and updates the preview.
    // Only a still frame needs a separate sample to advance the tile dwell.
    if(hwm_drag_move_pending || hwm_snap_easing) {
        hwm_drag_move_pending=false;
        hwm_drag_submit_plane(view,w,hwm_drag_move);
    } else if(!hwm_group_drag_active()) hwm_drag_preview_update_at(view,w,hwm_drag_world_at(view,hwm_drag_point));
}
