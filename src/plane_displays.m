/* One plane per display (see plane_displays.h).
 *
 * Every display's desktop is a plane of its own. Only one is live at a time:
 * the camera globals (hwm_plane_y, hwm_plane_scale and the rest) and
 * hwm_space belong to it, and the frame clock draws only its windows. The
 * other planes rest as they were last drawn; their cameras are kept in
 * hwm_planes. The plane under the pointer becomes live as soon as nothing
 * is in progress on the one that is (no drag, gesture, glide or zoom), so
 * gestures, shortcuts, hover and new windows always act on the plane being
 * looked at. A window dragged onto another display joins that display's
 * plane where it is let go.
 *
 * With a single display, or with Spaces spanning displays, there is one
 * plane and none of this does anything. */

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
static bool hwm_planes_pointer_hidden; // The pointer is over a display showing native fullscreen.
static double hwm_planes_waiting_since=-1; // The pointer has been over another plane, waiting for this one to rest.
static HWMPlaneRect hwm_planes_hidden_on; // The fullscreen display the pointer was last found over...
static double hwm_planes_hidden_checked=-10; // ...and when; a Space change asks again at once.
static void hwm_hover_reset(void);
static bool hwm_planes_hidden_now(void);
static void hwm_underlap_release_all(void);
static bool hwm_planes_follow_cursor(bool force);

static HWMDisplayPlane *hwm_planes_live(void)
{
    int i=hwm_display_planes_for_space(&hwm_planes,hwm_space);
    return i>=0 ? &hwm_planes.plane[i] : NULL;
}

/* The active camera and its input settings change together. Read the snapshot
 * only when switching displays, loading settings or changing topology. */
static void hwm_display_preferences(void)
{
    HWMDisplayPlane *plane=hwm_planes_live();
    NSString *uuid=plane && plane->uuid[0] ? [NSString stringWithUTF8String:plane->uuid] : nil;
    TanaConfigSnapshot *config=[hwm_config copySnapshot];
    hwm_wheel_gain=tana_display_number(config,uuid,@"wheelGain",1);
    hwm_swipe_gain=tana_display_number(config,uuid,@"swipeGain",1.15);
    hwm_pinch_gain=tana_display_number(config,uuid,@"pinchGain",1.35);
    hwm_edge_pan_delay=tana_display_number(config,uuid,@"edgePanDelay",HWM_EDGE_PAN_DELAY);
    hwm_edge_pan_sensitivity=tana_display_number(config,uuid,@"edgePanSensitivity",1);
    [config release];
}
static bool hwm_planes_is_plane_space(uint64_t sid)
{
    return sid && (sid==hwm_space || hwm_display_planes_for_space(&hwm_planes,sid)>=0);
}
static HWMPlaneRect hwm_planes_rect(CGRect r) { return (HWMPlaneRect){r.origin.x,r.origin.y,r.size.width,r.size.height}; }

/* The camera a view's windows are drawn with: the live globals for the live
 * plane, the kept camera for any other. x is always the view's own. */
static HWMPlaneCamera hwm_view_camera(struct view *view,double now)
{
    if(!view) return (HWMPlaneCamera){0,0,1};
    if(hwm_view_live(view)) return (HWMPlaneCamera){view->strip_offset,hwm_plane_camera_y(now),hwm_plane_scale};
    int i=hwm_display_planes_for_space(&hwm_planes,view->sid);
    if(i<0 || !hwm_planes.plane[i].kept) return (HWMPlaneCamera){view->strip_offset,0,1};
    return (HWMPlaneCamera){view->strip_offset,hwm_planes.plane[i].camera.y,hwm_plane_zoom_clamp(hwm_planes.plane[i].camera.scale)};
}

/* The display a view's plane is on, or 0. */
static uint32_t hwm_planes_display_of(uint64_t sid)
{
    int i=hwm_display_planes_for_space(&hwm_planes,sid);
    return i>=0 ? hwm_planes.plane[i].display : 0;
}

static bool hwm_planes_overlaps_other(CGRect frame)
{
    return hwm_planes.display_count>1 &&
           hwm_display_overlaps_other(&hwm_planes,atomic_load(&hwm_live_display),hwm_planes_rect(frame));
}

/* Whether a frame drawn on the live plane lies mostly on another display.
 * macOS gives a window to the display holding most of it, so the live plane
 * never puts a native frame there: such a window is drawn by its transform
 * alone (see hwm_zoom_render_native and hwm_render). */
static bool hwm_planes_spills(CGRect frame)
{
    if(hwm_planes.display_count<2 || CGRectIsNull(frame)) return false;
    HWMDisplayPlane *live=hwm_planes_live();
    if(!live) return false;
    return hwm_display_planes_elsewhere(&hwm_planes,live->frame,(HWMPlanePoint){CGRectGetMidX(frame),CGRectGetMidY(frame)});
}

/* The live plane's whole display, for the drag's edge pan (see
 * hwm_plane_edge_pan_on): empty with one display, where no edge leads on. */
static HWMPlaneRect hwm_planes_live_display(void)
{
    HWMDisplayPlane *live=hwm_planes.display_count>1 ? hwm_planes_live() : NULL;
    return live ? live->frame : (HWMPlaneRect){0,0,0,0};
}

/* Whether the pointer is over another plane's display during a drag: the
 * window is being carried there, so the live plane neither docks nor tiles
 * it against its own windows. */
static bool hwm_planes_drag_elsewhere(CGPoint point)
{
    if(hwm_planes.count<2) return false;
    int at=hwm_display_planes_at(&hwm_planes,(HWMPlanePoint){point.x,point.y});
    return at>=0 && hwm_planes.plane[at].space!=hwm_space;
}

static int hwm_planes_read(HWMDisplayNow *out)
{
    int count=0;
    uint32_t *list=display_manager_active_display_list(&count);
    if(!list || count<=0) return 0;
    int n=0;
    for(int i=0;i<count && n<HWM_DISPLAY_PLANES;i++) {
        uint32_t did=list[i];
        HWMDisplayNow d={.display=did,.space=display_space_id(did),.frame=hwm_planes_rect(CGDisplayBounds(did))};
        // Sample on display changes, never on the border or drag hot path.
        CGDisplayModeRef mode=CGDisplayCopyDisplayMode(did);
        if(mode) {
            size_t width=CGDisplayModeGetWidth(mode);
            if(width) d.backing_scale=fmax(1,(double)CGDisplayModeGetPixelWidth(mode)/width);
            CGDisplayModeRelease(mode);
        }
        d.user=d.space && space_is_user(d.space);
        int spaces=0; uint64_t *sids=display_space_list(did,&spaces);
        for(int j=0;sids && j<spaces && d.space_count<HWM_DISPLAY_SPACES;j++) if(space_is_user(sids[j])) d.spaces[d.space_count++]=sids[j];
        // A partially configured screen is still connected. Dropping only
        // that entry would turn a transient mode change into a disconnect.
        if(!(d.frame.width>0) || !(d.frame.height>0)) return 0;
        out[n++]=d;
    }
    return n;
}

#endif
#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Save the last drawn camera during motion; targets may be far ahead when a
 * display is unplugged, and restoring them later would make its tiles jump. */
static void hwm_planes_save_live(void)
{
    HWMDisplayPlane *p=hwm_planes_live();
    struct view *view=hwm_view();
    if(!p || !view) return;
    bool moving=view->strip_scrolling || hwm_plane_y_scrolling || hwm_camera_animating ||
                (hwm_middle_draw_space && hwm_middle_draw_space==hwm_space);
    p->camera=moving ? (HWMPlaneCamera){hwm_rendered_offset,hwm_rendered_camera_y,hwm_rendered_plane_scale} :
                       (HWMPlaneCamera){view->strip_target_offset,hwm_plane_y_target,hwm_plane_scale};
    p->fit=hwm_plane_fit_active; p->workspace=hwm_zoom_workspace; p->kept=true;
}

/* Makes plane `index` live: its Space becomes hwm_space and its kept camera
 * the live one. The plane that was live is left exactly as drawn. */
static void hwm_planes_load(int index)
{
    if(index<0 || index>=hwm_planes.count) return;
    HWMDisplayPlane *p=&hwm_planes.plane[index];
    hwm_space=p->space;
    hwm_display_preferences();
    struct view *view=hwm_view();
    double y=p->kept ? p->camera.y : 0, scale=p->kept ? hwm_plane_zoom_clamp(p->camera.scale) : 1;
    if(!isfinite(y)) y=0;
    hwm_camera_animating=false; hwm_camera_wheel=false; hwm_camera_rate=0;
    hwm_middle_draw_space=0;
    hwm_wheel_landing=(HWMWheelLanding){0}; hwm_wheel_project_until=0;
    hwm_plane_y=hwm_plane_y_from=hwm_plane_y_target=y;
    hwm_plane_y_scrolling=false; hwm_plane_y_initial_velocity=hwm_plane_y_current_velocity=0;
    hwm_plane_scale=scale;
    hwm_plane_fit_active=p->kept ? p->fit : false;
    hwm_zoom_workspace=p->kept ? p->workspace && scale<1 : false;
    if(view) {
        // The kept x is authoritative: a plane moved to a new desktop has a new view.
        if(p->kept && isfinite(p->camera.x)) view->strip_offset=p->camera.x;
        view->strip_scrolling=false; view->strip_target_offset=view->strip_from_offset=view->strip_offset;
    }
    hwm_scroll_initial_velocity=hwm_scroll_current_velocity=0;
    hwm_rubber=0; hwm_settle_pending=false; hwm_scroll_pan_held=false; hwm_scroll_pan_until=0; hwm_zoom_detent_armed=false;
    hwm_zoom_rest_focus_armed=false; hwm_focus_after_scroll=false;
    hwm_rendered_offset=view ? view->strip_offset : 0; hwm_rendered_camera_y=y; hwm_rendered_plane_scale=scale;
    // Every cache of the live display's geometry is the other display's now.
    atomic_store(&hwm_live_display,hwm_planes.display_count>1 ? p->display : 0);
    hwm_screen_stamp=hwm_space_visible_stamp=hwm_underlap_bar_stamp=-10;
    atomic_fetch_add(&hwm_workspace_frame_epoch,1);
    hwm_hover_reset();
    if(view && view->layout==VIEW_STRIP) {
        hwm_place_unplaced(view);
        hwm_layout(view,false);
    }
    dispatch_async(dispatch_get_main_queue(),^{ if(hwm_ready) hwm_ca_rebind(); });
    hwm_state_pending=true;
    hwm_wake();
}
#endif

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Switches to plane `index`. The plane left behind keeps its windows where
 * they are; its menu bar goes back to macOS (the glass belongs to the live
 * display), and its windows give back their document tag. */
static void hwm_planes_activate(int index)
{
    if(index<0 || index>=hwm_planes.count || hwm_planes.plane[index].space==hwm_space) return;
    hwm_planes_save_live();
    hwm_underlap_release_all();
    uint64_t from=hwm_space;
    hwm_planes_load(index);
    hwm_planes_waiting_since=-1;
    // Its desktop may be covered by fullscreen where the last one's was not, or the reverse.
    if(hwm_planes_hidden_now()!=atomic_load(&hwm_plane_hidden)) hwm_fullscreen_space_changed();
    debug("tana2d: plane %llu (display %u) is live, was %llu\n",(unsigned long long)hwm_space,hwm_planes.plane[index].display,(unsigned long long)from);
    hwm_menu_status();
}

#endif

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Nothing is in progress on the live plane that switching would cut short.
 * `force` lets a camera still gliding or settling stop where it is. */
static bool hwm_planes_can_switch(bool force,bool starting_middle)
{
    if(!hwm_ready || hwm_paused || hwm_suspended || hwm_overview_active || mission_control_is_active()) return false;
    if(!starting_middle && (atomic_load(&hwm_middle_state) || atomic_load(&hwm_middle_batches))) return false;
    if(hwm_scroll_pan_active(hwm_now()) || (hwm_middle_draw_space && hwm_middle_draw_space==hwm_space) ||
       hwm_window_pointer_owned() || g_mouse_state.window) return false;
    if(__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) || hwm_plane_gesture.active || hwm_pinch_raw_valid) return false;
    if(hwm_plane_selecting || atomic_load(&hwm_workspace_browsing)) return false;
    if(CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft)) return false;
    struct view *view=hwm_view();
    if(!force && view && (hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling || hwm_zoom_landing)) return false;
    return true;
}
static bool hwm_planes_switchable(bool force) { return hwm_planes_can_switch(force,false); }
/* The live camera stops where it is, so the plane is kept as last drawn:
 * a transition is sampled now, a glide or settle stops at the last frame. */
static void hwm_planes_freeze_live(void)
{
    struct view *view=hwm_view();
    if(!view) return;
    if(hwm_camera_animating) {
        // Freeze the complete camera that was drawn, rather than sampling a
        // newer animation position that has not reached the display.
        hwm_camera_animating=false; hwm_camera_rate=0;
        view->strip_offset=view->strip_target_offset=view->strip_from_offset=hwm_rendered_offset;
        hwm_plane_y=hwm_plane_y_target=hwm_plane_y_from=hwm_rendered_camera_y;
        hwm_plane_scale=hwm_rendered_plane_scale;
    }
    if(view->strip_scrolling) {
        view->strip_scrolling=false; view->strip_offset=view->strip_target_offset=hwm_rendered_offset;
        hwm_scroll_current_velocity=0;
    }
    if(hwm_plane_y_scrolling) {
        hwm_plane_y_scrolling=false; hwm_plane_y=hwm_plane_y_target=hwm_rendered_camera_y;
        hwm_plane_y_initial_velocity=hwm_plane_y_current_velocity=0;
    }
}
/* Use the event's display even if hover has not caught up. A middle press
 * may start its own pan there. It cannot interrupt someone else's drag. */
static struct view *hwm_planes_direct_view(CGPoint point,bool starting_middle)
{
    if(hwm_planes.display_count<2) return hwm_view();
    int at=hwm_display_planes_at(&hwm_planes,(HWMPlanePoint){point.x,point.y});
    if(at<0) return NULL;
    HWMDisplayPlane *p=&hwm_planes.plane[at];
    if(p->space!=hwm_space) {
        if(!p->visible || !hwm_planes_can_switch(true,starting_middle) || !space_is_visible(p->space)) return NULL;
        hwm_planes_freeze_live();
        hwm_planes_activate(at);
    }
    return hwm_view();
}

static bool hwm_planes_make_live(struct view *view)
{
    if(!view || hwm_view_live(view)) return view!=NULL;
    int index=hwm_display_planes_for_space(&hwm_planes,view->sid);
    if(index<0 || hwm_drag_window || hwm_resize_owned || hwm_scroll_pan_active(hwm_now()) ||
       atomic_load(&hwm_middle_state) || atomic_load(&hwm_middle_batches) ||
       (hwm_middle_draw_space && hwm_middle_draw_space==hwm_space) ||
       hwm_plane_gesture.active || hwm_pinch_raw_valid || __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) return false;
    hwm_planes_freeze_live();
    hwm_planes_activate(index);
    return hwm_view_live(view);
}
#endif

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Planes not drawn since Tana2D started. Only the live plane is drawn, so
 * every other display used to show its windows where quitting had left them
 * (macOS's own frames) until the pointer got there, when they all jumped
 * onto the plane. At startup each plane is made live in turn and drawn once
 * at rest; then the plane under the pointer takes over. The pointer does not
 * switch planes meanwhile, and two seconds end it whatever happens. */
static uint64_t hwm_planes_unpainted[HWM_DISPLAY_PLANES];
static int hwm_planes_unpainted_count;
static double hwm_planes_paint_until; // 0 when not painting.

static void hwm_planes_paint_begin(void)
{
    hwm_planes_unpainted_count=0; hwm_planes_paint_until=0;
    if(hwm_planes.count<2) return;
    for(int i=0;i<hwm_planes.count;i++)
        if(hwm_planes.plane[i].space!=hwm_space) hwm_planes_unpainted[hwm_planes_unpainted_count++]=hwm_planes.plane[i].space;
    if(hwm_planes_unpainted_count) hwm_planes_paint_until=hwm_now()+2;
}
static bool hwm_planes_painting(void)
{
    if(hwm_planes_paint_until && hwm_now()>=hwm_planes_paint_until) { hwm_planes_paint_until=0; hwm_planes_unpainted_count=0; }
    return hwm_planes_paint_until!=0;
}

/* After each frame while painting: once the live plane's windows are all
 * placed (`pending` is the renderer's own answer) and nothing is in hand, the
 * next plane is made live, to be drawn on the next frame. After the last one,
 * the plane under the pointer. */
static void hwm_planes_paint_step(bool pending,double now)
{
    if(!hwm_planes_paint_until) return;
    if(now<hwm_planes_paint_until && (pending || !hwm_planes_switchable(false))) return;
    while(now<hwm_planes_paint_until && hwm_planes_unpainted_count) {
        int index=hwm_display_planes_for_space(&hwm_planes,hwm_planes_unpainted[--hwm_planes_unpainted_count]);
        if(index<0 || !space_is_visible(hwm_planes.plane[index].space)) continue; // Gone, or under native fullscreen.
        hwm_planes_activate(index);
        return;
    }
    hwm_planes_paint_until=0; hwm_planes_unpainted_count=0;
    hwm_planes_follow_cursor(true);
}

/* Recomputes whether the plane under the input is out of sight: the live
 * plane's desktop is covered by native fullscreen, or the pointer is over a
 * display that shows native fullscreen. Gestures, clicks and hover then
 * belong to macOS and that application. */
static bool hwm_planes_hidden_now(void)
{
    return (hwm_space && !space_is_visible(hwm_space)) || hwm_planes_pointer_hidden;
}

/* The plane under `point` becomes live when it can. Returns true when the
 * live plane changed. Cheap while the pointer stays on the live display. */
static bool hwm_planes_follow(CGPoint point,bool force)
{
    if(!hwm_ready || hwm_planes.display_count<2) {
        if(hwm_planes_pointer_hidden) { hwm_planes_pointer_hidden=false; hwm_fullscreen_space_changed(); }
        return false;
    }
    if(hwm_planes_painting()) return false; // Every plane is drawn once first (hwm_planes_paint_step).
    HWMPlanePoint p={point.x,point.y};
    HWMDisplayPlane *live=hwm_planes_live();
    if(live && !hwm_planes_pointer_hidden && hwm_display_rect_contains(live->frame,p)) { hwm_planes_waiting_since=-1; return false; }
    /* Over a display showing fullscreen, asked again at most twice a second
     * while the pointer stays on it (and on every Space change). */
    double now=hwm_now();
    if(hwm_planes_pointer_hidden && !force && hwm_display_rect_contains(hwm_planes_hidden_on,p) && now-hwm_planes_hidden_checked<.5) return false;
    int at=hwm_display_planes_at(&hwm_planes,p);
    bool hidden;
    if(at>=0) hidden=!space_is_visible(hwm_planes.plane[at].space);
    else {
        // A display with no plane: native fullscreen, or Spaces spanning displays.
        hidden=false;
        for(int i=0;i<hwm_planes.display_count && !hidden;i++) if(hwm_display_rect_contains(hwm_planes.display_frame[i],p)) {
            uint64_t sid=display_space_id(hwm_planes.display_id[i]);
            hidden=sid && !space_is_user(sid);
        }
    }
    hwm_planes_hidden_checked=now; hwm_planes_hidden_on=(HWMPlaneRect){0,0,0,0};
    if(hidden) for(int i=0;i<hwm_planes.display_count;i++) if(hwm_display_rect_contains(hwm_planes.display_frame[i],p)) hwm_planes_hidden_on=hwm_planes.display_frame[i];
    bool changed=false;
    if(!hidden && at>=0 && hwm_planes.plane[at].space!=hwm_space) {
        if(!hwm_planes_switchable(force)) {
            if(hwm_planes_waiting_since<0) hwm_planes_waiting_since=now;
            return false;
        }
        hwm_planes_freeze_live();
        hwm_planes_activate(at); changed=true;
    } else hwm_planes_waiting_since=-1;
    // Only at rest: the event tap must see the release of anything begun.
    if(hidden!=hwm_planes_pointer_hidden && (changed || hwm_planes_switchable(true))) {
        hwm_planes_pointer_hidden=hidden;
        hwm_fullscreen_space_changed();
    }
    return changed;
}
static bool hwm_planes_follow_cursor(bool force)
{
    if(hwm_planes.display_count<2 && !hwm_planes_pointer_hidden) return false;
    CGPoint cursor;
    if(SLSGetCurrentCursorLocation(g_connection,&cursor)!=kCGErrorSuccess) return false;
    // A switch that has waited a second for the live plane to rest stops its camera.
    if(!force && hwm_planes_waiting_since>=0 && hwm_now()-hwm_planes_waiting_since>1) force=true;
    return hwm_planes_follow(cursor,force);
}

/* Fingers on the trackpad with no gesture in hand yet: a gesture about to
 * begin acts on the plane under the pointer, even if the live one was still
 * gliding when the pointer left it. */
static void hwm_planes_gesture_begins(void)
{
    if(hwm_planes.display_count<2 || __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) return;
    hwm_planes_follow_cursor(true);
}

#endif
#if !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
#include "plane_display_fit.h"
/* Saved placements may be anywhere on the plane. Only an explicit drop
 * needs to land inside the current camera. */
static bool hwm_planes_place_at(struct window *w,struct view *dest,HWMPlanePoint world,const CGPoint *drop)
{
    if(!w || !dest || dest->layout!=VIEW_STRIP || !isfinite(world.x) || !isfinite(world.y)) return false;
    CGRect shown=w->strip_last_frame;
    double scale=w->strip_last_plane_scale;
    if(drop && CGRectIsEmpty(shown)) {
        if(SLSGetWindowBounds(g_connection,w->id,&shown)!=kCGErrorSuccess) shown=w->frame;
        scale=1;
    }
    // Keep the old model and geometry if WindowServer rejects the transfer.
    // Otherwise the window is managed on a Space it never actually joined.
    if(window_space(w->id)!=dest->sid && !scripting_addition_move_window_to_space(dest->sid,w->id)) {
        warn("tana2d: could not move %u to the plane on display %u\n",w->id,hwm_planes_display_of(dest->sid));
        return false;
    }
    struct view *from=window_manager_find_managed_window(&g_window_manager,w);
    if(from) {
        space_manager_untile_window(from,w);
        window_manager_remove_managed_window(&g_window_manager,w->id);
    }
    double now=hwm_now();
    HWMPlaneCamera camera=hwm_view_camera(dest,now);
    CGRect bounds=hwm_bounds(dest);
    if(!(w->strip_width>0) || !(w->strip_height>0)) {
        CGRect native=CGRectNull;
        if(SLSGetWindowBounds(g_connection,w->id,&native)!=kCGErrorSuccess || CGRectIsNull(native)) native=w->frame;
        w->strip_width=fmax(160,native.size.width); w->strip_height=fmax(100,native.size.height);
    }
    hwm_display_fit_window(w,bounds);
    if(drop) world=hwm_display_plane_landing(hwm_planes_rect(shown),scale,(HWMPlanePoint){drop->x,drop->y},
                                             w->strip_width,w->strip_height,hwm_planes_rect(bounds),camera);
    w->strip_world_x=w->strip_from_x=world.x; w->strip_world_y=w->strip_from_y=world.y;
    w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height;
    w->strip_vel_x=w->strip_vel_y=w->strip_vel_width=w->strip_vel_height=0;
    w->strip_start=now-hwm_duration;
    // Drawn, as far as the next layout knows, exactly where it now belongs.
    w->strip_last_frame=CGRectMake(bounds.origin.x+(world.x-camera.x)*camera.scale,bounds.origin.y+(world.y-camera.y)*camera.scale,
                                   w->strip_width,w->strip_height);
    w->strip_last_offset=camera.x; w->strip_last_camera_y=camera.y; w->strip_last_plane_scale=camera.scale; w->strip_last_shift=0;
    w->strip_initialized=true; w->strip_placed=true; w->strip_shelf=0; w->strip_column=w->id; w->strip_full_width=false;
    w->strip_transform_dirty=true; w->strip_native_move_pending=w->strip_native_move_confirmed=false; w->strip_size_pending=false;
    w->strip_plane_carried=true; // Still drawn where it was let go: the first frame on dest projects it.
    w->strip_plane_display=hwm_planes_display_of(dest->sid);
    struct view *view=space_manager_tile_window_on_space(&g_space_manager,w,dest->sid);
    window_manager_add_managed_window(&g_window_manager,w,view);
    hwm_state_pending=true;
    hwm_wake();
    return view==dest;
}
static bool hwm_planes_place(struct window *w,struct view *dest,HWMPlanePoint world)
{
    return hwm_planes_place_at(w,dest,world,NULL);
}
#endif

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* A drag let go over another plane's display: the window joins that plane
 * where it was let go, with the pointer at the same place in it, and that
 * plane becomes live (the pointer is over it). */
static bool hwm_planes_carry(struct window *w,struct view *from,CGPoint pointer)
{
    if(!w || hwm_planes.count<2) return false;
    int to=hwm_display_planes_at(&hwm_planes,(HWMPlanePoint){pointer.x,pointer.y});
    if(to<0 || hwm_planes.plane[to].space==(from ? from->sid : hwm_space) || !space_is_visible(hwm_planes.plane[to].space)) return false;
    struct view *dest=space_manager_find_view(&g_space_manager,hwm_planes.plane[to].space);
    if(!dest || dest->layout!=VIEW_STRIP) return false;
    if(!hwm_planes_place_at(w,dest,(HWMPlanePoint){0},&pointer)) return false;
    hwm_planes_activate(to);
    debug("tana2d: %u carried to the plane on display %u at %.0f,%.0f\n",w->id,hwm_planes.plane[to].display,w->strip_world_x,w->strip_world_y);
    return true;
}

/* A window the plane draws itself while dragged (zoomed out, or Fn-dragged)
 * is shown only on the display whose desktop it is on. Over another plane's
 * display it moves to that display's desktop, as macOS's own drags do, and
 * back when the pointer returns; let go there, hwm_planes_carry makes it
 * that plane's. AppKit's own title-bar drags are left to macOS. */
static uint64_t hwm_planes_hop_space; // The desktop a dragged window was moved to, or 0.
static void hwm_planes_drag_hop(struct window *w,CGPoint point)
{
    if(!w || hwm_planes.count<2 || hwm_drag_native) return;
    int at=hwm_display_planes_at(&hwm_planes,(HWMPlanePoint){point.x,point.y});
    uint64_t want=at>=0 ? hwm_planes.plane[at].space : hwm_space;
    uint64_t on=hwm_planes_hop_space ? hwm_planes_hop_space : hwm_space;
    if(want==on) return;
    // Asked only as the pointer crosses: a display showing fullscreen keeps no window.
    if(want!=hwm_space && !space_is_visible(want)) want=hwm_space;
    if(want==on) return;
    if(scripting_addition_move_window_to_space(want,w->id)) hwm_planes_hop_space=want==hwm_space ? 0 : want;
}
/* The drag ended without carrying the window off: back to its own plane's desktop. */
static void hwm_planes_drag_hop_end(struct window *w)
{
    if(!w || !hwm_planes_hop_space) return;
    struct view *home=window_manager_find_managed_window(&g_window_manager,w);
    uint64_t sid=home && home->layout==VIEW_STRIP ? home->sid : hwm_space;
    if(sid!=hwm_planes_hop_space) scripting_addition_move_window_to_space(sid,w->id);
    hwm_planes_hop_space=0;
}

#endif
#if (!defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST)) || defined(HWM_PLANES_REHOME_TEST)
#include "plane_fallback.h"
/* A window whose plane went away (its display was disconnected) is given
 * to the plane of the display it is on now, where it is on screen. */
typedef struct {
    uint32_t id; struct window *identity; pid_t pid; uint64_t retired,actual;
    double x,y,width,height;
} HWMRehomeRetry;
static HWMRehomeRetry *hwm_rehome_pending;
static size_t hwm_rehome_count;
static double hwm_rehome_due;

static bool hwm_rehome_waiting(uint32_t id)
{
    for(size_t i=0;i<hwm_rehome_count;i++) if(hwm_rehome_pending[i].id==id) return true;
    return false;
}

static void hwm_rehome_defer(struct window *w)
{
    if(!w || !w->application) return;
    struct view *owner=window_manager_find_managed_window(&g_window_manager,w);
    if(!owner || owner->layout!=VIEW_STRIP || hwm_display_planes_for_space(&hwm_planes,owner->sid)>=0) return;
    for(size_t i=0;i<hwm_rehome_count;i++) if(hwm_rehome_pending[i].id==w->id) {
        if(hwm_rehome_pending[i].identity==w && hwm_rehome_pending[i].pid==w->application->pid) return;
        hwm_rehome_pending[i]=(HWMRehomeRetry){w->id,w,w->application->pid,owner->sid,window_space(w->id),
            w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
        return;
    }
    HWMRehomeRetry *more=realloc(hwm_rehome_pending,(hwm_rehome_count+1)*sizeof(*more));
    if(!more) return;
    hwm_rehome_pending=more;
    more[hwm_rehome_count++]=(HWMRehomeRetry){w->id,w,w->application->pid,owner->sid,window_space(w->id),
        w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
    if(!hwm_rehome_due) hwm_rehome_due=hwm_now()+1;
}

static bool hwm_planes_rehome(struct window *w)
{
    if(!w) return false;
    uint32_t did=window_display_id(w->id);
    int to=hwm_display_planes_for_display(&hwm_planes,did);
    if(to<0) to=hwm_display_planes_for_space(&hwm_planes,hwm_space);
    if(to<0) { hwm_rehome_defer(w); return false; }
    struct view *dest=space_manager_find_view(&g_space_manager,hwm_planes.plane[to].space);
    if(!dest || dest->layout!=VIEW_STRIP) { hwm_rehome_defer(w); return false; }
    CGRect frame=CGRectNull;
    if(SLSGetWindowBounds(g_connection,w->id,&frame)!=kCGErrorSuccess || CGRectIsNull(frame)) frame=w->frame;
    HWMPlaneCamera camera=hwm_view_camera(dest,hwm_now());
    CGRect bounds=hwm_bounds(dest);
    double old_width=w->strip_width, old_height=w->strip_height;
    if(isfinite(frame.size.width) && isfinite(frame.size.height) && frame.size.width>=160 && frame.size.height>=100) {
        w->strip_width=frame.size.width; w->strip_height=frame.size.height;
    }
    HWMPlanePoint world=hwm_rehome_fallback(dest,w,camera,bounds,frame,w->strip_width,w->strip_height);
    if(!hwm_planes_place(w,dest,world)) {
        w->strip_width=old_width; w->strip_height=old_height;
        hwm_rehome_defer(w); return false;
    }
    return true;
}

/* The retired view can remain in the model after a failed Space move. Retry
 * only while the same window still belongs there at the same placement. */
static void hwm_rehome_retry(double now)
{
    if(!hwm_rehome_due || now<hwm_rehome_due) return;
    hwm_rehome_due=0;
    size_t kept=0;
    for(size_t i=0;i<hwm_rehome_count;i++) {
        HWMRehomeRetry r=hwm_rehome_pending[i];
        struct window *w=window_manager_find_window(&g_window_manager,r.id);
        if(!w || w!=r.identity || !w->application || w->application->pid!=r.pid || !window_manager_should_manage_window(w)) continue;
        struct view *v=window_manager_find_managed_window(&g_window_manager,w);
        if(!v || v->layout!=VIEW_STRIP || v->sid!=r.retired ||
           hwm_display_planes_for_space(&hwm_planes,r.retired)>=0 ||
           w->strip_world_x!=r.x || w->strip_world_y!=r.y || w->strip_width!=r.width || w->strip_height!=r.height) continue;
        uint64_t actual=window_space(w->id);
        if(actual!=r.actual) {
            // macOS may finish the migration after the helper failed. Adopt
            // the already-moved window only on the live plane matching its
            // actual display; never move it back to the retired Space.
            int at=hwm_display_planes_for_space(&hwm_planes,actual);
            if(at<0 || hwm_planes.plane[at].display!=window_display_id(w->id)) continue;
        }
        if(!hwm_planes_rehome(w)) hwm_rehome_pending[kept++]=r;
    }
    hwm_rehome_count=kept;
    if(kept) hwm_rehome_due=now+1;
    else { free(hwm_rehome_pending); hwm_rehome_pending=NULL; }
}

#endif
#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_RECONNECT_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Whether a window's world position belongs to another plane than the one
 * on `sid` (it was last laid out on a plane that is gone). */
static bool hwm_planes_foreign(struct window *w,uint64_t sid)
{
    uint32_t display=hwm_planes_display_of(sid);
    return w->strip_plane_display && display && w->strip_plane_display!=display &&
           hwm_display_planes_for_display(&hwm_planes,w->strip_plane_display)<0;
}

/* The plane on the display with this UUID (a saved layout names displays so). */
static int hwm_planes_for_display_uuid(NSString *uuid)
{
    for(int i=0;uuid && i<hwm_planes.count;i++) {
        if(hwm_planes.plane[i].uuid[0]) {
            NSString *cached=[NSString stringWithUTF8String:hwm_planes.plane[i].uuid];
            if(cached && [cached caseInsensitiveCompare:uuid]==NSOrderedSame) return i;
            continue;
        }
        CFStringRef own=display_uuid(hwm_planes.plane[i].display);
        bool same=own && [(__bridge NSString *)own caseInsensitiveCompare:uuid]==NSOrderedSame;
        if(own) CFRelease(own);
        if(same) return i;
    }
    return -1;
}
#endif

#if !defined(HWM_PLANES_PLACE_TEST) && !defined(HWM_PLANES_LOAD_TEST) && !defined(HWM_PLANES_REHOME_TEST)
/* Disconnect memory for this login. UUIDs identify displays across a port
 * change. Both the window object and process must still own each saved ID. */
#define HWM_RECONNECT_WINDOWS 256
struct hwm_reconnect_window {
    uint32_t id; struct window *identity; pid_t pid; uint64_t fallback_space;
    double x,y,width,height, fallback_x,fallback_y,fallback_width,fallback_height;
    uint64_t column; int shelf; bool full_width, armed;
};
struct hwm_reconnect_display {
    char uuid[128]; HWMDisplayPlane plane; int count; bool camera_restored;
    struct hwm_reconnect_window windows[HWM_RECONNECT_WINDOWS];
};
static struct hwm_reconnect_display hwm_reconnect[HWM_DISPLAY_PLANES];
static double hwm_reconnect_retry_due;

#ifndef HWM_PLANES_RECONNECT_TEST
/* Called for intentional user edits while a display is absent. */
static void hwm_reconnect_forget(uint32_t wid)
{
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) for(int j=0;j<hwm_reconnect[i].count;j++)
        if(hwm_reconnect[i].windows[j].id==wid) hwm_reconnect[i].windows[j].id=0;
}
#endif

static void hwm_reconnect_capture(HWMDisplayPlane *plane)
{
    const char *key=plane->uuid;
    if(!key[0]) return;
    int slot=-1;
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) if(!strcmp(hwm_reconnect[i].uuid,key)) { slot=i; break; }
    if(slot<0) for(int i=0;i<HWM_DISPLAY_PLANES;i++) if(!hwm_reconnect[i].uuid[0]) { slot=i; break; }
    if(slot<0) return;
    struct hwm_reconnect_display *saved=&hwm_reconnect[slot];
    if(saved->uuid[0] && !saved->camera_restored) return; // Duplicate notification for the same disconnect.
    if(!saved->uuid[0]) { memset(saved,0,sizeof(*saved)); strlcpy(saved->uuid,key,sizeof(saved->uuid)); }
    // A second disconnect while transfers are pending: retain those records,
    // and capture the returned display's latest camera and resident tiles.
    saved->plane=*plane; saved->camera_restored=false;
    struct view *view=table_find(&g_space_manager.view,&plane->space);
    if(!view || view->layout!=VIEW_STRIP) return;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n))
        for(int j=0;j<n->window_count;j++) {
            struct window *w=window_manager_find_window(&g_window_manager,n->window_list[j]);
            if(!w || !w->application || w->strip_fullscreen_away || window_check_flag(w,WINDOW_FULLSCREEN)) continue;
            struct view *owner=window_manager_find_managed_window(&g_window_manager,w);
            if(!hwm_display_capture_owned(view->sid,owner ? owner->sid : 0)) continue;
            int index=-1;
            for(int k=0;k<saved->count;k++) if(saved->windows[k].id==w->id) { index=k; break; }
            if(index<0) for(int k=0;k<saved->count;k++) if(!saved->windows[k].id) { index=k; break; }
            if(index<0 && saved->count<HWM_RECONNECT_WINDOWS) index=saved->count++;
            if(index<0) continue;
            saved->windows[index]=(struct hwm_reconnect_window){.id=w->id,.identity=w,.pid=w->application->pid,
                .x=w->strip_world_x,.y=w->strip_world_y,.width=w->strip_width,.height=w->strip_height,
                .column=w->strip_column,.shelf=w->strip_shelf,.full_width=w->strip_full_width};
        }
}

#ifndef HWM_PLANES_RECONNECT_TEST
static void horizontal_display_removing(uint32_t did)
{
    if(!hwm_ready || hwm_paused) return;
    int at=hwm_display_planes_for_display(&hwm_planes,did);
    if(at<0) return;
    hwm_planes_save_live();
    hwm_reconnect_capture(&hwm_planes.plane[at]);
    hwm_planes.plane[at].retiring=true;
}

static void hwm_reconnect_arm(void)
{
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) for(int j=0;j<hwm_reconnect[i].count;j++) {
        struct hwm_reconnect_window *r=&hwm_reconnect[i].windows[j];
        if(!r->id || r->armed || r->fallback_space) continue;
        struct window *w=window_manager_find_window(&g_window_manager,r->id);
        if(w!=r->identity || !w || !w->application || w->application->pid!=r->pid) continue;
        struct view *v=window_manager_find_managed_window(&g_window_manager,w);
        if(!v || v->sid==hwm_reconnect[i].plane.space) continue;
        r->fallback_space=v->sid; r->fallback_x=w->strip_world_x; r->fallback_y=w->strip_world_y;
        r->fallback_width=w->strip_width; r->fallback_height=w->strip_height; r->armed=true;
    }
}
#endif

static double hwm_topology_retry_due, hwm_topology_retry_delay;
static bool hwm_topology_complete(const HWMDisplayNow *now,int count)
{
    for(int d=0;d<count;d++) if(now[d].space_count<=0) return false;
    return count>0;
}

/* A change notification can arrive before the display scan is usable, with
 * no follow-up notification. Retry on the idle sweep and back off if a
 * display stays unavailable. A real notification still acts immediately. */
static void hwm_topology_scanned(const HWMDisplayNow *now,int count)
{
    if(hwm_topology_complete(now,count)) {
        hwm_topology_retry_due=hwm_topology_retry_delay=0;
        return;
    }
    hwm_topology_retry_delay=fmin(30,fmax(1,hwm_topology_retry_delay*2));
    hwm_topology_retry_due=hwm_now()+hwm_topology_retry_delay;
}

static void hwm_reconnect_restore(const HWMDisplayNow *now,int count)
{
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        struct hwm_reconnect_display *s=&hwm_reconnect[i]; if(!s->uuid[0]) continue;
        int at=hwm_planes_for_display_uuid([NSString stringWithUTF8String:s->uuid]);
        if(at<0) continue;
        HWMDisplayPlane *p=&hwm_planes.plane[at];
        // The cached plane can outlive its display briefly during unplug.
        // Do not mistake that stale topology for an unsafe reconnect.
        bool connected=false;
        for(int d=0;d<count;d++) if(now[d].display==p->display) { connected=true; break; }
        if(!connected) continue;
        // An empty desktop list can be a transient WindowServer read during
        // reconfiguration. It cannot prove the old Space is absent elsewhere.
        if(!hwm_topology_complete(now,count)) { hwm_reconnect_retry_due=hwm_now()+1; continue; }
        /* Fullscreen or a surviving old desktop on another display is not
         * safe to take over, even if this UUID has returned. */
        if(!p->visible) { hwm_reconnect_retry_due=hwm_now()+1; continue; }
        // Older layout files identify the display but do not save its Space.
        uint64_t old_space=s->plane.space ? s->plane.space : p->space;
        if(!hwm_display_reconnect_space_safe(old_space,p->display,p->space,now,count)) {
            memset(s,0,sizeof(*s)); continue;
        }
        struct view *dest=space_manager_find_view(&g_space_manager,p->space);
        if(!dest || dest->layout!=VIEW_STRIP) { hwm_reconnect_retry_due=hwm_now()+1; continue; }
        bool load_camera=!s->camera_restored;
        if(load_camera) {
            p->camera=s->plane.camera; p->kept=s->plane.kept; p->fit=s->plane.fit; p->workspace=s->plane.workspace;
            s->camera_restored=true;
        }
        bool pending=false;
        for(int j=0;j<s->count;j++) {
            struct hwm_reconnect_window *r=&s->windows[j]; if(!r->id) continue;
            if(!r->armed) {
                if(hwm_rehome_waiting(r->id)) pending=true;
                else r->id=0;
                continue;
            }
            struct window *w=window_manager_find_window(&g_window_manager,r->id);
            if(!w || w!=r->identity || !w->application || w->application->pid!=r->pid ||
               w->strip_fullscreen_away || window_check_flag(w,WINDOW_FULLSCREEN) || !window_manager_should_manage_window(w)) { r->id=0; continue; }
            struct view *v=window_manager_find_managed_window(&g_window_manager,w);
            if(!v || window_space(w->id)!=r->fallback_space ||
               !hwm_display_reconnect_window_unchanged(
                   (HWMReconnectWindowState){(uintptr_t)r->identity,r->pid,r->fallback_space,r->fallback_x,r->fallback_y,r->fallback_width,r->fallback_height},
                   (HWMReconnectWindowState){(uintptr_t)w,w->application->pid,v->sid,w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height})) { r->id=0; continue; }
            // A failed Space transfer must leave the fallback placement intact.
            double fallback_width=w->strip_width, fallback_height=w->strip_height;
            w->strip_width=r->width; w->strip_height=r->height;
            if(hwm_planes_place(w,dest,(HWMPlanePoint){r->x,r->y})) {
                if(w->strip_width!=fallback_width || w->strip_height!=fallback_height)
                    hwm_display_request_size(w);
                w->strip_column=r->column; w->strip_shelf=r->shelf; w->strip_full_width=r->full_width;
                r->id=0;
            } else { w->strip_width=fallback_width; w->strip_height=fallback_height; pending=true; }
        }
        if(load_camera && hwm_space==p->space) hwm_planes_load(at);
        if(pending) hwm_reconnect_retry_due=hwm_now()+1;
        else memset(s,0,sizeof(*s));
    }
}

/* Called from idle housekeeping, not the frame loop. */
static void hwm_reconnect_retry(void)
{
    double now_time=hwm_now();
    if(hwm_rehome_due && now_time>=hwm_rehome_due) {
        hwm_rehome_retry(now_time);
        hwm_reconnect_arm();
    }
    if(hwm_topology_retry_due) {
        if(now_time>=hwm_topology_retry_due) {
            hwm_reconnect_retry_due=0;
            hwm_planes_refresh(); // also processes pending reconnects
        }
        return;
    }
    if(!hwm_reconnect_retry_due || now_time<hwm_reconnect_retry_due) return;
    hwm_reconnect_retry_due=0;
    HWMDisplayNow now[HWM_DISPLAY_PLANES]; int count=hwm_planes_read(now);
    hwm_topology_scanned(now,count);
    if(count) hwm_reconnect_restore(now,count);
}

#ifndef HWM_PLANES_RECONNECT_TEST
/* Keeps the planes in step with the displays: on start, and after any
 * display or Space change. */
static void hwm_planes_refresh(void)
{
    HWMDisplayNow now[HWM_DISPLAY_PLANES];
    int count=hwm_planes_read(now);
    hwm_topology_scanned(now,count);
    if(!count) return; // Asleep or reconfiguring: keep what there is.
    hwm_planes_hidden_checked=-10;
    hwm_planes_save_live();
    for(int i=0;i<hwm_planes.count;i++) {
        bool present=false;
        for(int j=0;j<count;j++) if(now[j].display==hwm_planes.plane[i].display) present=true;
        if(!present) hwm_reconnect_capture(&hwm_planes.plane[i]);
    }
    uint64_t removed[HWM_DISPLAY_PLANES]; int removed_count=0;
    int before=hwm_planes.count;
    hwm_display_planes_sync(&hwm_planes,now,count,removed,&removed_count);
    hwm_workspace_publish_desktops(&hwm_planes);
    for(int i=0;i<hwm_planes.count;i++) {
        HWMDisplayPlane *p=&hwm_planes.plane[i];
        CFStringRef uuid=display_uuid(p->display);
        if(!uuid) continue;
        CFStringGetCString(uuid,p->uuid,sizeof(p->uuid),kCFStringEncodingUTF8);
        CFRelease(uuid);
    }
    if(hwm_planes.count!=before || removed_count)
        debug("tana2d: %d plane%s on %d display%s\n",hwm_planes.count,hwm_planes.count==1?"":"s",hwm_planes.display_count,hwm_planes.display_count==1?"":"s");
    // The live plane went (its display was disconnected), or moved to a new desktop.
    if(hwm_display_planes_for_space(&hwm_planes,hwm_space)<0 && hwm_planes.count) {
        int next=-1;
        for(int i=0;i<removed_count && next<0;i++) if(removed[i]==hwm_space) {
            // Moved to another desktop of the same display: still the same plane.
            uint32_t did=space_display_id(hwm_space);
            next=hwm_display_planes_for_display(&hwm_planes,did);
        }
        if(next<0) {
            CGPoint cursor;
            if(SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess) next=hwm_display_planes_at(&hwm_planes,(HWMPlanePoint){cursor.x,cursor.y});
        }
        if(next<0) next=0;
        hwm_planes_load(next);
    }
    for(int i=0;i<removed_count;i++) {
        struct view *gone=table_find(&g_space_manager.view,&removed[i]);
        if(!gone || gone->layout!=VIEW_STRIP) continue;
        uint32_t ids[256]; int n=0;
        for(struct window_node *node=window_node_find_first_leaf(gone->root);node;node=window_node_find_next_leaf(node))
            for(int j=0;j<node->window_count && n<256;j++) ids[n++]=node->window_list[j];
        for(int j=0;j<n;j++) {
            struct window *w=window_manager_find_window(&g_window_manager,ids[j]);
            if(!w) continue;
            struct view *owner=window_manager_find_managed_window(&g_window_manager,w);
            if(hwm_display_rehome_owned(removed[i],owner ? owner->sid : 0)) hwm_planes_rehome(w);
        }
    }
    hwm_reconnect_arm();
    hwm_reconnect_restore(now,count);
    hwm_display_preferences();
    dispatch_async(dispatch_get_main_queue(),^{
        TanaConfigSnapshot *config=[hwm_config copySnapshot];
        tana_locator_configure(config); [config release];
    });
    HWMDisplayPlane *live=hwm_planes_live();
    uint32_t display=live && hwm_planes.display_count>1 ? live->display : 0;
    if(atomic_exchange(&hwm_live_display,display)!=display) atomic_fetch_add(&hwm_workspace_frame_epoch,1);
    bool hidden=hwm_planes_hidden_now();
    if(hidden!=atomic_load(&hwm_plane_hidden)) hwm_fullscreen_space_changed();
}

/* The plane Space a window on `sid` belongs on. New windows join the live
 * plane, the one being looked at; one already placed stays on its own
 * display's plane (a desktop other than the plane's sends it there). */
static uint64_t hwm_planes_destination(struct window *w,uint64_t sid)
{
    if(hwm_planes.count<2) return hwm_space;
    if(!w || !w->strip_placed) return hwm_space;
    if(hwm_planes_is_plane_space(sid)) return sid;
    int i=hwm_display_planes_for_display(&hwm_planes,space_display_id(sid));
    return i>=0 ? hwm_planes.plane[i].space : hwm_space;
}

#include "plane_ownership.m"

/* The housekeeping sweep found `w`, a window that was a tile, ordered in on
 * plane Space `sid` with no plane holding it. A window can only get there by
 * a path that lost it: coming back from native fullscreen while its exit was
 * not seen, or its plane's view going with a removed desktop. It goes back on
 * that plane where it was (or, from a plane that is gone, where it is on
 * screen). Windows the plane leaves alone on purpose are not tiles here:
 * floating, minimized, hidden, sticky and secondary windows, and windows in
 * fullscreen or on their way out. */
static void hwm_planes_readopt(struct window *w,uint64_t sid)
{
    if(!w || !w->strip_initialized || !w->is_root || w->strip_close_ghost || w->strip_close_pending || w->strip_owner ||
       window_check_flag(w,WINDOW_FULLSCREEN) || !hwm_planes_is_plane_space(sid) || !window_manager_should_manage_window(w)) return;
    if(w->strip_fullscreen_away) { hwm_fullscreen_return(w); return; }
    if(!hwm_planes_return_home(w,&sid)) return;
    struct view *dest=space_manager_find_view(&g_space_manager,sid);
    if(!dest || dest->layout!=VIEW_STRIP) return;
    if(hwm_planes_foreign(w,sid)) { hwm_planes_rehome(w); return; }
    debug("tana2d: %u was on no plane; back on its plane at %.0f,%.0f\n",w->id,w->strip_world_x,w->strip_world_y);
    struct view *view=space_manager_tile_window_on_space(&g_space_manager,w,sid);
    window_manager_add_managed_window(&g_window_manager,w,view);
    w->strip_transform_dirty=true;
    if(view && view->layout==VIEW_STRIP) hwm_layout(view,true);
}
#endif
#endif
