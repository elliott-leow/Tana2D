/* Serialized rendering and delayed-notification handling. */
#include "plane_geometry.h"
static bool hwm_view_in_motion(struct view *view,double now);
static void horizontal_event_settle(void);
static void hwm_drag_native_pending_pan(struct view *view,struct window *window,double now);
static bool hwm_tile_split_begin_renderer_adoption(struct view *view,struct window *window);
static void hwm_tile_split_end_renderer_adoption(struct view *view);
static uint64_t hwm_middle_draw_space;
static double hwm_rendered_offset, hwm_rendered_camera_y, hwm_rendered_plane_scale; // The camera of the frame last drawn.
/* Only correct a lost presentation, never an ordinary difference in
 * rounding. Tiny windows at deep zoom still have a visible centre. */
static bool hwm_projection_missing(CGRect desired,CGRect shown,CGRect screen,bool hidden)
{
    if(CGRectIsEmpty(desired) || !CGRectIntersectsRect(CGRectInset(desired,fmin(2,desired.size.width*.25),
                                                                fmin(2,desired.size.height*.25)),screen)) return false;
    // A lost transform can move a large window hundreds of points while
    // both rectangles still overlap. Require a meaningful discrepancy
    // beyond native pixel rounding, confirmed on two separate sweeps.
    return hidden || CGRectIsEmpty(shown) || !CGRectIntersectsRect(shown,desired) ||
        fabs(shown.origin.x-desired.origin.x)>4 || fabs(shown.origin.y-desired.origin.y)>4 ||
        fabs(shown.size.width-desired.size.width)>4 || fabs(shown.size.height-desired.size.height)>4;
}
// A layout animation already drawn in motion must finish before native
// landing, which uses the final world coordinates without interpolation.
static bool hwm_native_placement_ready(struct view *view,double now)
{
    bool carrying=(hwm_drag_window || hwm_item_drag.confirmed) && now-hwm_drag_edge_panned_at<.05;
    return hwm_plane_scale==1 && !carrying && !hwm_wheel_projecting(now) && !hwm_camera_animating && !view->strip_scrolling &&
           now>=view->strip_projected_until &&
           !hwm_plane_y_scrolling && !__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) && !hwm_mouse_pan_active(now);
}
static bool hwm_render(struct view *view, double now)
{
    // Display changes and drawing share the model loop. Keep ownership
    // through the tick that presents the final direct-pan sample.
    if(view->sid==hwm_middle_draw_space) hwm_middle_draw_space=0;
#ifdef HWM_NATIVE_ZOOM
    if(hwm_native_placement_ready(view,now)) {
        hwm_zoom_workspace=false;
        hwm_zoom_rest_focus(view);
        bool pending=hwm_zoom_render_native(view,now);
        hwm_zoom_landing=pending;
        return pending && !hwm_zoom_waiting_only;
    }
    // Zoomed-out windows stay interactive: no input cover, no card chooser.
    // Any motion re-arms focus of the window left under the pointer.
    if(hwm_plane_scale==1 || hwm_view_in_motion(view,now) || now-hwm_zoom_pinch_time<.15) hwm_zoom_rest_focus_armed=true;
#endif
    CGRect bounds = hwm_bounds(view);
    double offset = hwm_offset(view, now);
    double camera_y=hwm_plane_camera_y(now), plane_scale=hwm_plane_scale;
    double leadX=fmax(-240,fmin(240,3*(offset-hwm_rendered_offset)*plane_scale));
    double leadY=fmax(-240,fmin(240,3*(camera_y-hwm_rendered_camera_y)*plane_scale));
    hwm_rendered_offset = offset; hwm_rendered_camera_y = camera_y; hwm_rendered_plane_scale=plane_scale;
    bool active = hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling;
    bool batched=false;
    // While the strip is travelling, a window that is off screen before and
    // after a frame does not need that frame: only what can be seen is moved.
    // Everything is brought up to date once the strip rests.
    bool travelling=hwm_view_in_motion(view,now);
    // Use a single presentation path throughout a grab, including when a
    // window crosses the menu bar or the boundary between two displays.
    bool direct_pan=hwm_mouse_pan_active(now);
    view->strip_projected_until=0;
    if(hwm_shelf_moving(now)) active=true;
    hwm_visibility_prepare(view,now);
    CGRect screen=hwm_screen(view),surface=hwm_display_surface(view);
    CGRect visible=CGRectInset(surface,-HSTRIP_OFFSCREEN_MARGIN,-HSTRIP_OFFSCREEN_MARGIN);
    // Warm only the leading edge for up to three frames. A projected
    // offscreen window keeps its hidden flag until it actually enters.
    if(travelling) visible=CGRectUnion(visible,CGRectOffset(visible,leadX,leadY));
    for (struct window_node *node = window_node_find_first_leaf(view->root); node; node = window_node_find_next_leaf(node)) {
        for (int i = 0; i < node->window_count; ++i) {
            struct window *window = window_manager_find_window(&g_window_manager, node->window_list[i]);
            if (!window || !window->strip_initialized || window->id==hwm_drag_window || window->id==hwm_edge_window) continue;
            /* A release deadline ends pointer ownership, not uncertainty about
             * AppKit's final surface. Never overwrite that surface with an old
             * model point while CGWindowList is unavailable. Adopt it using
             * the last displayed camera before applying any newer camera. */
            if(direct_pan && window->strip_native_move_pending) hwm_drag_native_pending_pan(view,window,now);
            if(window->strip_native_move_pending) {
                CGRect shown=CGRectNull,native=CGRectNull;
                double old_scale=window->strip_last_plane_scale;
                horizontal_event_settle(); // The displayed frame must reflect the last camera sent.
                if(!(old_scale>0) || !hwm_plane_displayed_frame(window->id,&shown) ||
                   SLSGetWindowBounds(g_connection,window->id,&native)!=kCGErrorSuccess) { active=true; continue; }
                window->strip_world_x=window->strip_from_x=(shown.origin.x-bounds.origin.x)/old_scale+window->strip_last_offset;
                window->strip_world_y=window->strip_from_y=(shown.origin.y-bounds.origin.y)/old_scale+window->strip_last_camera_y;
                window->frame=native;
                window->strip_width=window->strip_from_width=native.size.width;
                window->strip_height=window->strip_from_height=native.size.height;
                window->strip_last_frame=native; window->strip_last_frame.origin=shown.origin;
                window->strip_start=now-hwm_duration;
                window->strip_native_move_pending=window->strip_native_move_confirmed=false; window->strip_transform_dirty=true;
            }
            if(hwm_workflow_tab_hidden(window)) {
                if(!batched) { hwm_batch_begin_plane(); batched=true; }
                hwm_visibility_set(window,true,CGRectNull);
                // Hidden tabs need opacity only. Never move a native anchor
                // offscreen just to park its displayed surface.
                window->strip_size_pending=false;
                if(now-window->strip_start<hwm_duration+.5) active=true;
                continue;
            }
            // The visibility transaction below reveals a restored tab
            // together with its new placement. An independent fade from
            // zero can blink a tab already revealed by the native path.
            // AX notifications can arrive after mouse-up or during a camera
            // animation. Defer reconciliation while our own resize is in flight,
            // but never discard the application's final accepted geometry.
            if(window->strip_native_resize_pending) {
                active=true;
                bool size_animation=now-window->strip_start<hwm_duration &&
                    (fabs(window->strip_width-window->strip_from_width)>.5 || fabs(window->strip_height-window->strip_from_height)>.5);
                if(!direct_pan && !hwm_camera_animating && !size_animation && !window->strip_size_pending && !hwm_resize_busy(window)) {
                    CGRect measured=CGRectNull;
                    horizontal_event_settle();
                    // A display-sized frame may be native fullscreen; the resize
                    // hook or the sweep asks the application before it is adopted.
                    if(SLSGetWindowBounds(g_connection,window->id,&measured)==kCGErrorSuccess &&
                       measured.size.width>=100 && measured.size.height>=100 && hwm_fullscreen_frame_adoptable(window,measured)) {
                        window->frame=measured;
                        window->strip_width=window->strip_from_width=measured.size.width;
                        window->strip_height=window->strip_from_height=measured.size.height;
                        window->strip_vel_width=window->strip_vel_height=0;
                        window->strip_last_frame.size=measured.size;
                        window->strip_transform_dirty=true;
                    }
                    window->strip_native_resize_pending=now<window->strip_native_resize_until;
                }
            }
            window->strip_native_failures=0; // The next resting placement starts afresh.
            double elapsed = now-window->strip_start, t = elapsed/hwm_duration, unused;
            double x = hwm_window_sample(window->strip_from_x,window->strip_world_x,window->strip_vel_x,elapsed,hwm_window_zeta,&unused);
            double y = hwm_window_sample(window->strip_from_y,window->strip_world_y,window->strip_vel_y,elapsed,hwm_window_zeta,&unused);
            double height = hwm_window_sample(window->strip_from_height,window->strip_height,window->strip_vel_height,elapsed,1,&unused);
            double width = hwm_window_sample(window->strip_from_width,window->strip_width,window->strip_vel_width,elapsed,1,&unused);
            if(t<1) {
                active=true;
                if(fabs(x-window->strip_world_x)>.5 || fabs(y-window->strip_world_y)>.5 ||
                   fabs(width-window->strip_width)>.5 || fabs(height-window->strip_height)>.5)
                    view->strip_projected_until=fmax(view->strip_projected_until,window->strip_start+hwm_duration);
            }
            /* The application's native frame stays fixed. Only its compositor
             * transform projects it onto the plane, so AppKit cannot clamp a
             * pan back onto the menu-bar edge. strip_last_frame stores displayed
             * origin and unscaled size; it is never a native bounds cache. */
            double own_offset=offset, shift=0, own_y=camera_y;
            /* Snap the world and camera terms to the device-pixel grid
             * separately, at every zoom, so every window shifts by the same
             * whole number of pixels each frame: gaps between windows never
             * wobble during a pan, and slow motion moves a pixel at a time
             * rather than a whole (two-pixel) point. hwm_zoom_render_native
             * places native frames with the same rule in whole points. */
            /* At 100% a window comes to rest at its world position rounded
             * to whole points (hwm_zoom_render_native), as native frames
             * are. Every frame of its motion is drawn on that same grid: a
             * window whose world position ends in .5 otherwise rode half a
             * point off its resting frame, and hopped a pixel ~0.1 s after
             * each pan or glide stopped (measured live: 860 -> 861). A
             * window animating from where it was drawn takes the offset on
             * over its flight, so its first frame does not step either. */
            if(plane_scale==1) {
                double grid=isfinite(t) && t<1 ? fmax(0,t) : 1;
                x+=(round(window->strip_world_x)-window->strip_world_x)*grid;
                y+=(round(window->strip_world_y)-window->strip_world_y)*grid;
            }
            // A save sheet can cancel the close. Slide only the image, so
            // neither the layout nor a saved camera inherits the effect.
            bool sliding=window->strip_close_pending && window->strip_close_ghost && hwm_close_style==1 && hwm_duration>.01;
            if(sliding) {
                double progress=fmax(0,fmin(1,(now-window->strip_close_start)/HWMCloseDuration));
                y+=fmin(120,height*.12)*progress*progress;
                view->strip_projected_until=fmax(view->strip_projected_until,window->strip_close_start+HWMCloseDuration);
            }
            x=hwm_pixel(x*plane_scale)/plane_scale; y=hwm_pixel(y*plane_scale)/plane_scale;
            own_offset=hwm_pixel(own_offset*plane_scale)/plane_scale; own_y=hwm_pixel(own_y*plane_scale)/plane_scale;
            CGRect base=CGRectMake(round(hwm_plane_project_physical(x,own_offset,bounds.origin.x,plane_scale)),
                                   round(hwm_plane_project_physical(y,own_y,bounds.origin.y,plane_scale)),
                                   round(hwm_plane_physical_size(width)),round(hwm_plane_physical_size(height)));
            CGRect frame=CGRectMake(hwm_pixel(hwm_plane_project_physical(x,own_offset,bounds.origin.x,plane_scale)),
                                    hwm_pixel(hwm_plane_project_physical(y,own_y,bounds.origin.y,plane_scale)),
                                    round(hwm_plane_physical_size(width*plane_scale)),round(hwm_plane_physical_size(height*plane_scale)));
            /* The shown origin is the pixel-snapped one. Keep base on it too,
             * so "did it move", the focus ring and layout restarts all see
             * exactly where the window is drawn. Its size stays whole points. */
            base.origin=frame.origin;
            CGRect last = window->strip_last_frame;
            bool hidden=!CGRectIntersectsRect(frame,surface);
            bool revealing=window->strip_offscreen && !hidden;
            // Drawn off screen it is already out of sight. Hiding it waits
            // for rest, so a window that the camera sweeps out of view and
            // back costs no helper command in the middle of the motion.
            // Off this display can still mean on the adjacent desktop.
            // Hide in the movement transaction before skipping distant frames.
            if(hidden && travelling && !window->strip_offscreen && !hwm_planes_overlaps_other(frame)) active=true;
            else if(hidden && (!window->strip_offscreen || hwm_visibility_has_companion(window->id))) {
                if(!batched) { hwm_batch_begin_plane(); batched=true; }
                hwm_visibility_set(window,true,frame);
            }
            bool resize = (CGRectIsNull(last) || fabs(last.size.width-base.size.width) >= 1 || fabs(last.size.height-base.size.height) >= 1);
            // AppKit limits AX size to the room remaining after the native
            // anchor. Relocate that anchor only for an explicit growing resize,
            // then restore the displayed projection in the same hidden batch.
            // Camera movement and dragging never take this path.
            bool anchor_moved=false;
            CGPoint anchor=window->frame.origin;
            if(resize && !CGRectIsNull(last)) {
                if(window->strip_width>window->frame.size.width && anchor.x+window->strip_width>CGRectGetMaxX(screen)) anchor.x=bounds.origin.x;
                if(window->strip_height>window->frame.size.height && anchor.y+window->strip_height>CGRectGetMaxY(screen)) anchor.y=bounds.origin.y;
                if(!CGPointEqualToPoint(anchor,window->frame.origin)) {
                    if(!batched) { hwm_batch_begin_plane(); batched=true; }
                    if(!scripting_addition_move_window(window->id,anchor.x,anchor.y)) {
                        ++hwm_move_failures; hwm_backend_ok=false; hwm_batch_end(); return false;
                    }
                    window->frame.origin=anchor; anchor_moved=true;
                }
            }
            bool move = revealing || resize || CGRectIsNull(last) || !CGPointEqualToPoint(last.origin, base.origin);
            if (move && travelling && !resize && !window->strip_size_pending && !CGRectIsNull(last) &&
                !CGRectIntersectsRect(last,visible) && !CGRectIntersectsRect(frame,visible)) {
                node->area = (struct area) { frame.origin.x, frame.origin.y, frame.size.width, frame.size.height };
                continue;
            }
            /* At 100% the native frame itself rides with the camera, in the
             * same transaction. Drawn over a still native frame, a window's
             * frosted backdrop slid along with it and popped back into place
             * when the pan ended, and its menus opened behind it. Above the
             * menu bar AppKit would push the frame back down, and a window
             * completely off screen is pulled back to the edge: those, and
             * any resize, keep the presentation transform. */
            bool restore_size=!resize && window->frame.size.width>0 && window->frame.size.height>0 &&
                hwm_zoom_size_restoring(window->id) &&
                (fabs(base.size.width-window->frame.size.width)>1 || fabs(base.size.height-window->frame.size.height)>1);
            bool ride=!sliding && !restore_size && !direct_pan && !hwm_wheel_projecting(now) && !(hwm_camera_wheel && hwm_camera_animating) && plane_scale==1 && !resize && !anchor_moved && !hidden && !window->strip_size_pending &&
                      !window->strip_native_resize_pending && frame.origin.y>=screen.origin.y-.5 &&
                      !hwm_planes_spills(frame) && !hwm_planes_overlaps_other(frame) && scripting_addition_plane_native_supported();
            bool send=ride ? move || window->strip_transform_dirty || !window->strip_native_riding :
                             move || window->strip_transform_dirty || !window->strip_plane_scaled || window->strip_last_plane_scale!=plane_scale;
            if(send) {
                if(!batched) { hwm_batch_begin_plane(); batched=true; }
                if(ride ? !scripting_addition_set_plane_native(window->id,frame.origin.x,frame.origin.y) :
                   restore_size ? !scripting_addition_set_plane_transform_xy(window->id,frame.origin.x,frame.origin.y,
                            base.size.width*plane_scale/window->frame.size.width,base.size.height*plane_scale/window->frame.size.height) :
                          !scripting_addition_set_plane_transform(window->id,frame.origin.x,frame.origin.y,plane_scale)) {
                    ++hwm_move_failures; hwm_backend_ok=false;
                    hwm_batch_end(); return false;
                }
                if(ride) window->frame.origin=frame.origin;
                window->strip_plane_scaled=!ride; window->strip_native_riding=ride; window->strip_transform_dirty=false; window->strip_plane_carried=false;
                window->strip_last_frame=base;
                window->strip_last_offset=own_offset;
                window->strip_last_camera_y=own_y;
                window->strip_last_shift=shift;
            }
            window->strip_last_plane_scale=plane_scale;
            if(!hidden && (window->strip_offscreen || hwm_visibility_has_companion(window->id)) &&
               !(travelling && hwm_visibility_defer_reveal(window))) {
                if(!batched) { hwm_batch_begin_plane(); batched=true; }
                hwm_visibility_set(window,false,frame);
            }
            if (resize) {
                if(anchor_moved) hwm_batch_settle();
                ++hwm_resize_operations;
                // Size goes through Accessibility, handed off so that this frame
                // never waits for the application to answer.
                hwm_resize_submit(window,base,CGRectIsNull(last) || fabs(last.size.height-base.size.height)>=1);
                window->strip_size_pending = true;
                window->strip_size_confirmed = false;
                window->strip_size_sent_at = now;
            }
            node->area = (struct area) { frame.origin.x, frame.origin.y, frame.size.width, frame.size.height };
            if (window->strip_size_pending) {
                if (direct_pan || hwm_camera_animating || now-window->strip_size_sent_at < .25 || t < 1 || hwm_resize_busy(window)) {
                    active = true;
                } else {
                    window->strip_size_pending = false;
                    CGRect actual = CGRectNull;
                    hwm_batch_settle();
                    bool measured=SLSGetWindowBounds(g_connection,window->id,&actual)==kCGErrorSuccess;
                    if(measured) window->frame=actual;
                    window->strip_transform_dirty=true; active=true;
                    scripting_addition_set_layer(window->id,LAYER_BELOW);
                    if (measured &&
                        isfinite(actual.size.width) && actual.size.width >= 160 &&
                        (fabs(actual.size.width-window->strip_width)>1 || fabs(actual.size.height-window->strip_height)>1)) {
                        // A final AX write can lose to an app's delayed resize
                        // while its origin is moving. Confirm the requested final
                        // size once before treating an intermediate as a limit.
                        if(!window->strip_size_confirmed) {
                            window->strip_size_confirmed=true; window->strip_size_pending=true;
                            window->strip_size_sent_at=now;
                            hwm_resize_submit(window,base,true);
                            active=true; continue;
                        }
                        // A height mismatch or a failed grow says nothing
                        // about minimum width. Learn only a rejected shrink.
                        if(actual.size.width>window->strip_width+1)
                            window->strip_min_width=fmax(window->strip_min_width,actual.size.width);
                        bool tiling_adoption=hwm_tile_split_begin_renderer_adoption(view,window);
                        hwm_column_width(view,window,actual.size.width);
                        if(isfinite(actual.size.height) && actual.size.height>=100) window->strip_height=actual.size.height;
                        if(tiling_adoption) hwm_tile_split_end_renderer_adoption(view);
                        window->strip_full_width = false;
                        window->strip_last_frame.size = actual.size;
                        if(batched) hwm_batch_end();
                        hwm_layout(view,true);
                        return true;
                    }
                }
            }
        }
    }
    if(batched) hwm_batch_end();
#ifdef HWM_NATIVE_ZOOM
    // The final camera sample can end motion inside this render. Run once
    // more to align native frames, even with a stationary pointer.
    if(hwm_plane_scale==1) active=true;
    else if(hwm_zoom_rest_focus_armed) {
        if(hwm_view_in_motion(view,now) || now-hwm_zoom_pinch_time<.15) active=true;
        else hwm_zoom_rest_focus(view);
    }
#endif
    return active;
}

static bool hwm_view_in_motion(struct view *view,double now)
{
    return hwm_camera_animating || ((hwm_drag_window || hwm_item_drag.confirmed) && now-hwm_drag_edge_panned_at<.05) ||
           view->strip_scrolling || hwm_plane_y_scrolling || __atomic_load_n(&__pending_gesture,__ATOMIC_ACQUIRE) ||
           hwm_mouse_pan_active(now) || now-hwm_last_input<.15 || hwm_shelf_moving(now);
}

static bool horizontal_window_changed(struct window *window, struct view *view, bool resized)
{
#ifdef HWM_PLANE_GROUPS_H
    if(window && window->id!=hwm_drag_window) hwm_snap_index_invalidate();
#endif
    if (!hwm_ready || !view || view->layout != VIEW_STRIP) return false;
    if (hwm_paused || hwm_overview_active) return true;
#ifdef HWM_NATIVE_ZOOM
    if(hwm_zoom_size_restoring(window->id) || hwm_zoom_native_busy(window->id)) { hwm_wake(); return true; }
    // Workspace preparation owns native position; late AX notifications must
    // not reinterpret that hidden anchor as a user change to the world layout.
    if(hwm_zoom_workspace && !resized) { hwm_wake(); return true; }
#endif
    if(hwm_workflow_tab_hidden(window)) { hwm_wake(); return true; }
    if (hwm_edge_update(window,view)) return true;
    if (hwm_drag_window==window->id) return true;
    if (!resized && g_mouse_state.window==window && !CGRectIsNull(window->strip_last_frame)) {
        /* A delayed native window notification must follow the left press that
         * owns g_mouse_state, never the newest tap sample from a later right
         * click. A terminal left press has no active sample and cannot reopen
         * a native drag. */
        uint64_t generation=hwm_mouse_pointer_generation;
        CGPoint point;
        if(hwm_mouse_pointer_button==kCGMouseButtonLeft && generation &&
           hwm_pointer_sample_active_point_for_generation(generation,&point)) {
            if (g_mouse_state.current_action==MOUSE_MODE_NONE &&
                hypot(point.x-g_mouse_state.down_location.x,point.y-g_mouse_state.down_location.y)>3) {
                hwm_drag_point=point;
                hwm_drag_started(window);
                if(hwm_drag_window==window->id) {
                    hwm_drag_pointer_generation=generation;
                }
                return true;
            }
        }
    }
    // Accessibility notifications can arrive behind the display-link renderer.
    // They must not restart an in-progress transition with an obsolete frame.
    double now = hwm_now();
    if (hwm_view_in_motion(view,now) || window->strip_size_pending || now-window->strip_start < hwm_duration+.1 || hwm_resize_busy(window)) {
        if(!resized) window->strip_transform_dirty=true;
        hwm_wake();
        return true;
    }
    CGRect actual = CGRectNull;
    if (SLSGetWindowBounds(g_connection,window->id,&actual) != kCGErrorSuccess) return true;
    if (resized && isfinite(actual.size.width) && actual.size.width >= 160 && isfinite(actual.size.height) && actual.size.height >= 100 &&
        (fabs(actual.size.width-window->strip_width)>1 || fabs(actual.size.height-window->strip_height)>1)) {
        hwm_column_width(view,window,actual.size.width);
        window->strip_height=actual.size.height;
        window->strip_full_width = false;
        window->frame=actual; window->strip_native_resize_pending=false;
        window->strip_transform_dirty=true;
        window->strip_last_frame.size = actual.size;
        window->strip_last_offset=hwm_shelf_offset(view,hwm_shelf_of(window),now);
        hwm_layout(view,true);
    } else if (!resized) {
        // Native moves are distinct from the plane projection. Reapply only
        // the absolute transform; never adopt a native origin as a world point.
        window->frame=actual;
        window->strip_transform_dirty=true;
        hwm_wake();
    }
    return true;
}

static bool horizontal_window_moved(struct window *window)
{
#ifdef HWM_PLANE_GROUPS_H
    if(window && window->id!=hwm_drag_window) hwm_snap_index_invalidate();
#endif
    struct view *view = window_manager_find_managed_window(&g_window_manager,window);
    // A floating window is moved by its application; one tick re-seats its border.
    if (hwm_ready && !view && window->id==hwm_feedback_focus_id) hwm_wake();
    if (!hwm_ready || !view || view->layout != VIEW_STRIP) return false;
    if(hwm_view_in_motion(view,hwm_now())) return true;
    horizontal_event_settle(); // The event loop leaves this to the handler.
    CGRect actual = CGRectNull;
    if (SLSGetWindowBounds(g_connection,window->id,&actual) == kCGErrorSuccess)
        window->frame.origin = actual.origin;
    return horizontal_window_changed(window,view,false);
}

/* Called for every Accessibility resize notification, before the engine asks
 * the application anything. While the strip owns a window's geometry those
 * notifications are echoes of its own requests; answering each with further
 * blocking Accessibility queries is what made resizing stutter. Returns true
 * when the notification needs no further handling. */
static bool horizontal_resize_event(struct window *window)
{
    ++window->strip_native_resize_events;
    struct view *view = window_manager_find_managed_window(&g_window_manager,window);
    if (!hwm_ready || hwm_paused || !view || view->layout != VIEW_STRIP) return false;
    if (hwm_overview_active) return true;
    if (window->id==hwm_edge_window) { hwm_edge_update(window,view); hwm_wake(); return true; }
    // Entering native fullscreen is a resize too. The tile is handed to
    // macOS here: the engine's own check can find this frame already cached.
    if(hwm_mouse_pan_active(hwm_now())) {
        // Querying a busy app about fullscreen can stall every tile. The
        // drain checks the current Space and frame after the grab is over.
        hwm_fullscreen_defer(window);
    } else {
        if(hwm_fullscreen_began(window,view)) return true;
        // A window moved to another Space is the engine's to handle.
        if(hwm_window_left_strip(window)) return false;
    }
    window->strip_native_resize_pending=true;
    // AppKit may notify before WindowServer publishes the new bounds. Keep
    // sampling briefly so the first, still-old read cannot end reconciliation.
    window->strip_native_resize_until=hwm_now()+.15;
    window->strip_transform_dirty=true;
    // This is work even when the camera is idle. The legacy engine may
    // debounce an AX echo before horizontal_window_changed ever runs.
    hwm_wake();
    return true;
}
