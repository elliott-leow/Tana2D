/* Overview pointer ownership lasts from press to release. The ordinary app
 * never receives a half-click; each movement presents immediately. */
static bool hwm_plane_pick_take_queued_drag_allowance(void);
static uint64_t hwm_plane_pick_current_dispatch_generation(void);
static CGPoint hwm_plane_background_camera;
static bool hwm_plane_background_dragged;
static void hwm_plane_pointer_finish(bool choose)
{
    struct view *view=hwm_view();
    struct window *w=window_manager_find_window(&g_window_manager,hwm_plane_pick_window);
    bool dragged=w && hwm_drag_window==w->id;
    if(dragged) hwm_drag_release(view,w);
    hwm_plane_pick_window=0;
    if(choose && !dragged && (hwm_plane_selecting || hwm_plane_pick_automatic)) hwm_plane_choose_window(view,w);
    hwm_plane_pick_automatic=false; hwm_plane_pan_press=false;
}
static void hwm_plane_pointer_release_at(CGPoint point,bool choose)
{
    struct window *released=hwm_plane_window_at(hwm_view(),point);
    bool same=released && released->id==hwm_plane_pick_window;
    hwm_plane_pointer_finish(choose && same && !hwm_plane_background_dragged && (!hwm_plane_pan_press || hwm_mouse_browsing()));
}
static void hwm_plane_pointer(CGEventType type,CGPoint point)
{
    struct view *view=hwm_view();
    if(!view) { hwm_plane_pointer_finish(false); return; }
    if(type==kCGEventLeftMouseDown) {
#ifdef HWM_NATIVE_ZOOM
        hwm_zoom_cancel_native(); hwm_zoom_workspace=true;
#endif
        hwm_plane_pointer_finish(false);
        hwm_plane_pick_automatic=!hwm_plane_selecting;
        struct window *w=hwm_plane_window_at(view,point);
        hwm_plane_pick_window=w?w->id:0; hwm_plane_pick_origin=point;
        // Freeze the view at the frame being grabbed, including a fit animation.
        hwm_plane_camera_stop(view,hwm_now());
        hwm_plane_set_camera(view,hwm_offset(view,hwm_now()),hwm_plane_camera_y(hwm_now()),false);
        hwm_plane_background_dragged=false;
        hwm_plane_background_camera=CGPointMake(hwm_offset(view,hwm_now()),hwm_plane_camera_y(hwm_now()));
        return;
    }
    struct window *w=window_manager_find_window(&g_window_manager,hwm_plane_pick_window);
    bool queued=hwm_plane_pick_take_queued_drag_allowance();
    if(!w || hwm_plane_pan_press) {
        if(type==kCGEventLeftMouseDragged && atomic_load(&hwm_workspace_browsing) &&
           (!atomic_load(&hwm_drag_release_pending) || queued)) {
            if(hypot(point.x-hwm_plane_pick_origin.x,point.y-hwm_plane_pick_origin.y)>=5)
                hwm_plane_background_dragged=true;
            if(hwm_plane_background_dragged) hwm_plane_set_camera(view,
                hwm_plane_background_camera.x-(point.x-hwm_plane_pick_origin.x)/hwm_plane_scale,
                hwm_plane_background_camera.y-(point.y-hwm_plane_pick_origin.y)/hwm_plane_scale,false);
        }
        if(type==kCGEventLeftMouseUp) hwm_plane_pointer_finish(false);
        return;
    }
    if(type==kCGEventLeftMouseDragged && (hwm_plane_selecting || hwm_plane_pick_automatic) &&
       (!atomic_load(&hwm_drag_release_pending) || queued)) {
        if(!hwm_drag_window && hypot(point.x-hwm_plane_pick_origin.x,point.y-hwm_plane_pick_origin.y)>=5) {
            hwm_drag_cancelled=false;
            hwm_drag_point=point;
            hwm_drag_started(w); hwm_drag_pointer_origin=hwm_plane_pick_origin;
            if(hwm_drag_window==w->id) hwm_drag_pointer_generation=hwm_plane_pick_current_dispatch_generation();
        }
        if(hwm_drag_window==w->id) {
            hwm_drag_point=point; hwm_drag_move=hwm_drag_world_at(view,point);
            hwm_drag_move_pending=false; hwm_drag_submit_plane(view,w,hwm_drag_move);
            ++hwm_prof_drag_events; hwm_wake();
        }
    }
    if(type==kCGEventLeftMouseUp) hwm_plane_pointer_release_at(point,true);
}
