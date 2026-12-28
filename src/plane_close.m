static double hwm_close_area(struct window *w,CGRect screen)
{
    CGRect f=w->strip_last_frame;
    if(CGRectIsNull(f)) return 0;
    double scale=w->strip_last_plane_scale>0 ? w->strip_last_plane_scale : 1;
    f.size.width*=scale; f.size.height*=scale;
    CGRect shown=CGRectIntersection(f,screen);
    return CGRectIsEmpty(shown) ? 0 : shown.size.width*shown.size.height;
}

/* Pick a visible neighbor while the departing tile is still in the tree.
 * A refused close never unlinks it, so no delayed focus is delivered. */
static void hwm_close_prepare(struct window *window,bool whole_app)
{
    // A separate background window disappearing during the grace period
    // must not replace the handoff selected for the foreground window.
    if(hwm_close_target && window->id!=hwm_close_target && window->id!=g_window_manager.focused_window_id) return;
    if (whole_app && hwm_close_target) {
        struct window *anchor=window_manager_find_window(&g_window_manager,hwm_close_target);
        if(anchor && anchor->application!=window->application) return;
    }
    if (hwm_close_source==window->id) return;
    bool just_lost_focus=window->id==hwm_previous_focus && hwm_now()-hwm_previous_focus_time<.4;
    if (window->id!=g_window_manager.focused_window_id && !just_lost_focus && !hwm_close_target) return;
    struct view *view=window_manager_find_managed_window(&g_window_manager,window);
    if(!view || view!=hwm_view() || view->layout!=VIEW_STRIP || hwm_shelf_of(window)!=hwm_shelf) return;
    /* Focus goes to the window most in view, then to the nearest. The old
     * strip measure (mostly horizontal distance) chose the window above or
     * below, often off screen: typing went to a window nobody could see. */
    struct window *best=NULL; double distance=INFINITY,shown=0;
    CGRect screen=hwm_screen(view);
    double cx=window->strip_world_x+window->strip_width*.5,cy=window->strip_world_y+window->strip_height*.5;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_window_selectable(view,w) || w==window || w->strip_close_pending ||
           hwm_shelf_of(w)!=hwm_shelf_of(window) || (whole_app && w->application==window->application)) continue;
        double area=hwm_close_area(w,screen);
        if(area<=0) continue;
        double d=hypot(w->strip_world_x+w->strip_width*.5-cx,w->strip_world_y+w->strip_height*.5-cy);
        if(area>shown+1 || (fabs(area-shown)<=1 && d<distance)) { best=w; distance=d; shown=area; }
    }
    if(hwm_close_target==window->id) hwm_close_source=hwm_close_target=0;
    if(best) {
        hwm_close_source=window->id; hwm_close_target=best->id; hwm_close_time=hwm_now();
        hwm_close_space=view->sid; hwm_close_pid=best->application->pid;
        hwm_close_generation=atomic_load(&hwm_close_input);
        hwm_hold_focus(); hwm_wake();
    }
}

/* Revalidate the candidate after removal. Input during this interval has
 * priority, even if the user finished the click between two ticks. */
static bool hwm_close_tick(struct view *view,double now)
{
    if(!hwm_close_target) return false;
    if(!view || view->sid!=hwm_close_space || now-hwm_close_time>1 ||
       atomic_load(&hwm_close_input)!=hwm_close_generation || hwm_plane_pointer_owned() ||
       menu_focus_suppressed() || hwm_paused || hwm_suspended || hwm_overview_active) {
        hwm_close_source=hwm_close_target=0;
        return false;
    }
    if(hwm_close_source || now-hwm_close_time<=.04) return true;
    struct window *w=window_manager_find_window(&g_window_manager,hwm_close_target);
    hwm_close_target=0;
    if(!hwm_plane_window_selectable(view,w) || w->application->pid!=hwm_close_pid ||
       w->strip_close_pending || hwm_shelf_of(w)!=hwm_shelf || hwm_close_area(w,hwm_screen(view))<=0) return false;
    hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=now+.6; hwm_last_input=now;
    if(w->id!=g_window_manager.focused_window_id)
        EVENT_SECTION("close_focus", window_manager_focus_window_with_raise(&w->application->psn,w->id,w->ref));
    return false;
}
