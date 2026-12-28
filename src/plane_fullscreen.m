/* Native fullscreen.
 *
 * macOS gives a fullscreen window a Space of its own, sized to the display.
 * The plane lets it go there whole: its tile leaves the plane, so nothing
 * reserves, resizes, moves or transforms the fullscreen frame, and the tile's
 * world rect is kept so that leaving fullscreen puts the window back where it
 * was. While that Space is in front the plane cannot be seen, and trackpad
 * gestures and the pointer belong to macOS and the application
 * (hwm_plane_hidden): a three-finger swipe goes back to the desktop, a pinch
 * zooms the page, and Mission Control opens as usual.
 *
 * AppKit sends no fullscreen notification of its own; entering and leaving
 * are resizes. The renderer absorbs its tiles' resize notifications (nearly
 * all are echoes of its own requests), so a tile is asked about fullscreen
 * only when its frame could be a fullscreen one: it covers its display, or it
 * has left the plane's Space. The Space change and the housekeeping sweep
 * check again, in case every notification was absorbed. */

/* Whether a native frame spans the whole of its display, as a fullscreen
 * window does. A notched display keeps fullscreen windows below the camera
 * housing, so the height may fall a little short. */
static bool hwm_frame_covers_display(CGRect frame)
{
    if(CGRectIsNull(frame) || !(frame.size.width>0) || !(frame.size.height>0)) return false;
    CGDirectDisplayID display=0; uint32_t count=0;
    CGPoint center=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
    if(CGGetDisplaysWithPoint(center,1,&display,&count)!=kCGErrorSuccess || !count) return false;
    CGRect screen=CGDisplayBounds(display);
    return frame.size.width>=screen.size.width-1 && frame.size.height>=screen.size.height*.85;
}

/* A display-sized size the application has already said is an ordinary
 * window (zoomed with Option and the green button, say). */
static bool hwm_fullscreen_checked_size(struct window *w,CGSize size)
{
    return fabs(w->strip_fullscreen_checked.width-size.width)<.5 && fabs(w->strip_fullscreen_checked.height-size.height)<.5;
}

/* A timed-out Accessibility read is not an answer. In particular, never
 * cache a frame as windowed merely because its application did not reply. */
static bool hwm_fullscreen_ask(struct window *w,bool *fullscreen)
{
    if(!w || !fullscreen) return false;
    if(!w->ref) {
        uint64_t sid=window_space(w->id);
        if(!sid) return false;
        *fullscreen=space_is_fullscreen(sid);
        return true;
    }
    CFTypeRef value=NULL;
    if(AXUIElementCopyAttributeValue(w->ref,kAXFullscreenAttribute,&value)!=kAXErrorSuccess || !value) {
        if(value) CFRelease(value);
        return false;
    }
    bool valid=CFGetTypeID(value)==CFBooleanGetTypeID();
    if(valid) *fullscreen=CFBooleanGetValue(value);
    CFRelease(value);
    return valid;
}

/* Cheap WindowServer checks, before any Accessibility round trip. */
static bool hwm_fullscreen_frame_possible(struct window *w)
{
    if(hwm_window_left_strip(w)) return true;
    CGRect actual=CGRectNull;
    if(SLSGetWindowBounds(g_connection,w->id,&actual)!=kCGErrorSuccess || CGRectIsNull(actual)) return false;
    return hwm_frame_covers_display(actual) && !hwm_fullscreen_checked_size(w,actual.size);
}

/* The renderers run inside a frame and must not make Accessibility round
 * trips or untile. A display-sized frame they meet is queued and asked
 * about once the frame's batch is released (hwm_fullscreen_probe_drain);
 * until then it is neither adopted as the tile's size nor placed. */
typedef struct { uint32_t id; struct window *identity; } HWMFullscreenProbe;
static HWMFullscreenProbe hwm_fullscreen_probes[8];
static int hwm_fullscreen_probe_count;
/* Queue without querying WindowServer or Accessibility. A full queue leaves
 * the window unverified so its caller must retry. */
static void hwm_fullscreen_defer(struct window *w)
{
    if(!w || w->strip_fullscreen_probe || hwm_fullscreen_probe_count>=8) return;
    hwm_fullscreen_probes[hwm_fullscreen_probe_count++]=(HWMFullscreenProbe){w->id,w};
    w->strip_fullscreen_probe=true;
}
static bool hwm_fullscreen_frame_adoptable(struct window *w,CGRect native)
{
    if(!hwm_frame_covers_display(native) || hwm_fullscreen_checked_size(w,native.size)) { w->strip_fullscreen_probe=false; return true; }
    hwm_fullscreen_defer(w);
    // If all slots are occupied, retry next frame after the queue drains.
    // Capacity does not tell us whether this is a normal window.
    return false;
}

/* The tile leaves the plane, keeping the world rect it returns to. */
static void hwm_fullscreen_leave(struct window *w,struct view *view)
{
    window_set_flag(w,WINDOW_FULLSCREEN);
    if(!w->strip_fullscreen_away)
        w->strip_fullscreen_world=CGRectMake(w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height);
    w->strip_fullscreen_away=true;
    hwm_plane_abort_interaction(w,HWM_PLANE_INTERRUPT_FULLSCREEN);
    // A zoomed-out tile must not carry its scale onto the fullscreen Space.
    (void)hwm_plane_reset_transform(w);
    w->strip_size_pending=false; w->strip_native_resize_pending=false; w->strip_native_move_pending=w->strip_native_move_confirmed=false;
    w->strip_fullscreen_probe=false;
    // Leaving fullscreen must read as a change of frame to the engine.
    CGRect actual=CGRectNull;
    if(SLSGetWindowBounds(g_connection,w->id,&actual)==kCGErrorSuccess && !CGRectIsNull(actual)) w->frame=actual;
    if(view) {
        space_manager_untile_window(view,w);
        window_manager_remove_managed_window(&g_window_manager,w->id);
        hwm_layout(view,true);
    }
    debug("tana2d: %d entered native fullscreen; its tile is held at %.0f,%.0f\n",w->id,
          w->strip_fullscreen_world.origin.x,w->strip_fullscreen_world.origin.y);
    hwm_wake();
}

/* Called for a managed tile whose frame changed. True when it has gone into
 * native fullscreen and has been handed to macOS. */
static bool hwm_fullscreen_began(struct window *w,struct view *view)
{
    if(!w || !view || view->layout!=VIEW_STRIP || w->strip_fullscreen_away) return false;
    bool fullscreen=false;
    if(!hwm_fullscreen_frame_possible(w) || !hwm_fullscreen_ask(w,&fullscreen) || !fullscreen) return false;
    hwm_fullscreen_leave(w,view);
    return true;
}

static void hwm_fullscreen_probe_drain(void)
{
    HWMFullscreenProbe probes[8]; int count=hwm_fullscreen_probe_count;
    memcpy(probes,hwm_fullscreen_probes,sizeof(*probes)*count); hwm_fullscreen_probe_count=0;
    for(int i=0;i<count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,probes[i].id);
        if(!w || w!=probes[i].identity || !w->strip_fullscreen_probe) continue;
        w->strip_fullscreen_probe=false;
        struct view *view=window_manager_find_managed_window(&g_window_manager,w);
        if(!view || view->layout!=VIEW_STRIP || w->strip_fullscreen_away) continue;
        CGRect before=CGRectNull,after=CGRectNull;
        bool left=hwm_window_left_strip(w);
        bool read=SLSGetWindowBounds(g_connection,w->id,&before)==kCGErrorSuccess && !CGRectIsNull(before);
        bool possible=left || (read && hwm_frame_covers_display(before) && !hwm_fullscreen_checked_size(w,before.size));
        bool fullscreen=false,answered=possible && hwm_fullscreen_ask(w,&fullscreen);
        if(answered && fullscreen) { hwm_fullscreen_leave(w,view); continue; }
        // The answer applies only to the size and Space sampled before AX.
        if(answered && read && !left && !hwm_window_left_strip(w) &&
           SLSGetWindowBounds(g_connection,w->id,&after)==kCGErrorSuccess && !CGRectIsNull(after) &&
           CGSizeEqualToSize(before.size,after.size)) w->strip_fullscreen_checked=after.size;
        w->strip_transform_dirty=true;
    }
    hwm_wake();
}

/* The window is back on its plane's Space as an ordinary window: its tile
 * returns to the world rect it left, at the size AppKit restored, and, if it
 * has focus, the camera shows it at 100% (its plane becoming live first), so
 * leaving fullscreen always lands on the window that was in it. Called once
 * it has been tiled on a plane again. */
static void horizontal_fullscreen_exited(struct window *w)
{
    if(!w || !w->strip_fullscreen_away) return;
    if(!hwm_ready) { w->strip_fullscreen_away=false; return; }
    struct view *view=window_manager_find_managed_window(&g_window_manager,w);
    // Not on a plane yet: kept away, so the sweep can still bring it back.
    if(!view || view->layout!=VIEW_STRIP) return;
    w->strip_fullscreen_away=false;
    w->strip_fullscreen_checked=CGSizeZero; // A later entry needs a fresh check.
    CGRect world=w->strip_fullscreen_world;
    if(isfinite(world.origin.x) && isfinite(world.origin.y)) { w->strip_world_x=world.origin.x; w->strip_world_y=world.origin.y; }
    if(world.size.width>=100 && world.size.height>=100) { w->strip_width=world.size.width; w->strip_height=world.size.height; }
    w->strip_full_width=false;
    // Adopt the windowed size AppKit restored once it has landed.
    w->strip_native_resize_pending=true; w->strip_native_resize_until=hwm_now()+.3;
    w->strip_transform_dirty=true;
    hwm_layout(view,true);
    bool focused=w->id==g_window_manager.focused_window_id ||
                 (w->application && w->application->pid==g_process_manager.front_pid);
    if(focused && !hwm_middle_protects_camera(hwm_now()) && !hwm_plane_pointer_owned() && !g_mouse_state.window) {
        int plane=hwm_display_planes_for_space(&hwm_planes,view->sid);
        if(!hwm_view_live(view) && plane>=0 && hwm_planes_switchable(true)) hwm_planes_activate(plane);
        if(hwm_view_live(view)) {
            CGRect bounds=hwm_bounds(view);
            HWMPlaneRect r=hwm_plane_frame_rect(view,w); // A split group fills the screen together.
            hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=hwm_now()+1;
            hwm_plane_transition_to(view,r.x+(r.width-bounds.size.width)*.5,r.y-fmax(0,(bounds.size.height-r.height)*.5),1,true);
        }
    }
    debug("tana2d: %d left native fullscreen\n",w->id);
    hwm_wake();
}

/* A window back from native fullscreen goes back on its plane once it is on
 * an ordinary desktop again. During the exit animation it can still be on
 * the fullscreen Space, and its Accessibility attribute can still read
 * fullscreen: tiled then, it was given to that Space, which has no plane,
 * and was lost from the plane for good. Until it lands it is left alone; the
 * resize that ends the animation, the Space change and the housekeeping
 * sweep each ask again. It returns to the plane it left, on whatever
 * desktop macOS put it on. True once it is back. */
static bool hwm_fullscreen_return(struct window *w)
{
    if(!w || !w->strip_fullscreen_away || !hwm_space) return false;
    struct view *view=window_manager_find_managed_window(&g_window_manager,w);
    uint64_t sid=window_space(w->id);
    bool fullscreen=false;
    if(!sid || !space_is_user(sid) || !hwm_fullscreen_ask(w,&fullscreen) || fullscreen) return false;
    if(view && view->layout==VIEW_STRIP) { horizontal_fullscreen_exited(w); return true; }
    bool was_fullscreen=window_check_flag(w,WINDOW_FULLSCREEN);
    window_clear_flag(w,WINDOW_FULLSCREEN);
    // Minimized, hidden or floated meanwhile: no tile to return.
    if(!window_manager_should_manage_window(w)) { w->strip_fullscreen_away=false; return false; }
    int left=hwm_display_planes_for_display(&hwm_planes,w->strip_plane_display);
    uint64_t home=left>=0 ? hwm_planes.plane[left].space : hwm_planes_destination(w,sid);
    if(!home || !space_is_user(home)) home=hwm_space;
    if(sid!=home && !scripting_addition_move_window_to_space(home,w->id)) {
        if(was_fullscreen) window_set_flag(w,WINDOW_FULLSCREEN);
        return false;
    }
    view=space_manager_tile_window_on_space(&g_space_manager,w,home);
    window_manager_add_managed_window(&g_window_manager,w,view);
    if(!window_manager_find_managed_window(&g_window_manager,w)) return false;
    horizontal_fullscreen_exited(w);
    return true;
}

/* WINDOW_RESIZED saw the fullscreen attribute go false. The engine tiled
 * the window on the Space it was on at that moment, often still the
 * fullscreen one; the plane takes over instead. */
static void horizontal_fullscreen_returning(struct window *w)
{
    if(!w) return;
    if(window_manager_find_managed_window(&g_window_manager,w)) {
        if(w->strip_fullscreen_away && !hwm_fullscreen_return(w)) hwm_wake();
        return;
    }
    if(!w->strip_fullscreen_away) {
        if(!window_manager_should_manage_window(w)) return;
        w->strip_fullscreen_away=true;
        if(w->strip_initialized) {
            // Fullscreen since before Tana2D started, with a place in the saved layout.
            w->strip_fullscreen_world=CGRectMake(w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height);
        } else {
            /* Never a tile: it has no place to go back to, so it is placed
             * as a new window is, in view on the live plane. */
            w->strip_fullscreen_world=CGRectNull;
            w->strip_placed=false;
            if(!(w->strip_added>0)) w->strip_added=hwm_now();
        }
    }
    if(!hwm_fullscreen_return(w)) hwm_wake();
}

/* Tiles already in fullscreen on a Space now in front of their plane, and
 * windows back from it. Space changes are rare; each asks WindowServer per
 * window. */
static void hwm_fullscreen_scan(void)
{
    uint64_t covered[HWM_DISPLAY_PLANES+1]; int covered_count=0;
    for(int i=0;i<hwm_planes.count;i++) if(!space_is_visible(hwm_planes.plane[i].space)) covered[covered_count++]=hwm_planes.plane[i].space;
    if(!hwm_planes.count && hwm_space && !space_is_visible(hwm_space)) covered[covered_count++]=hwm_space;
    enum { HWM_FULLSCREEN_SCAN_MAX=256 };
    uint32_t ids[HWM_FULLSCREEN_SCAN_MAX]; int count=0;
    table_for(struct window *w,g_window_manager.window, {
        struct view *home=covered_count && !w->strip_fullscreen_away ? window_manager_find_managed_window(&g_window_manager,w) : NULL;
        bool candidate=w->strip_fullscreen_away;
        for(int i=0;home && i<covered_count && !candidate;i++) candidate=home->sid==covered[i];
        if(count<HWM_FULLSCREEN_SCAN_MAX && candidate) ids[count++]=w->id;
    })
    for(int i=0;i<count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,ids[i]);
        if(!w) continue;
        struct view *home=window_manager_find_managed_window(&g_window_manager,w);
        if(w->strip_fullscreen_away) hwm_fullscreen_return(w);
        else if(home && home->layout==VIEW_STRIP && hwm_window_left_strip(w)) {
            bool fullscreen=false;
            if(hwm_fullscreen_ask(w,&fullscreen) && fullscreen) hwm_fullscreen_leave(w,home);
        }
    }
}

/* SPACE_CHANGED, on the event loop; also when the pointer crosses onto or
 * off a display showing native fullscreen (plane_displays.m). */
static void hwm_fullscreen_space_changed(void)
{
    bool hidden=hwm_planes_hidden_now();
    bool was=atomic_exchange(&hwm_plane_hidden,hidden);
    if(hidden && !was) {
        // Nothing the plane was doing with the pointer outlives this.
        hwm_workspace_cancel();
        hwm_plane_abort_interaction(NULL,HWM_PLANE_INTERRUPT_FULLSCREEN);
        hwm_hover_reset();
        hwm_menu_status();
    }
    hwm_fullscreen_scan();
}

/* The housekeeping sweep, twice a second at rest. */
static void hwm_fullscreen_sweep(void)
{
    if(hwm_space) {
        bool hidden=hwm_planes_hidden_now();
        if(atomic_load(&hwm_plane_hidden)!=hidden) { hwm_fullscreen_space_changed(); return; }
    }
    static unsigned cursor;
    unsigned total=0;
    table_for(struct window *w,g_window_manager.window, { if(w->strip_fullscreen_away) ++total; })
    if(!total) { cursor=0; return; }
    unsigned start=cursor%total,index=0;
    uint32_t away[8]; int count=0;
    table_for(struct window *w,g_window_manager.window, {
        if(w->strip_fullscreen_away) {
            if((index+total-start)%total<8) away[count++]=w->id;
            ++index;
        }
    })
    cursor=(start+(unsigned)count)%total;
    for(int i=0;i<count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,away[i]);
        if(w) hwm_fullscreen_return(w);
    }
}

/* "fullscreen" (F11): the focused window enters or leaves native fullscreen,
 * exactly as its green button or View > Enter Full Screen would. */
static void hwm_fullscreen_toggle(void)
{
    struct window *w=window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
    if(!w || !w->ref) { hwm_hud(@"No window to make full screen"); return; }
    Boolean settable=false;
    if(AXUIElementIsAttributeSettable(w->ref,kAXFullscreenAttribute,&settable)!=kAXErrorSuccess || !settable) {
        hwm_hud(@"This window has no full screen mode"); return;
    }
    bool entering=!window_is_fullscreen(w);
    if(entering && window_manager_find_managed_window(&g_window_manager,w)) (void)hwm_plane_reset_transform(w);
    AXError error=AXUIElementSetAttributeValue(w->ref,kAXFullscreenAttribute,entering?kCFBooleanTrue:kCFBooleanFalse);
    if(error!=kAXErrorSuccess) hwm_hud(entering ? @"Could not enter full screen" : @"Could not leave full screen");
}
