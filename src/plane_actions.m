/* Fit to screen: the window becomes exactly the usable screen at 100%. It
 * fills the screen in view when it is on it (the camera stays put), or the
 * nearest screen that holds it; zoomed out it grows along its row toward
 * open space (hwm_plane_fill_block). Windows in its way are pushed aside as
 * it grows, each away from the edge that meets it (plane_push.h). */
static void hwm_plane_maximize(struct view *view)
{
    struct window *window=hwm_action_window();
    if(!view || !window || hwm_paused || hwm_suspended) return;
#ifdef HORIZONTAL_WM_H
    hwm_reconnect_forget(window->id);
#endif
    hwm_undo_capture();
    CGRect bounds=hwm_bounds(view);
    if(!view_find_window_node(view,window->id)) {
        hwm_plane_actual_size(view);
        if(!hwm_plane_reset_transform(window)) return;
        hwm_float_to(window,bounds); hwm_wake(); return;
    }
    double now=hwm_now(),scale=hwm_plane_scale>0 ? hwm_plane_scale : 1;
    HWMPlaneRect was={window->strip_world_x,window->strip_world_y,window->strip_width,window->strip_height};
    HWMPlaneRect seen={hwm_offset(view,now),hwm_plane_camera_y(now),bounds.size.width/scale,bounds.size.height/scale};
    // The windows around, so that zoomed out it grows where it covers least.
    size_t count=hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0}),others=0;
    HWMPlaneRect *around=calloc(count ? count : 1,sizeof(*around));
    for(size_t i=0;around && i<count;i++) if(hwm_plane_split_windows[i]!=window) around[others++]=hwm_plane_split_rects[i];
    HWMPlaneRect fill;
    if(!hwm_plane_rect_valid(was) ||
       !hwm_plane_fill_block(was,seen,scale,around,others,fmax(0,view->window_gap),&fill))
        fill=(HWMPlaneRect){window->strip_world_x,window->strip_world_y,bounds.size.width,bounds.size.height};
    free(around);
    window->strip_world_x=fill.x; window->strip_world_y=fill.y;
    window->strip_width=fill.width; window->strip_height=fill.height;
    window->strip_full_width=false;
    if(hwm_plane_rect_valid(was)) (void)hwm_plane_push_aside(view,was,fill,&window->id,1,NULL);
    hwm_plane_transition_to(view,fill.x,fill.y,1,true);
    hwm_layout(view,true);
    hwm_preserve_focus_window=window->id; hwm_preserve_focus_until=hwm_now()+1;
}
