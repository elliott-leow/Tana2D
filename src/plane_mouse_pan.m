/* These gestures work directly over the live desktop, without entering
 * selection or letting an unmodified wheel move the workspace. */
static bool hwm_mouse_direct_allowed(CGEventRef event)
{
    return atomic_load(&hwm_mouse_mode) && !hwm_suspended && !hwm_overview_active &&
        !hwm_plane_select_click && !atomic_load(&hwm_input_guard.down) &&
        !atomic_load(&hwm_native_touch_active) && !mission_control_is_active() &&
        hwm_zoom_workspace_contains(CGEventGetLocation(event));
}

/* Merge reports from a fast mouse while a camera update is waiting. The tap
 * starts the next press in a fresh batch, even if the last one hasn't drawn. */
typedef struct { CGPoint delta,origin; unsigned epoch; uint64_t press; } HWMMiddlePan;
static os_unfair_lock hwm_middle_lock=OS_UNFAIR_LOCK_INIT;
static HWMMiddlePan *hwm_middle_pending;
static void hwm_middle_enqueue(CGPoint delta)
{
    os_unfair_lock_lock(&hwm_middle_lock);
    HWMMiddlePan *pan=hwm_middle_pending;
    if(pan && pan->epoch==hwm_middle.epoch && pan->press==CGEventGetTimestamp(hwm_middle.down)) {
        pan->delta.x+=delta.x; pan->delta.y+=delta.y;
        os_unfair_lock_unlock(&hwm_middle_lock);
        return;
    }
    pan=malloc(sizeof(*pan));
    if(pan) {
        *pan=(HWMMiddlePan){delta,CGEventGetLocation(hwm_middle.down),hwm_middle.epoch,CGEventGetTimestamp(hwm_middle.down)};
        hwm_middle_pending=pan;
    }
    os_unfair_lock_unlock(&hwm_middle_lock);
    if(pan) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,pan,HWM_MIDDLE_PAN);
}
static void hwm_middle_apply(HWMMiddlePan *pan)
{
    os_unfair_lock_lock(&hwm_middle_lock);
    if(pan==hwm_middle_pending) hwm_middle_pending=NULL;
    os_unfair_lock_unlock(&hwm_middle_lock);
    struct view *view=hwm_view();
    if(view && pan->epoch==atomic_load(&hwm_middle_epoch) && !hwm_paused && !hwm_suspended &&
       !atomic_load(&hwm_plane_hidden) && !hwm_overview_active && !mission_control_is_active() &&
       !hwm_plane_pointer_owned() && !g_mouse_state.window && !hwm_plane_gesture.active &&
       !hwm_planes_drag_elsewhere(pan->origin)) {
        double now=hwm_now();
        hwm_plane_camera_stop(view,now);
        HWMPlaneCamera camera=hwm_place_now(view);
        hwm_zoom_detent_armed=false;
        hwm_click_navigation(now);
        hwm_plane_set_camera(view,camera.x-pan->delta.x/camera.scale,camera.y-pan->delta.y/camera.scale,false);
        hwm_last_input=now;
    }
    free(pan);
}
