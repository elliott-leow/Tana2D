/* Tile windows on screen: the windows being looked at become one group of
 * equal columns that fills the screen, without any dragging. Those are the
 * windows with at least HWM_GATHER_SHARE of their area on screen, and the
 * focused window whenever any of it shows, in the left-to-right order they
 * already have; when more would fit than HWM_PLANE_SPLIT_MAX (or than stay
 * HWM_PLANE_SPLIT_MIN_WIDTH wide), the ones showing most are taken. At 100%
 * the group is the screen being looked at; zoomed out it forms around the
 * middle of the view and the camera goes to it at 100%. Everything else is
 * as for a dragged tile: covered windows are pushed aside, an
 * application that refuses its column puts everything back, and undo
 * restores the arrangement. */
#define HWM_GATHER_SHARE .35
static void hwm_plane_tile_screen(struct view *view)
{
    if(!view || hwm_paused || hwm_suspended || hwm_drag_window || hwm_edge_window) return;
    // Applications are still taking their columns from the last tile: say so rather than do nothing.
    if(hwm_tile_split.active) { hwm_hud(@"Still tiling — try again in a moment"); return; }
    double now=hwm_now(),scale=hwm_plane_scale;
    CGRect bounds=hwm_bounds(view);
    if(!(scale>0) || bounds.size.width<=0 || bounds.size.height<=0) return;
    HWMPlaneRect seen={hwm_offset(view,now),hwm_plane_camera_y(now),bounds.size.width/scale,bounds.size.height/scale};
    double gap=fmax(0,view->window_gap);
    size_t most=HWM_PLANE_SPLIT_MAX;
    while(most>1 && floor((bounds.size.width-gap*(double)(most-1))/(double)most)<HWM_PLANE_SPLIT_MIN_WIDTH) --most;
    struct window *chosen[HWM_PLANE_SPLIT_MAX]; double shown[HWM_PLANE_SPLIT_MAX]; size_t count=0; bool fixed=false;
    struct window *focused=window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
    size_t eligible=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_split_shown(w) || !(w->strip_width>0) || !(w->strip_height>0)) continue;
        // A display handoff can list one id twice. Never assign it two slots.
        size_t k=0;
        while(k<count && chosen[k]!=w) ++k;
        if(k<count) continue;
        if(hwm_group_tile_selected() && !hwm_group_is_marked(w->id)) continue;
        double x=fmin(w->strip_world_x+w->strip_width,seen.x+seen.width)-fmax(w->strip_world_x,seen.x);
        double y=fmin(w->strip_world_y+w->strip_height,seen.y+seen.height)-fmax(w->strip_world_y,seen.y);
        if(!hwm_group_tile_selected() && (x<=0 || y<=0)) continue;
        double share=hwm_group_tile_selected() ? 1 : x*y/(w->strip_width*w->strip_height);
        if(share<HWM_GATHER_SHARE && w!=focused) continue;
        if(!window_check_flag(w,WINDOW_RESIZABLE)) {
            if(hwm_group_tile_selected()) { hwm_hud(@"A selected window cannot be resized"); return; }
            fixed=true; continue;
        }
        if(hwm_group_tile_selected() && ++eligible>most) { hwm_hud(@"Too many selected windows to tile on this screen"); return; }
        if(w==focused) share=2; // Always among those taken.
        // Keep the `most` that show most.
        size_t at=count;
        if(count==most) {
            at=0;
            for(size_t k=1;k<count;k++) if(shown[k]<shown[at]) at=k;
            if(shown[at]>=share) continue;
        } else ++count;
        chosen[at]=w; shown[at]=share;
    }
    if(count<2) {
        hwm_hud(fixed ? @"Fixed-size windows can't be tiled" : @"Bring two or more windows on screen to tile them");
        return;
    }
    // Left to right as they are; one above another keeps top first.
    for(size_t i=1;i<count;i++) for(size_t k=i;k>0;k--) {
        struct window *a=chosen[k-1],*b=chosen[k];
        double ax=a->strip_world_x+a->strip_width*.5,bx=b->strip_world_x+b->strip_width*.5;
        if(ax<bx || (ax==bx && a->strip_world_y<=b->strip_world_y)) break;
        chosen[k-1]=b; chosen[k]=a;
    }
    HWMPlaneRect block={round(seen.x+(seen.width-bounds.size.width)*.5),round(seen.y+(seen.height-bounds.size.height)*.5),
                        bounds.size.width,bounds.size.height};
    HWMPlaneTilePlan plan;
    if(!hwm_plane_split_plan(block,count,0,gap,&plan)) { hwm_hud(@"The screen is too small to tile these windows"); return; }
    HWMPlaneRect from={0,0,0,0}; // The group spreads out from where its windows were.
    for(size_t i=0;i<count;i++) {
        plan.ids[i]=chosen[i]->id;
        if(chosen[i]==focused) plan.moving=i; // Raised last, so it stays in front.
        from=hwm_tile_union(from,hwm_tile_world_rect(chosen[i]));
    }
    /* Calculate every displacement before changing anything. If the push
     * cannot be calculated or fully rolled back, decline the operation. */
    HWMTileEffect effects[HWM_TILE_EFFECT_MAX];
    if(hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0})<count) {
        hwm_hud(@"Unable to tile these windows"); return;
    }
    size_t effect_count=hwm_plane_push_calculate(view,from,plan.block,plan.ids,plan.count,NULL,effects,true);
    if(effect_count==SIZE_MAX) { hwm_hud(@"Unable to tile these windows"); return; }
    if(effect_count+count>HWM_TILE_RESTORE_MAX) {
        hwm_hud(@"Too many windows to tile safely"); return;
    }
    hwm_plane_pointer_finish(false);
    hwm_undo_capture();
    memset(&hwm_tile_split,0,sizeof(hwm_tile_split));
    hwm_tile_split.active=true; hwm_tile_split.began=now; hwm_tile_split.plan=plan;
    for(size_t i=0;i<count;i++) {
        hwm_tile_remember(chosen[i]->id,hwm_tile_world_rect(chosen[i]));
        (void)hwm_ax_cancel_resize(chosen[i]->id);
        hwm_tile_assign(chosen[i],plan.slots[i]);
    }
    for(size_t i=0;i<effect_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,effects[i].id);
        if(w) {
            hwm_tile_remember(w->id,effects[i].before);
            w->strip_world_x=effects[i].after.x; w->strip_world_y=effects[i].after.y;
            w->strip_transform_dirty=true;
        }
    }
    hwm_tile_seal_restore();
    hwm_layout(view,true);
    hwm_tile_raise_group();
    hwm_plane_transition_to(view,block.x,block.y,1,true);
    hwm_haptic(1);
    hwm_hud([NSString stringWithFormat:@"Tiled %zu windows",count]);
    hwm_wake();
}
