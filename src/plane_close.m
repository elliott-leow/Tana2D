static bool hwm_close_recover_scroll;
static double hwm_close_target_added;
static HWMPlaneCamera hwm_close_opener_camera;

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
    // A newly launched terminal can fill the viewport or land in an empty
    // row. Only then may we go back to the window it was opened from.
    // Never pull a panned-away terminal or another display into focus.
    bool return_to_opener=false;
    if(!best && window->strip_launch_opener && window->strip_launch_space==view->sid &&
       !window->strip_offscreen && hwm_close_area(window,screen)>0 &&
       hwm_plane_scale==1 && !atomic_load(&hwm_workspace_browsing)) {
        struct window *opener=window_manager_find_window(&g_window_manager,window->strip_launch_opener);
        if(hwm_plane_window_available(opener) && opener!=window &&
           opener->application->pid==window->strip_launch_opener_pid && opener->strip_added==window->strip_launch_opener_added &&
           (!whole_app || opener->application!=window->application) && hwm_shelf_of(opener)==hwm_shelf &&
           view_find_window_node(view,opener->id)) {
            best=opener; return_to_opener=true;
        }
    }
    if(hwm_close_target==window->id) hwm_close_source=hwm_close_target=0;
    if(best) {
        hwm_close_source=window->id; hwm_close_target=best->id; hwm_close_time=hwm_now();
        hwm_close_space=view->sid; hwm_close_pid=best->application->pid;
        hwm_close_target_added=best->strip_added;
        hwm_close_opener_camera=return_to_opener && window->strip_launch_camera_valid ?
            (HWMPlaneCamera){window->strip_launch_camera.x,window->strip_launch_camera.y,1} : (HWMPlaneCamera){0};
        hwm_close_generation=atomic_load(&hwm_close_input);
        // A sibling may already have received focus and started a reveal.
        struct window *focused=window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
        hwm_close_recover_scroll=return_to_opener || (just_lost_focus && focused && focused!=window && focused!=best &&
            focused->application==window->application && (view->strip_scrolling || hwm_plane_y_scrolling));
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
       hwm_middle_protects_camera(now) || hwm_scroll_pan_active(now) ||
       __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) || hwm_plane_gesture.active ||
       menu_focus_suppressed() || hwm_paused || hwm_suspended || hwm_overview_active) {
        hwm_close_source=hwm_close_target=0;
        return false;
    }
    if(hwm_close_source || now-hwm_close_time<=.04) return true;
    struct window *w=window_manager_find_window(&g_window_manager,hwm_close_target);
    hwm_close_target=0;
    if(!hwm_plane_window_available(w) || w->application->pid!=hwm_close_pid || w->strip_added!=hwm_close_target_added ||
       !view_find_window_node(view,w->id) || hwm_shelf_of(w)!=hwm_shelf) return false;
    bool visible=!w->strip_offscreen && hwm_close_area(w,hwm_screen(view))>0;
    bool can_reveal=hwm_plane_scale==1 && !atomic_load(&hwm_workspace_browsing);
    if(!visible && (!hwm_close_recover_scroll || !can_reveal)) return false;
    // An app can focus an offscreen sibling just before reporting the
    // close. Its reveal may still be moving the camera. The focus guard
    // below suppresses the next reveal, so finish on the chosen neighbor.
    if(!hwm_camera_animating && can_reveal) {
        HWMPlaneCamera current=hwm_view_camera(view,now),next;
        CGRect bounds=hwm_bounds(view);
        HWMPlaneRect target={w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
        HWMPlaneRect viewport={0,0,bounds.size.width,bounds.size.height};
        bool reveal=hwm_plane_reveal(current,target,viewport,&next);
        // Nearest-edge reveal shifts the entire row when the opener is
        // shorter than the terminal. Reuse the original framing only if
        // the opener still fits there after a resize or display change.
        if(hwm_close_opener_camera.scale==1 &&
           CGRectContainsRect(CGRectMake(hwm_close_opener_camera.x,hwm_close_opener_camera.y,viewport.width,viewport.height),
                              CGRectMake(target.x,target.y,target.width,target.height))) {
            next=hwm_close_opener_camera;
            reveal=current.x!=next.x || current.y!=next.y;
        }
        if(reveal || view->strip_scrolling || hwm_plane_y_scrolling)
            hwm_plane_transition_to(view,next.x,next.y,current.scale,true);
        else if(!visible) return false;
    }
    if(!visible) {
        // Wait for a presented frame before directing typing to this window.
        hwm_close_target=w->id;
        return true;
    }
    hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=now+.6; hwm_last_input=now;
    if(w->id!=g_window_manager.focused_window_id)
        EVENT_SECTION("close_focus", window_manager_focus_window_with_raise(&w->application->psn,w->id,w->ref));
    return false;
}
