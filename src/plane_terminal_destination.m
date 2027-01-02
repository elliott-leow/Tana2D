/* A terminal can arrive while the pointer is already panning another
 * display. Route its window now, then draw that display when input settles.
 * Keep the newest arrival per display. Never hold a window pointer. */
typedef struct { uint64_t space; uint32_t display,wid; pid_t pid; } HWMTerminalArrival;
static HWMTerminalArrival hwm_terminal_arrivals[HWM_DISPLAY_PLANES];

/* Window discovery and the later tiling pass both ask for a destination.
 * Capture one request per window, even if its Space is already live. */
static void hwm_terminal_admit(struct window *w)
{
    if(!w->application || w->strip_placed || w->strip_initialized || w->strip_launch_space ||
       !hwm_terminal_pending(hwm_now()) || window_manager_is_secondary_window(w) ||
       window_manager_is_transient_window(w)) return;
    HWMTerminalRequest request=hwm_terminal_take(hwm_bundle(w),hwm_now());
    w->strip_launch_space=request.space;
    w->strip_launch_display=request.display;
    w->strip_launch_opener=request.opener;
    w->strip_launch_opener_pid=request.opener_pid;
    w->strip_launch_opener_added=request.opener_added;
    w->strip_launch_camera=CGPointMake(request.camera.x,request.camera.y);
    w->strip_launch_camera_valid=request.camera.scale==1 && hwm_plane_camera_valid(request.camera);
}

static bool hwm_terminal_can_present(void)
{
    return !hwm_middle_protects_camera(hwm_now()) && hwm_planes_switchable(false);
}

static bool hwm_terminal_present_deferred(void)
{
    for(size_t i=0;i<HWM_DISPLAY_PLANES;i++) {
        HWMTerminalArrival a=hwm_terminal_arrivals[i];
        if(!a.wid) continue;
        if(!hwm_terminal_can_present()) return false;
        hwm_terminal_arrivals[i]=(HWMTerminalArrival){0};
        int index=hwm_display_planes_for_space(&hwm_planes,a.space);
        if(index<0 || hwm_planes.plane[index].display!=a.display || !space_is_visible(a.space)) continue;
        struct window *w=window_manager_find_window(&g_window_manager,a.wid);
        if(!hwm_plane_window_available(w) || w->application->pid!=a.pid) continue;
        if(!w->strip_placed && w->strip_launch_space==a.space && hwm_now()-w->strip_added<5) {
            hwm_terminal_arrivals[i]=a;
            continue;
        }
        struct view *view=window_manager_find_managed_window(&g_window_manager,w);
        if(!view || view->sid!=a.space || view->layout!=VIEW_STRIP || !w->strip_placed) continue;
        // The user may already be working in this view. Do not pull it back.
        if(hwm_space==a.space) continue;
        hwm_planes_activate(index);
        HWMPlaneCamera next;
        CGRect bounds=hwm_bounds(view);
        if(hwm_plane_reveal(hwm_view_camera(view,hwm_now()),hwm_plane_frame_rect(view,w),
                            (HWMPlaneRect){0,0,bounds.size.width,bounds.size.height},&next))
            hwm_plane_set_camera(view,next.x,next.y,true);
        return true;
    }
    return false;
}

/* New windows normally join the live plane. A desktop launch names its
 * Space at key-down. Existing windows keep their own display's plane. */
static uint64_t horizontal_destination(struct window *window,uint64_t sid)
{
    if(!hwm_ready || !hwm_space || !space_is_user(sid) || !space_is_user(hwm_space)) return sid;
    uint64_t target=hwm_planes_destination(window,sid);
    int launch_plane=-1;
    if(window && window->application && window->strip_launch_space && !window->strip_placed &&
       hwm_now()-window->strip_added<5) {
        uint64_t space=window->strip_launch_space;
        int index=hwm_display_planes_for_space(&hwm_planes,space);
        if(index>=0 && space!=hwm_space && hwm_planes.plane[index].display==window->strip_launch_display &&
           space_is_user(space) && space_is_visible(space)) {
            target=space;
            launch_plane=index;
        }
    }
    if(!target || !space_is_user(target)) target=hwm_space;
    if(sid!=target && !scripting_addition_move_window_to_space(target,window->id)) return sid;
    if(launch_plane>=0) {
        if(hwm_terminal_can_present()) hwm_planes_activate(launch_plane);
        else hwm_terminal_arrivals[launch_plane]=(HWMTerminalArrival){target,hwm_planes.plane[launch_plane].display,
                                                                    window->id,window->application->pid};
    }
    return target;
}
