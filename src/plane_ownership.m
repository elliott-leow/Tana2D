/* macOS can reassign a window to the display containing its unscaled
 * frame even while a transform draws it on another desktop. Space lists
 * describe that native frame. They are not a transfer of its world point. */
static bool hwm_planes_repin(struct window *w,uint64_t space)
{
    if(w->id==hwm_drag_window || w->id==hwm_edge_window || g_mouse_state.window==w ||
       w->strip_fullscreen_away || window_check_flag(w,WINDOW_FULLSCREEN)) return false;
    double now=hwm_now();
    if(now-w->strip_plane_pinned<1) return false;
    w->strip_plane_pinned=now;
    if(!scripting_addition_move_window_to_space(space,w->id)) return false;
    w->strip_transform_dirty=true;
    hwm_wake();
    return true;
}
static void hwm_planes_pin(struct window *w,struct view *home,uint64_t actual)
{
    if(!w || !home || hwm_planes.count<2 || actual==home->sid ||
       !hwm_planes_is_plane_space(actual) || !hwm_planes_is_plane_space(home->sid)) return;
    hwm_planes_repin(w,home->sid);
}

/* Both passes of the native Space scan must agree. Removing a projected
 * tile in the first pass would erase its owner before the second pass
 * sees the other display. Explicit carries and display removal have their
 * own paths which change ownership before the next scan. */
static bool horizontal_keep_plane_owner(struct window *w,struct view *owner,uint64_t listed_space)
{
    if(!hwm_ready || hwm_paused || hwm_planes.count<2 || !w || (owner && owner->layout!=VIEW_STRIP) ||
       !w->strip_initialized || w->strip_fullscreen_away ||
       window_check_flag(w,WINDOW_MINIMIZE) || window_check_flag(w,WINDOW_FULLSCREEN) ||
       !w->application || w->application->is_hidden) return false;
    if(!owner) {
        // Let the ordered-in/readoption path restore the saved display
        // before a native listing can assign these old world coordinates.
        int saved=hwm_display_planes_for_display(&hwm_planes,w->strip_plane_display);
        return saved>=0 && hwm_planes.plane[saved].visible && hwm_planes_is_plane_space(listed_space) &&
               hwm_planes.plane[saved].space!=listed_space;
    }
    if(w->strip_ordered_out) return false;
    int home=hwm_display_planes_for_space(&hwm_planes,owner->sid);
    // The removal event scans the surviving Space before it refreshes
    // topology. Preserve even a native tile for rehoming, without sending
    // it back to an unplugged monitor or importing its old coordinates.
    if(home>=0 && hwm_planes.plane[home].retiring)
        return !listed_space || hwm_planes_is_plane_space(listed_space);
    if(home<0 || !hwm_planes.plane[home].visible ||
       (w->strip_plane_display && w->strip_plane_display!=hwm_planes.plane[home].display)) return false;
    if(!w->strip_plane_scaled && !w->strip_offscreen && !w->strip_transform_dirty &&
       w->id!=hwm_drag_window && w->id!=hwm_edge_window && g_mouse_state.window!=w) return false;
    uint64_t actual=listed_space ? listed_space : window_space(w->id);
    if(actual && !hwm_planes_is_plane_space(actual)) return false;
    // A missing listing can also be temporary. Ordered-out and destruction
    // notifications still go through the normal lifecycle checks.
    if(actual && actual!=owner->sid) hwm_planes_pin(w,owner,actual);
    return true;
}

/* A temporarily unordered tile may have no managed owner when it returns.
 * Rejoin its saved display if both desktops remain connected. A failed
 * move must not turn old world coordinates into a placement on the other
 * display. The next complete listing retries the same window. */
static bool hwm_planes_return_home(struct window *w,uint64_t *space)
{
    if(!w->strip_initialized || !w->strip_plane_display || hwm_planes.count<2 ||
       !hwm_planes_is_plane_space(*space)) return true;
    int at=hwm_display_planes_for_display(&hwm_planes,w->strip_plane_display);
    if(at<0 || !hwm_planes.plane[at].visible || hwm_planes.plane[at].retiring ||
       hwm_planes.plane[at].space==*space) return true;
    if(!hwm_planes_repin(w,hwm_planes.plane[at].space)) return false;
    *space=hwm_planes.plane[at].space;
    return true;
}
