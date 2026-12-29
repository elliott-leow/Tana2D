/* A window parked outside the viewport still determines how far the
 * user can zoom out. It must not become a click or focus target. */
static bool hwm_plane_window_available(struct window *w)
{
    return w && w->application && !w->strip_close_ghost && !w->strip_close_pending && w->strip_close_restore_at<=0 &&
           !hwm_workflow_tab_hidden(w) && !window_check_flag(w,WINDOW_MINIMIZE) && !w->application->is_hidden;
}
static bool hwm_plane_window_selectable(struct view *view,struct window *w)
{
    return view && hwm_plane_window_available(w) && !w->strip_offscreen && view_find_window_node(view,w->id);
}
static bool hwm_plane_contains(struct window *w,CGPoint point)
{
    CGRect frame=w->strip_last_frame;
    if(CGRectIsEmpty(frame)) return false;
    double scale=w->strip_last_plane_scale>0 ? w->strip_last_plane_scale : 1;
    frame.size.width*=scale; frame.size.height*=scale;
    return CGRectContainsPoint(frame,point);
}
static double hwm_pinch_floor_for(struct view *view)
{
    double x0=INFINITY,y0=INFINITY,x1=-INFINITY,y1=-INFINITY;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_window_available(w) || !(w->strip_width>0) || !(w->strip_height>0)) continue;
        x0=fmin(x0,w->strip_world_x); y0=fmin(y0,w->strip_world_y);
        x1=fmax(x1,w->strip_world_x+w->strip_width); y1=fmax(y1,w->strip_world_y+w->strip_height);
    }
    CGRect bounds=hwm_bounds(view);
    if(!(x1>x0) || !(y1>y0) || bounds.size.width<=0 || bounds.size.height<=0) return HWM_PINCH_FLOOR;
    double fit=.85*fmin(bounds.size.width/(x1-x0),bounds.size.height/(y1-y0));
    return fmax(HWM_PLANE_MIN_SCALE,fmin(HWM_PINCH_FLOOR,fit));
}
/* A surface above the plane that the pointer must not reach through: a menu,
 * popup or panel of an application on the plane, or anything at menu level.
 * Focusing the window beneath one of these dismisses it. */
static bool hwm_plane_surface_blocks(struct view *view,uint32_t wid,int owner,bool *desktop)
{
    pid_t pid=0; int level=0;
    if(SLSGetWindowLevel(g_connection,wid,&level)!=kCGErrorSuccess) return false;
    // Desktop icons and the wallpaper: nothing that can be selected lies further down.
    if(desktop && level<=CGWindowLevelForKey(kCGDesktopIconWindowLevelKey)) { *desktop=true; return false; }
    if(level>=CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey)) return true;
    // The desktop (Finder's icons, the wallpaper) is beneath every window.
    if(level<CGWindowLevelForKey(kCGNormalWindowLevelKey)) return false;
    if(SLSConnectionGetPID(owner,&pid)!=kCGErrorSuccess || pid<=0) return false;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(w && w->application && w->application->pid==pid) return true;
    }
    return false;
}
/* The window the pointer is over as drawn: a plane window, or a floating
 * window above the plane (*floating). NULL when a menu or popup is in the way. */
static struct window *hwm_plane_surface_at(struct view *view,CGPoint point,bool *floating)
{
    if(floating) *floating=false;
    if(!view) return NULL;
    struct window *target=NULL;
#ifdef HWM_NATIVE_ZOOM
    /* The workspace input surface and focus border can both be above a card.
     * Walk the displayed stack rather than picking the first model rectangle
     * when cards overlap. */
    uint32_t previous=0,wid=0; int owner=0; CGPoint local=CGPointZero; bool desktop=false;
    for(int depth=0;depth<32 && !desktop;depth++) {
        if(SLSFindWindowAndOwner(g_connection,previous,depth?-1:1,0,&point,&local,&wid,&owner)!=kCGErrorSuccess || !wid || wid==previous) break;
        previous=wid;
        struct window *candidate=window_manager_find_window(&g_window_manager,wid);
        if(hwm_plane_window_selectable(view,candidate)) {
            // A locked tile's native hit region can remain at a different
            // location from its displayed surface after a pan.
            if(!hwm_plane_contains(candidate,point)) continue;
            target=candidate; break;
        }
        if(owner==g_connection) continue; // Our own border and overlays.
        if(candidate && candidate->application && candidate->is_root && !view_find_window_node(view,candidate->id) &&
           window_check_flag(candidate,WINDOW_FLOAT) && !window_check_flag(candidate,WINDOW_MINIMIZE) &&
           !candidate->application->is_hidden && window_manager_is_window_eligible(candidate)) {
            if(!floating) return NULL;
            *floating=true; return candidate;
        }
        if(hwm_plane_surface_blocks(view,wid,owner,&desktop)) return NULL;
    }
#else
    bool desktop=false;
#endif
    /* The walk above usually finds the window in one WindowServer query.
     * yabai's lookup (several more, and a process-name check for external
     * borders on every call) is needed only when it did not, and not when
     * the walk reached the desktop: over empty plane every pointer move made
     * those queries for nothing (up to 11 ms). */
    if(!target && !desktop) target=window_manager_find_window_at_point(&g_window_manager,point);
    if(target && !view_find_window_node(view,target->id) && window_check_flag(target,WINDOW_FLOAT)) return NULL;
    if(!hwm_plane_window_selectable(view,target) || !hwm_plane_contains(target,point)) target=NULL;
    // Empty space keeps selection open. Use displayed geometry so a click
    // during the zoom animation selects the surface actually under the pointer.
    for(struct window_node *n=window_node_find_first_leaf(view->root);!target && n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_window_selectable(view,w)) continue;
        if(hwm_plane_contains(w,point)) { target=w; break; }
    }
    return target;
}
static struct window *hwm_plane_window_at(struct view *view,CGPoint point)
{
    return hwm_plane_surface_at(view,point,NULL);
}

// This is an explicit zoom into the window under the pointer. Unlike a
// passing pan, it can center a window further away than the magnetic radius.
static bool hwm_wheel_center(struct view *view,CGPoint pointer,HWMPlaneCamera *target)
{
    if(!view || !hwm_auto_center || target->scale!=1) return false;
    bool floating=false;
    struct window *w=hwm_plane_surface_at(view,pointer,&floating);
    if(!w || floating || !hwm_plane_rect_valid((HWMPlaneRect){w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height})) return false;
    CGRect bounds=hwm_bounds(view);
    if(CGRectIsEmpty(bounds)) return false;
    HWMPlanePoint center=hwm_plane_frame_target(view,w,bounds.size);
    target->x=round(center.x); target->y=round(center.y);
    return true;
}

#ifdef HWM_NATIVE_ZOOM
typedef struct { uint32_t wid; double started,issued; bool workspace; } HWMHoverTiming;
static HWMHoverTiming hwm_hover_timings[128];
static unsigned hwm_hover_timing_count;
static HWMPlaneHoverIntent hwm_hover_intent;
static uint32_t hwm_zoom_hover_pending,hwm_zoom_input_window;
static bool hwm_zoom_hover_from_motion;
static uint32_t hwm_zoom_anchor_wid;
static HWMFocusIntent hwm_focus_intent;
static HWMFocusScan hwm_popup_scan;
static bool hwm_popup_motion_retry;
static double hwm_zoom_hover_started;
/* Forgets the window hover was about to focus: it was on the plane the
 * pointer has just left (plane_displays.m), or the plane went out of sight. */
static void hwm_hover_reset(void)
{
    atomic_fetch_add(&window_manager_hover_epoch,1);
    hwm_focus_scan_reset(&hwm_popup_scan); hwm_popup_motion_retry=false;
    hwm_zoom_anchor_wid=0; hwm_focus_intent=(HWMFocusIntent){0};
    hwm_zoom_hover_pending=0; hwm_zoom_hover_from_motion=false;
    hwm_zoom_rest_focus_armed=false; hwm_hover_intent=(HWMPlaneHoverIntent){0};
}

static double hwm_hover_focused_at=-10; // When hover last handed focus on.
/* See hwm_focus_intent_sample. Every hover report is noted; a pointer that
 * goes quiet before settling is looked at again once it has been still. */
static bool hwm_focus_recheck_pending;
static uint64_t hwm_focus_recheck_generation;
static void hwm_hover_recheck(double delay)
{
    hwm_focus_recheck_generation=hwm_popup_scan.generation;
    if(hwm_focus_recheck_pending) return;
    hwm_focus_recheck_pending=true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("hover-settle"),HWM_NAMED_ACTION);
    });
}
static uint64_t hwm_hover_rechecks,hwm_hover_recheck_lost,hwm_hover_recheck_reached;
static bool hwm_hover_reached;
static uint64_t hwm_hover_focus_paths[5];
static void hwm_hover_focus_immediate(struct window *target,double started)
{
    if(hwm_guarded()) return;
    uint64_t section=event_section_begin();
    double now=hwm_now();
    hwm_focus_queue_clear(&hwm_nav_window,&hwm_nav_pending,&hwm_nav_automatic);
    hwm_last_input=now;hwm_focus_guard=false;hwm_focus_after_scroll=false;
    hwm_preserve_focus_window=target->id;hwm_preserve_focus_until=now+1;
    /* The application switch that follows then knows which window it is for
     * and need not ask the application over Accessibility, a synchronous
     * wait on an app that is slow to answer under load. */
    hwm_requested_focus=target->id;hwm_requested_focus_time=now;hwm_hover_focused_at=now;
    horizontal_hover_received(target);
    if(target->ref && !target->application->firefox_ax_unavailable)
        window_manager_focus_window_immediate(target->application->pid,target->id,target->ref);
    else window_manager_focus_recovered(target,false);
    // The border leads, as for keyboard navigation; focus reports follow.
    hwm_feedback_focus(NULL,target);
    hwm_hover_timings[hwm_hover_timing_count++%128]=(HWMHoverTiming){target->id,started,hwm_now(),false};
    event_section_end("hover_focus",section);
}

/* Hold automatic focus during the scan, then hit-test the current cursor
 * again. No window pointer or intended focus target crosses threads. */
static bool hwm_hover_popup_blocked(bool motion)
{
    pid_t pid=g_process_manager.front_pid;
    if(!pid) return false;
    if(popup_focus_fresh(pid)) return popup_focus_cached;
    if(hwm_focus_scan_request(&hwm_popup_scan,pid,motion)) {
        static struct popup_snapshot snapshot;
        snapshot=(struct popup_snapshot){.pid=pid};
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            popup_focus_read(&snapshot);
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,&snapshot,HWM_POPUP_READY);
        });
    }
    return true;
}

/* Set by camera motion at 100%; consumed by the first resting native frame. */
static void hwm_zoom_rest_focus(struct view *view)
{
    if(!hwm_zoom_rest_focus_armed) return;
    if(hwm_guarded()) { hwm_zoom_rest_focus_armed=false; return; }
    hwm_zoom_rest_focus_armed=false;
    if(!view || hwm_mouse_browsing() || g_window_manager.ffm_mode==FFM_DISABLED || hwm_plane_pointer_owned() ||
       g_mouse_state.window || menu_focus_suppressed()) return;
    CGPoint cursor;
    if(SLSGetCurrentCursorLocation(g_connection,&cursor)!=kCGErrorSuccess ||
       !hwm_zoom_workspace_contains(cursor)) return;
    struct window *w=hwm_plane_window_at(view,cursor);
    if(!w || !window_manager_is_window_eligible(w) || w->id==g_window_manager.focused_window_id) return;
    /* A window just chosen (clicked, navigated to, opened, handed focus on a
     * close) keeps it: the camera coming to rest after going to it is not the
     * pointer asking for whatever window it now happens to be over. */
    if(hwm_preserve_focus_window && w->id!=hwm_preserve_focus_window && hwm_now()<hwm_preserve_focus_until) return;
    // The popup scan copies the whole window list; only a focus change needs it.
    if(hwm_hover_popup_blocked(true)) return;
    hwm_zoom_hover_pending=w->id;hwm_zoom_hover_from_motion=true;hwm_zoom_hover_started=hwm_now();
}

/* Zoomed out, an application still places every menu and panel from its
 * native frame, which AppKit knows only through Accessibility: a dropdown
 * opened from a toolbar appeared far from its button, and apps that read the
 * pointer themselves (Firefox) hovered the wrong element. Keep the hovered
 * window's invisible native frame positioned so that the point under the
 * pointer is at the same place natively as on screen. The drawn window does
 * not move; a popup then opens at the pointer, full size and fully usable. */
static CGPoint hwm_zoom_anchor_point;
static void hwm_zoom_anchor_hover(struct view *view,struct window *w,CGPoint point)
{
    hwm_zoom_anchor_wid=0;
    double scale=w->strip_last_plane_scale;
    if(!hwm_zoom_workspace || !w->strip_plane_scaled || CGRectIsNull(w->strip_last_frame) || !(scale>0) || scale>.999) return;
    // Below the click threshold the press opens the window instead.
    if(scale<hwm_zoom_click_threshold) return;
    CGPoint shown=w->strip_last_frame.origin;
    CGPoint origin=CGPointMake(round(point.x-(point.x-shown.x)/scale),round(point.y-(point.y-shown.y)/scale));
    // AppKit keeps a title bar below the menu bar; ask for what it will accept.
    origin.y=fmax(origin.y,round(hwm_screen(view).origin.y));
    CGRect native=CGRectNull;
    if(SLSGetWindowBounds(g_connection,w->id,&native)!=kCGErrorSuccess) return;
    // At low zoom a pointer near a tile's far edge can put the unscaled
    // anchor on another desktop. Hover must never transfer the window.
    if(hwm_planes_overlaps_other((CGRect){origin,native.size})) return;
    // A little slack: a popup then opens within a few points of the pointer.
    if(fabs(native.origin.x-origin.x)<16 && fabs(native.origin.y-origin.y)<16) return;
    // One move in flight per window; its completion wakes the clock, and the
    // next frame aims at wherever the pointer is by then.
    if(hwm_zoom_native_busy(w->id)) { hwm_zoom_anchor_wid=w->id; hwm_zoom_anchor_point=point; return; }
    CGRect accepted=CGRectNull;
    hwm_zoom_native_position(w,origin,CGSizeZero,origin,&accepted);
}

static bool hwm_hover_intends(struct window *target,CGPoint point,double now);
static void hwm_zoom_hover_tick(void)
{
    if(hwm_mouse_browsing() || hwm_mouse_pan_active(hwm_now()) || hwm_guarded()) { hwm_zoom_anchor_wid=hwm_zoom_hover_pending=0; return; }
    if(hwm_zoom_anchor_wid && !hwm_zoom_native_busy(hwm_zoom_anchor_wid)) {
        struct window *w=window_manager_find_window(&g_window_manager,hwm_zoom_anchor_wid);
        struct view *view=hwm_view();
        hwm_zoom_anchor_wid=0;
        if(w && hwm_plane_window_selectable(view,w) && !g_mouse_state.window && !hwm_plane_pointer_owned() &&
           !menu_focus_suppressed() && !hwm_hover_popup_blocked(false)) hwm_zoom_anchor_hover(view,w,hwm_zoom_anchor_point);
    }
    if(!hwm_zoom_hover_pending)return;
    if(hwm_paused || hwm_suspended || !hwm_focus_hover_allowed(g_window_manager.ffm_mode!=FFM_DISABLED,hwm_pointer_focus,hwm_zoom_hover_from_motion) ||
       __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) {hwm_zoom_hover_pending=0;return;}
    // A menu or popup opened since the focus was asked for holds focus.
    if(menu_focus_suppressed() || hwm_hover_popup_blocked(hwm_zoom_hover_from_motion)) {hwm_zoom_hover_pending=0;return;}
    struct window *w=window_manager_find_window(&g_window_manager,hwm_zoom_hover_pending);
    if(!hwm_plane_window_selectable(hwm_view(),w)) {hwm_zoom_hover_pending=0;return;}
    CGPoint cursor;
    bool cursor_valid=SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess;
    bool inside=cursor_valid && hwm_zoom_workspace_contains(cursor);
    struct window *under_pointer=inside ? hwm_plane_window_at(hwm_view(),cursor) : NULL;
    if((hwm_zoom_hover_from_motion && hwm_preserve_focus_window && w->id!=hwm_preserve_focus_window && hwm_now()<hwm_preserve_focus_until) ||
       !hwm_focus_pending_matches(w->id,under_pointer ? under_pointer->id : 0,cursor_valid,inside)) {
        hwm_zoom_hover_pending=0; return;
    }
    // At 100% wait for the native frame to land; a zoomed-out window is
    // always presented through its transform and can take focus at once.
    if(hwm_plane_scale==1 && w->strip_plane_scaled && !hwm_zoom_keep_projection(w->strip_last_frame,hwm_screen(hwm_view())))return;
    /* A pending focus (a window landing, or the camera coming to rest under
     * the pointer) waits like hover does while the pointer is still moving fast. */
    double now=hwm_now();
    if(!hwm_zoom_hover_from_motion && w->id!=g_window_manager.focused_window_id && !hwm_hover_intends(w,cursor,now)) return;
    if(w->id!=g_window_manager.focused_window_id && hwm_focus_intent_speed(&hwm_focus_intent,now)>HWM_FOCUS_SETTLE_SPEED) { hwm_hover_recheck(HWM_FOCUS_SETTLE+.004); return; }
    double wait=hwm_hover_focused_at+HWM_FOCUS_INTERVAL-now;
    if(w->id!=g_window_manager.focused_window_id && wait>0) { hwm_hover_recheck(wait+.002); hwm_wake(); return; }
    if(w->id!=g_window_manager.focused_window_id) { ++hwm_hover_focus_paths[0]; hwm_hover_focus_immediate(w,hwm_zoom_hover_started); }
    hwm_zoom_hover_pending=0;
}

static bool hwm_hover_intends(struct window *target,CGPoint point,double now)
{
    hwm_hover_reached=true;
    bool entered=hwm_focus_intent.window!=target->id;
    bool settled=hwm_focus_intent_sample(&hwm_focus_intent,target->id,point.x,point.y,now);
    // First sparse sample after a rest can look stationary over a window
    // the pointer is just passing through. Require a confirming sample.
    if((entered && target->id!=g_window_manager.focused_window_id) || !settled) { hwm_hover_recheck(HWM_FOCUS_SETTLE+.004); return false; }
    double wait=hwm_hover_focused_at+HWM_FOCUS_INTERVAL-now;
    if(target->id!=g_window_manager.focused_window_id && wait>0) { hwm_hover_recheck(wait+.002); return false; }
    return true;
}
static bool horizontal_native_hover(CGPoint point,uint64_t timestamp);
static void hwm_hover_settle(void)
{
    hwm_focus_recheck_pending=false; ++hwm_hover_rechecks;
    if(hwm_focus_recheck_generation!=hwm_popup_scan.generation) return;
    if(hwm_popup_motion_retry) {
        hwm_popup_motion_retry=false;
        struct view *view=hwm_view();
        if(hwm_ready && !hwm_paused && !hwm_suspended && !hwm_overview_active && !hwm_guarded() &&
           view && !hwm_camera_animating && !view->strip_scrolling && !hwm_plane_y_scrolling) {
            hwm_zoom_rest_focus_armed=true;
            hwm_zoom_rest_focus(view);
            if(hwm_zoom_hover_pending) hwm_wake();
        }
    }
    CGPoint cursor; hwm_hover_reached=false;
    if(SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess) horizontal_native_hover(cursor,0);
    if(hwm_hover_reached) ++hwm_hover_recheck_reached; else ++hwm_hover_recheck_lost;
}
static void hwm_hover_popup_ready(struct popup_snapshot *snapshot)
{
    bool slow=(double)(read_os_timer()-snapshot->started)/read_os_freq()>.075;
    HWMFocusScanResult result=hwm_focus_scan_complete(&hwm_popup_scan,g_process_manager.front_pid,slow);
    if(!hwm_ready || hwm_paused || hwm_suspended || hwm_overview_active || hwm_guarded()) return;
    // Never publish an invalidated or slow scan. Retry only interest that
    // arrived after the most recent reset and still belongs to the front app.
    if(result.retry) {
        hwm_popup_motion_retry |= result.motion;
        hwm_hover_recheck(.025);
        return;
    }
    if(!result.accept) return;
    popup_focus_publish(snapshot);
    if(snapshot->pid!=g_process_manager.front_pid || popup_focus_cached || hwm_plane_pointer_owned() ||
       g_mouse_state.window || __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) return;
    if(result.motion) {
        struct view *view=hwm_view();
        if(!view || hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling) return;
        hwm_zoom_rest_focus_armed=true;
        hwm_zoom_rest_focus(view);
        if(hwm_zoom_hover_pending) hwm_wake();
    }
    else {
        CGPoint cursor;
        if(SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess) horizontal_native_hover(cursor,0);
    }
}
static bool horizontal_native_hover(CGPoint point,uint64_t timestamp)
{
    /* Locked or asleep: nothing to focus. Declining here handed the move to
     * yabai's own focus-follows-mouse, which scans every window and sleeps
     * 40 ms, just as WindowServer is busiest waking (stalls of 500 ms). */
    if(hwm_suspended) return true;
    if(hwm_guarded()) { hwm_hover_reset(); return true; }
    if(hwm_plane_scale<.45 && timestamp) hwm_wake();
    if(!hwm_ready || hwm_paused || hwm_overview_active) return false;
    /* With several displays the plane under the pointer takes over first;
     * the window focused below is then one of its own. */
    hwm_planes_follow(point,false);
    /* Native fullscreen covers the plane under the pointer. Its windows are
     * not on screen, but their recorded frames still are: hit-testing those
     * focused a window on the plane's desktop, and macOS left fullscreen to
     * show it. The fullscreen application keeps the pointer. */
    // Browsing with a mouse is a preview until a window is clicked.
    if(atomic_load(&hwm_plane_hidden) || hwm_mouse_browsing()) { hwm_hover_reset(); return true; }
    if(g_window_manager.ffm_mode==FFM_DISABLED || mission_control_is_active() ||
       g_process_manager.front_pid==getpid() ||
       hwm_plane_pointer_owned() || hwm_plane_select_click || hwm_mouse_pan_active(hwm_now()) || g_mouse_state.window ||
       __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) ||
       !hwm_zoom_workspace_contains(point)) { atomic_fetch_add(&window_manager_hover_epoch,1);hwm_zoom_hover_pending=0;hwm_hover_intent=(HWMPlaneHoverIntent){0};return true; }
    struct view *view=hwm_view();if(!view)return false;
    double now=hwm_now();
    /* Moving: nothing is focused until the camera rests (see below), so the
     * window under the pointer is not looked up either. Windows sliding under
     * a still pointer report hovers every frame of a glide, and each lookup
     * and popup scan is WindowServer round trips on the frame thread. */
    if(hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling || (hwm_plane_scale<1 && now-hwm_zoom_pinch_time<.15)) {
        hwm_zoom_hover_pending=0;hwm_hover_intent=(HWMPlaneHoverIntent){0};hwm_zoom_rest_focus_armed=true;return true;
    }
    // Display following above remains active, but ordinary pointer movement
    // must not focus or steer the camera in after-scroll mode.
    if(!hwm_focus_hover_allowed(true,hwm_pointer_focus,false)) {
        if(!hwm_zoom_hover_from_motion) hwm_zoom_hover_pending=0;
        hwm_hover_intent=(HWMPlaneHoverIntent){0};
        return true;
    }
    bool floating=false;
    uint64_t section=event_section_begin();
    struct window *target=NULL;
#ifdef HORIZONTAL_WM_H
    // Reuse only a recently verified interior hit on the already focused
    // window. A cached hit can never focus a different app or handle a click.
    static struct { uint64_t epoch,sid; uint32_t id; CGPoint point; CGRect rect; double when; } hit;
    if(timestamp && hwm_plane_scale==1 && hit.id && hit.id==g_window_manager.focused_window_id &&
       hit.epoch==hwm_hover_geometry_epoch && hit.sid==view->sid && now-hit.when<.035 &&
       fabs(hit.point.x-point.x)<14 && fabs(hit.point.y-point.y)<14 && CGRectContainsPoint(hit.rect,point)) {
        struct window *candidate=hwm_tile(hit.id);
        if(hwm_plane_window_selectable(view,candidate) && CGRectEqualToRect(hit.rect,CGRectInset(candidate->strip_last_frame,6,6)))
            target=candidate;
    }
    if(!target) {
        target=hwm_plane_surface_at(view,point,&floating);
        hit.id=0;
        if(target && !floating && hwm_plane_scale==1 && target->id==g_window_manager.focused_window_id)
            hit=(__typeof__(hit)){hwm_hover_geometry_epoch,view->sid,target->id,point,CGRectInset(target->strip_last_frame,6,6),now};
    }
#else
    target=hwm_plane_surface_at(view,point,&floating);
#endif
    event_section_end("hover_surface_at",section);
    /* An open menu or popup holds focus. Over the window that already has it
     * at 100% nothing can change, so the popup scan (a copy of the whole
     * window list) is skipped for every move that stays there. Zoomed out it
     * still runs: anchoring moves that window's native frame, and with it any
     * popup the window has open. */
    bool consequential=target && (target->id!=g_window_manager.focused_window_id || hwm_plane_scale<1);
    if(!target || !window_manager_is_window_eligible(target) ||
       (consequential && (menu_focus_suppressed() || hwm_hover_popup_blocked(false)))) { atomic_fetch_add(&window_manager_hover_epoch,1);hwm_zoom_hover_pending=0;hwm_hover_intent=(HWMPlaneHoverIntent){0};return true; }
    double started=timestamp ? timestamp/1e9 : now;
    if(started>now || now-started>2)started=now;
    // Hover never steers the camera. Moving windows pass under a stationary
    // pointer and WindowServer reports that as motion; stopping or
    // re-rendering the plane from here made pans halt part-way, drew some
    // windows a frame apart from the rest, and fed back into more hovers.
    // Nor does it change focus mid-motion: windows sliding under a still
    // pointer would each take focus in turn. hwm_zoom_rest_focus focuses the
    // window under the pointer once the camera stops.
    bool moving=hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling ||
                (hwm_plane_scale<1 && now-hwm_zoom_pinch_time<.15);
    if(moving) { hwm_zoom_hover_pending=0;hwm_hover_intent=(HWMPlaneHoverIntent){0};hwm_zoom_rest_focus_armed=true;return true; }
    bool intends=hwm_hover_intends(target,point,now);
    // A floating window is not on the plane: it is focused where it is drawn.
    if(floating) {
        hwm_zoom_hover_pending=0;hwm_hover_intent=(HWMPlaneHoverIntent){0};
        if(intends && target->id!=g_window_manager.focused_window_id && !(target->id==hwm_preserve_focus_window && now-hwm_hover_time<.025))
            { ++hwm_hover_focus_paths[1]; hwm_hover_focus_immediate(target,started); }
        return true;
    }
    if(hwm_plane_scale<1) hwm_zoom_anchor_hover(view,target,point);
    // A clipped titlebar can never reach its projected native origin. It
    // must still accept focus immediately, without waiting forever for AX.
    bool locked=hwm_plane_scale==1 && target->strip_plane_scaled &&
                hwm_zoom_keep_projection(target->strip_last_frame,hwm_screen(view));
    if(locked &&
       target->id!=g_window_manager.focused_window_id && intends &&
       !(target->id==hwm_preserve_focus_window && now-hwm_hover_time<.025)) { ++hwm_hover_focus_paths[2]; hwm_hover_focus_immediate(target,started); }
    // A window still being aligned natively is focused once it lands.
    if(hwm_plane_scale==1 && target->strip_plane_scaled && !locked) {
        if(hwm_zoom_hover_pending!=target->id)hwm_zoom_hover_started=started;
        hwm_zoom_hover_pending=target->id;hwm_zoom_hover_from_motion=false;hwm_wake();
    } else hwm_zoom_hover_pending=0;
    // Hover never changes zoom. Zoomed out, the hovered window takes focus
    // (and the border) at once, exactly as a native window does at 100%.
    if((hwm_plane_scale<1 || !target->strip_plane_scaled) && intends &&
       target->id!=g_window_manager.focused_window_id &&
       !(target->id==hwm_preserve_focus_window && now-hwm_hover_time<.025)) { ++hwm_hover_focus_paths[3]; hwm_hover_focus_immediate(target,started); }
    CGRect frame=target->strip_last_frame,bounds=hwm_bounds(view);
    frame.size.width*=target->strip_last_plane_scale;frame.size.height*=target->strip_last_plane_scale;
    bool center=hwm_plane_hover_intent(&hwm_hover_intent,target->id,
        (HWMPlanePoint){point.x,point.y},(HWMPlaneRect){frame.origin.x,frame.origin.y,frame.size.width,frame.size.height},
        (HWMPlaneRect){bounds.origin.x,bounds.origin.y,bounds.size.width,bounds.size.height},now);
    if(center && hwm_magnetic_centering && !hwm_middle_protects_camera(now) && !hwm_camera_animating && hwm_motion_scale>0) {
        HWMPlaneRect r=hwm_plane_frame_rect(view,target);
        double x=r.x+r.width*.5-bounds.size.width/(2*hwm_plane_scale);
        double y=r.y-fmax(0,(bounds.size.height/hwm_plane_scale-r.height)*.5);
        hwm_preserve_focus_window=target->id;hwm_preserve_focus_until=now+1;
        hwm_plane_transition_to(view,x,y,hwm_plane_scale,true);
    }
    return true;
}
#endif

static void hwm_plane_choose_window(struct view *view,struct window *target)
{
    if(!hwm_plane_window_selectable(view,target)) return;
#ifdef HWM_NATIVE_ZOOM
    hwm_zoom_cancel_native();
#endif
    hwm_click_selection(target->id,hwm_now());
    hwm_plane_selecting=false; atomic_store(&hwm_workspace_browsing,false); hwm_menu_status(); hwm_hold_focus();
    CGRect bounds=hwm_bounds(view);
    hwm_focus_queue_enqueue(&hwm_nav_window,&hwm_nav_pending,&hwm_nav_automatic,target->id,false); hwm_nav_time=hwm_now();
    hwm_last_input=hwm_now(); hwm_preserve_focus_window=target->id; hwm_preserve_focus_until=hwm_now()+1;
    hwm_feedback_focus(NULL,target);
    HWMPlanePoint p=hwm_plane_frame_target(view,target,bounds.size);
    hwm_plane_transition_to(view,p.x,p.y,1,true);
}
static void __attribute__((unused)) hwm_plane_choose_at(CGPoint point)
{
    struct view *view=hwm_view();
    if(hwm_plane_selecting) hwm_plane_choose_window(view,hwm_plane_window_at(view,point));
}
/* A three-finger pan has lifted. A moving release carries on briefly with
 * its own velocity, decaying exponentially (the critically damped camera
 * spring with matching initial velocity). At 100%, when the view would come
 * to rest near some window's centered view, the camera finishes centering
 * it instead. World geometry decides, not the pointer: the intent is the
 * view itself, and nothing here reads or reacts to hover. */
static bool hwm_plane_pan_release(struct view *view,HWMPlaneCamera start,HWMPlanePoint velocity)
{
    if(!view || hwm_plane_selecting || hwm_drag_window || hwm_edge_window) return false;
    double now=hwm_now();
    CGRect bounds=hwm_bounds(view);
    HWMPlaneCamera camera={hwm_offset(view,now),hwm_plane_camera_y(now),hwm_plane_scale};
    double omega=hwm_scroll_omega/fmax(.15,hwm_motion_scale);
    bool carries=hwm_pan_momentum && hwm_motion_scale>0;
    bool glide=carries && hypot(velocity.x,velocity.y)*camera.scale>=250;
    HWMPlanePoint fingers=velocity;
    if(!glide) velocity=(HWMPlanePoint){0,0};
    HWMPlaneCamera landing={camera.x+velocity.x/omega,camera.y+velocity.y/omega,camera.scale};
    bool actual=fabs(camera.scale-1)<=.001;
    if(actual) { landing.x=round(landing.x); landing.y=round(landing.y); }
    HWMPlanePoint target={landing.x,landing.y};
    bool centered=false;
    if(hwm_auto_center && actual) {
        HWMPlanePoint targets[64]; size_t count=0;
        for(struct window_node *n=window_node_find_first_leaf(view->root);n && count<64;n=window_node_find_next_leaf(n))
            for(int i=0;i<n->window_count && count<64;i++) {
                struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
                if(!hwm_plane_window_selectable(view,w)) continue;
                HWMPlaneRect r=hwm_plane_frame_rect(view,w);
                if(hwm_plane_center_camera(r,bounds.size.width,bounds.size.height,&targets[count])) ++count;
            }
        long chosen=hwm_plane_auto_center(start,landing,targets,count,hwm_auto_center_radius);
        if(chosen>=0) { target=targets[chosen]; centered=true; }
    }
    // Otherwise a glide carrying the plane down finishes revealing the title
    // bar it would leave tucked under the menu bar. Never a stopped pan.
    bool revealed=false;
    if(hwm_auto_center && actual && !centered && glide) {
        HWMPlaneRect rects[64]; size_t count=0;
        for(struct window_node *n=window_node_find_first_leaf(view->root);n && count<64;n=window_node_find_next_leaf(n))
            for(int i=0;i<n->window_count && count<64;i++) {
                struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
                if(hwm_plane_window_selectable(view,w)) rects[count++]=(HWMPlaneRect){w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
            }
        HWMPlaneCamera title;
        double clear=fmax(0,bounds.origin.y-hwm_screen(view).origin.y);
        if(hwm_plane_title_reveal(landing,velocity.y,rects,count,bounds.size.width,bounds.size.height,clear,hwm_auto_center_radius,&title)>=0) {
            target=(HWMPlanePoint){title.x,title.y}; revealed=true;
        }
    }
    if(!centered && !revealed && !glide) return false;
    /* A slow pan into center hands its own speed to the centering spring
     * rather than stopping dead and starting again from rest. */
    if(centered && carries) velocity=fingers;
    /* The camera's spring is critically damped: started at distance d from
     * its target with speed v toward it, it passes the target and comes back
     * whenever v exceeds omega*d. A flick that lands short of a window it
     * centres on overshot by up to 95 points. Only speed toward the target
     * is kept, and no more than that; a plain glide (target exactly v/omega
     * ahead) is unchanged. */
    double *speeds[2]={&velocity.x,&velocity.y},gaps[2]={target.x-camera.x,target.y-camera.y};
    for(int axis=0;axis<2;axis++) {
        double v=*speeds[axis],d=gaps[axis];
        *speeds[axis]=v*d<=0 ? 0 : copysign(fmin(fabs(v),omega*fabs(d)),v);
    }
    hwm_hold_focus();
    // hwm_plane_set_camera's springs keep these as their initial velocities.
    hwm_scroll_current_velocity=velocity.x; hwm_plane_y_current_velocity=velocity.y;
    hwm_plane_set_camera(view,target.x,target.y,true);
    return true;
}
/* Settle the camera after a pan without activating a window or posting any
 * input. Empty canvas stays where the user left it. */
static void hwm_plane_magnet_at(struct view *view,CGPoint point,HWMPlaneCamera start)
{
    if(!view || !hwm_magnetic_centering || hwm_plane_selecting || hwm_drag_window || hwm_edge_window) return;
    struct window *target=window_manager_find_window_at_point(&g_window_manager,point);
    if(!hwm_plane_window_selectable(view,target)) return;
    CGRect bounds=hwm_bounds(view);
    HWMPlaneCamera camera={hwm_offset(view,hwm_now()),hwm_plane_camera_y(hwm_now()),hwm_plane_scale};
    HWMPlaneRect r=hwm_plane_frame_rect(view,target);
    HWMPlanePoint centered={r.x+r.width*.5-bounds.size.width/(2*hwm_plane_scale),
                            r.y+r.height*.5-bounds.size.height/(2*hwm_plane_scale)};
    HWMPlaneCamera next=hwm_plane_magnetic_camera(start,camera,centered);
    if(next.x==camera.x && next.y==camera.y) return;
    hwm_hold_focus();
    hwm_plane_transition_to(view,next.x,next.y,next.scale,true);
}
