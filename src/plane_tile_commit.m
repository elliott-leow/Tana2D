/* Accepting a split. Every column is assigned at once and animates there;
 * windows the new block would cover move to the nearest free place, as a new
 * window would, so nothing is left hidden behind the group. The transaction
 * then outlives the pointer session while applications settle their sizes:
 * if one cannot become narrow enough, everything returns to where it was
 * before the drag rather than being left overlapping half-done. */
#define HWM_TILE_RESTORE_MAX 16
typedef struct { uint32_t id; HWMPlaneRect rect; } HWMTileRestore;
static struct {
    bool active;
    double began;
    HWMPlaneTilePlan plan;
    HWMTileRestore restore[HWM_TILE_RESTORE_MAX];
    size_t restore_count;
} hwm_tile_split;
static HWMPlaneRect hwm_tile_world_rect(struct window *w)
{
    return (HWMPlaneRect){w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
}
static void hwm_tile_assign(struct window *w,HWMPlaneRect r)
{
    w->strip_world_x=r.x; w->strip_world_y=r.y;
    w->strip_width=r.width; w->strip_height=r.height;
    w->strip_full_width=false;
    w->strip_native_move_pending=false; w->strip_native_resize_pending=false;
    w->strip_transform_dirty=true;
}
static void hwm_tile_remember(uint32_t id,HWMPlaneRect rect)
{
    if(hwm_tile_split.restore_count<HWM_TILE_RESTORE_MAX)
        hwm_tile_split.restore[hwm_tile_split.restore_count++]=(HWMTileRestore){id,rect};
}
static bool hwm_tile_in_plan(const HWMPlaneTilePlan *plan,uint32_t id)
{
    for(size_t i=0;i<plan->count;i++) if(plan->ids[i]==id) return true;
    return false;
}
/* Move every other window the block covers to its nearest free place. */
static void hwm_tile_make_room(struct view *view,const HWMPlaneTilePlan *plan)
{
    HWMPlaneRect b=plan->block;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!w || !w->strip_initialized || w->strip_close_ghost || w->strip_close_pending ||
           hwm_workflow_tab_hidden(w) || hwm_tile_in_plan(plan,w->id)) continue;
        double x=fmin(w->strip_world_x+w->strip_width,b.x+b.width)-fmax(w->strip_world_x,b.x);
        double y=fmin(w->strip_world_y+w->strip_height,b.y+b.height)-fmax(w->strip_world_y,b.y);
        if(x<=2 || y<=2 || hwm_tile_split.restore_count>=HWM_TILE_RESTORE_MAX) continue;
        hwm_tile_remember(w->id,hwm_tile_world_rect(w));
        double fx=w->strip_world_x,fy=w->strip_world_y;
        hwm_plane_find_free(view,w,&fx,&fy,w->strip_width,w->strip_height);
        w->strip_world_x=fx; w->strip_world_y=fy; w->strip_transform_dirty=true;
    }
}
static bool hwm_tile_commit(struct view *view,struct window *moving)
{
    if(!view || !moving || !hwm_tile_offer.armed || hwm_tile_offer.moving!=moving->id) return false;
    HWMPlaneTilePlan plan=hwm_tile_offer.plan;
    struct window *members[HWM_PLANE_SPLIT_MAX];
    for(size_t i=0;i<plan.count;i++) {
        members[i]=window_manager_find_window(&g_window_manager,plan.ids[i]);
        // A window that closed or left the plane while held: never tile a stale preview.
        if(!members[i] || !hwm_plane_split_member(view,members[i])) { hwm_tile_reason="target-gone"; return false; }
    }
    memset(&hwm_tile_split,0,sizeof(hwm_tile_split));
    hwm_tile_split.active=true; hwm_tile_split.began=hwm_now(); hwm_tile_split.plan=plan;
    for(size_t i=0;i<plan.count;i++) {
        // The held window goes back to where the drag began, as if nothing happened.
        HWMPlaneRect before=members[i]==moving ?
            (HWMPlaneRect){hwm_drag_world_start.x,hwm_drag_world_start.y,moving->strip_width,moving->strip_height} :
            hwm_tile_world_rect(members[i]);
        hwm_tile_remember(members[i]->id,before);
        (void)hwm_ax_cancel_resize(members[i]->id);
        hwm_tile_assign(members[i],plan.slots[i]);
    }
    hwm_tile_make_room(view,&plan);
    hwm_tile_reason="tiled";
    return true;
}
static bool hwm_drag_snap_commit(struct view *view,struct window *window)
{
    if(hwm_snap_free) return false;
    CGPoint target;
    if(hwm_tile_offer.armed && hwm_tile_offer.moving==window->id) {
        if(hwm_tile_commit(view,window)) { ++hwm_snap_commits; hwm_haptic(1); return true; }
        return false; // Never substitute a different operation for a stale preview.
    }
    if((hwm_snap_window==window->id && hwm_snap_contact_count && (target=hwm_snap_point,true)) ||
       hwm_drag_snap_target(view,window,&target)) {
        bool accepted=(target.x==window->strip_world_x && target.y==window->strip_world_y) ||
                      hwm_drag_present_plane(view,window,target,false,NULL);
        if(accepted) { ++hwm_snap_commits; hwm_haptic(1); }
    }
    return false;
}
/* The group comes forward together, the held window in front. */
static void hwm_tile_raise_group(void)
{
    HWMPlaneTilePlan *plan=&hwm_tile_split.plan;
    for(size_t i=0;i<plan->count;i++) if(i!=plan->moving) (void)scripting_addition_order_window(plan->ids[i],1,0);
    if(plan->count) (void)scripting_addition_order_window(plan->ids[plan->moving],1,0);
}
static bool hwm_tile_split_tick(struct view *view,double now)
{
    if(!hwm_tile_split.active) return false;
    HWMPlaneTilePlan plan=hwm_tile_split.plan;
    struct window *members[HWM_PLANE_SPLIT_MAX];
    for(size_t i=0;i<plan.count;i++) {
        struct window *w=members[i]=window_manager_find_window(&g_window_manager,plan.ids[i]);
        if(!view || !w || !view_find_window_node(view,w->id) || w->strip_close_pending ||
           hwm_drag_window==w->id || hwm_edge_window==w->id || hwm_paused) { hwm_tile_split.active=false; return false; }
        // A new user placement owns the geometry; never roll it back.
        if(fabs(w->strip_world_x-plan.slots[i].x)>.5 || fabs(w->strip_world_y-plan.slots[i].y)>.5) { hwm_tile_split.active=false; return false; }
    }
    if(now-hwm_tile_split.began<.65) return true;
    for(size_t i=0;i<plan.count;i++) {
        if(members[i]->strip_size_pending || hwm_resize_busy(members[i])) return true;
#ifdef HWM_NATIVE_ZOOM
        if(hwm_zoom_native_busy(members[i]->id)) return true;
#endif
    }
    struct window *refused=NULL;
    for(size_t i=0;i<plan.count;i++) {
        CGRect a=CGRectNull;
        if(SLSGetWindowBounds(g_connection,members[i]->id,&a)!=kCGErrorSuccess) {
            if(now-hwm_tile_split.began<2) return true;
            hwm_tile_split.active=false; return false;
        }
        if(!isfinite(a.size.width) || !isfinite(a.size.height) || a.size.width<=0 || a.size.height<=0) { hwm_tile_split.active=false; return false; }
        if(!refused && (a.size.width>plan.slots[i].width+1 || a.size.height>plan.slots[i].height+1)) refused=members[i];
    }
    hwm_tile_split.active=false;
    if(!refused) return false;
    for(size_t i=0;i<hwm_tile_split.restore_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,hwm_tile_split.restore[i].id);
        if(w && view_find_window_node(view,w->id)) hwm_tile_assign(w,hwm_tile_split.restore[i].rect);
    }
    hwm_layout(view,true);
    const char *name=refused->application && refused->application->name ? refused->application->name : "An app";
    hwm_hud([NSString stringWithFormat:@"%s can't get that narrow, so the windows were put back",name]);
    return true;
}
