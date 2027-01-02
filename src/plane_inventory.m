/* Read all planes on the model loop in one pass, with no AX reads, window
 * titles, Space creation, or activation of another display. */
static HWMPlaneCamera hwm_report_camera(struct view *view)
{
    if(!view) return (HWMPlaneCamera){0,0,1};
    if(view->sid==hwm_space)
        return (HWMPlaneCamera){view->strip_offset+hwm_rubber,hwm_plane_y,hwm_plane_scale};
    return hwm_view_camera(view,0); // A kept plane has no running animation.
}

static NSDictionary *hwm_planes_snapshot(void)
{
    NSMutableArray *planes=[NSMutableArray array];
    for(int i=0;i<hwm_planes.count;i++) {
        HWMDisplayPlane *p=&hwm_planes.plane[i];
        struct view *view=table_find(&g_space_manager.view,&p->space);
        bool managed=view && view->layout==VIEW_STRIP;
        HWMPlaneCamera camera=hwm_report_camera(view);
        NSMutableArray *windows=[NSMutableArray array];
        if(managed) for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) {
            for(int j=0;j<n->window_count;j++) {
                struct window *w=window_manager_find_window(&g_window_manager,n->window_list[j]);
                if(!w || !w->application || w->strip_close_ghost) continue;
                [windows addObject:@{@"id":@(w->id),@"pid":@(w->application->pid),
                    @"world":@{@"x":@(w->strip_world_x),@"y":@(w->strip_world_y),
                               @"width":@(w->strip_width),@"height":@(w->strip_height)}}];
            }
        }
        [planes addObject:@{@"display":@(p->display),@"space":@(p->space),@"visible":@(p->visible),
            @"managed":@(managed),@"camera":@{@"x":@(camera.x),@"y":@(camera.y),@"scale":@(camera.scale)},
            @"windows":windows}];
    }
    return @{@"active_space":@(hwm_space),@"planes":planes};
}
