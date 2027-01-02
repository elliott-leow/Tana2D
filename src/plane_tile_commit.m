/* Accepting a split. Every column is assigned at once and animates there;
 * windows the new block would cover are pushed aside as solid things would
 * be (plane_push.h), so nothing is left hidden behind the group. The
 * transaction then outlives the pointer session while applications settle
 * their sizes: if one cannot become narrow enough, everything returns to
 * where it was before the drag rather than being left overlapping half-done. */
#include "plane_push.h"
#ifndef HWM_TILE_RESTORE_MAX
#define HWM_TILE_RESTORE_MAX 96
#endif
typedef struct { uint32_t id; pid_t pid; HWMPlaneRect rect,assigned; bool full_width; } HWMTileRestore;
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
    w->strip_native_move_pending=w->strip_native_move_confirmed=false; w->strip_native_resize_pending=false;
    w->strip_transform_dirty=true;
}
static void hwm_tile_remember(uint32_t id,HWMPlaneRect rect)
{
    struct window *w=window_manager_find_window(&g_window_manager,id);
    if(w && w->application && hwm_tile_split.restore_count<HWM_TILE_RESTORE_MAX)
        hwm_tile_split.restore[hwm_tile_split.restore_count++]=(HWMTileRestore){.id=id,.pid=w->application->pid,.rect=rect,.full_width=w->strip_full_width};
}
/* Capture the assigned geometry after all pushes. Later user placements own
 * their windows and must not be overwritten by an asynchronous refusal. */
static void hwm_tile_seal_restore(void)
{
    for(size_t i=0;i<hwm_tile_split.restore_count;i++) {
        HWMTileRestore *saved=&hwm_tile_split.restore[i];
        struct window *w=window_manager_find_window(&g_window_manager,saved->id);
        if(w && w->application && w->application->pid==saved->pid) saved->assigned=hwm_tile_world_rect(w);
    }
}
static bool hwm_tile_rect_matches(HWMPlaneRect a,HWMPlaneRect b)
{
    return fabs(a.x-b.x)<=.5 && fabs(a.y-b.y)<=.5 &&
           fabs(a.width-b.width)<=.5 && fabs(a.height-b.height)<=.5;
}
/* The renderer can adopt an app's confirmed size before the split tick.
 * Mark only untouched windows before that synchronous model update, so its
 * result remains owned by the transaction without swallowing user edits. */
static bool hwm_tile_adoption_owned[HWM_TILE_RESTORE_MAX];
static bool hwm_tile_split_begin_renderer_adoption(struct view *view,struct window *window)
{
    if(!view || !window || !hwm_tile_split.active || hwm_paused) return false;
    bool member=false;
    for(size_t i=0;i<hwm_tile_split.plan.count;i++) {
        if(i>=hwm_tile_split.restore_count) return false;
        HWMTileRestore *s=&hwm_tile_split.restore[i];
        struct window *w=window_manager_find_window(&g_window_manager,s->id);
        if(!w || !w->application || w->application->pid!=s->pid || !view_find_window_node(view,w->id) ||
           w->strip_close_pending || hwm_drag_window==w->id || hwm_edge_window==w->id ||
           !hwm_tile_rect_matches(hwm_tile_world_rect(w),s->assigned)) return false;
        if(w==window) member=true;
    }
    if(!member) return false;
    for(size_t i=0;i<hwm_tile_split.restore_count;i++) {
        HWMTileRestore *s=&hwm_tile_split.restore[i];
        struct window *w=window_manager_find_window(&g_window_manager,s->id);
        hwm_tile_adoption_owned[i]=w && w->application && w->application->pid==s->pid &&
            view_find_window_node(view,w->id) && hwm_tile_rect_matches(hwm_tile_world_rect(w),s->assigned);
    }
    return true;
}
static void hwm_tile_split_end_renderer_adoption(struct view *view)
{
    for(size_t i=0;i<hwm_tile_split.restore_count;i++) if(hwm_tile_adoption_owned[i]) {
        HWMTileRestore *s=&hwm_tile_split.restore[i];
        struct window *w=window_manager_find_window(&g_window_manager,s->id);
        if(w && w->application && w->application->pid==s->pid && view_find_window_node(view,w->id)) {
            s->assigned.width=w->strip_width;
            s->assigned.height=w->strip_height;
        }
    }
}
/* The smallest rectangle holding both; an invalid one holds nothing. */
static HWMPlaneRect hwm_tile_union(HWMPlaneRect a,HWMPlaneRect b)
{
    if(!hwm_plane_rect_valid(a)) return b;
    if(!hwm_plane_rect_valid(b)) return a;
    double x=fmin(a.x,b.x),y=fmin(a.y,b.y);
    return (HWMPlaneRect){x,y,fmax(a.x+a.width,b.x+b.width)-x,fmax(a.y+a.height,b.y+b.height)-y};
}
/* Push every window that `to` would cover or crowd out of its way
 * (hwm_plane_push): `from` is where the pusher was before, the same as `to`
 * when it simply appears. The windows in `skip` are the pusher itself and are
 * neither pushed nor in the way. A split group is pushed as one block, so it
 * still fills a screen after. `remember`, when given, is told where each
 * window was before it moves. Returns how many windows moved. */
static size_t hwm_plane_push_calculate(struct view *view,HWMPlaneRect from,HWMPlaneRect to,
                                   const uint32_t *skip,size_t skip_count,void (*remember)(uint32_t,HWMPlaneRect), HWMTileEffect *effects, bool preview)
{
    size_t count=view ? hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0}) : 0;
    if(!count) return 0;
    struct window **windows=calloc(count,sizeof(*windows));
    HWMPlaneRect *rects=calloc(count,sizeof(*rects)),*blocks=calloc(count,sizeof(*blocks));
    HWMPlanePoint *to_at=calloc(count,sizeof(*to_at));
    size_t *block_of=calloc(count,sizeof(*block_of));
    size_t block_count=0,moved=0;
    bool ready=windows && rects && blocks && to_at && block_of;
    if(ready) {
        memcpy(windows,hwm_plane_split_windows,count*sizeof(*windows));
        memcpy(rects,hwm_plane_split_rects,count*sizeof(*rects));
        /* The pusher holds no column: blanked, it can neither be pushed nor
         * complete a group it is leaving. */
        for(size_t i=0;i<count;i++) for(size_t k=0;k<skip_count;k++)
            if(windows[i]->id==skip[k]) hwm_plane_split_rects[i]=(HWMPlaneRect){0,0,0,0};
        for(size_t i=0;i<count;i++) block_of[i]=SIZE_MAX;
        for(size_t i=0;i<count;i++) {
            if(block_of[i]!=SIZE_MAX || !hwm_plane_rect_valid(hwm_plane_split_rects[i])) continue;
            HWMPlaneSplit split;
            if(hwm_plane_split_find_collected(view,count,i,&split)) {
                for(size_t m=0;m<split.count;m++) if(split.members[m]<count && block_of[split.members[m]]==SIZE_MAX) block_of[split.members[m]]=block_count;
                if(block_of[i]==SIZE_MAX) block_of[i]=block_count;
                blocks[block_count++]=split.block;
            } else {
                block_of[i]=block_count;
                blocks[block_count++]=rects[i];
            }
        }
        ready=hwm_plane_push(from,to,blocks,block_count,fmax(0,view->window_gap),to_at);
    }
    for(size_t i=0;ready && i<count;i++) {
        size_t b=block_of[i];
        if(b==SIZE_MAX) continue;
        double dx=to_at[b].x-blocks[b].x,dy=to_at[b].y-blocks[b].y;
        if(fabs(dx)<=.5 && fabs(dy)<=.5) continue;
        if(preview) {
            if(moved>=HWM_TILE_EFFECT_MAX) { ready=false; break; }
            HWMPlaneRect after=rects[i]; after.x+=dx; after.y+=dy;
            effects[moved]=(HWMTileEffect){windows[i]->id,rects[i],after};
        } else {
            if(remember) remember(windows[i]->id,rects[i]);
            windows[i]->strip_world_x=rects[i].x+dx; windows[i]->strip_world_y=rects[i].y+dy;
            windows[i]->strip_transform_dirty=true;
        }
        ++moved;
    }
    free(windows); free(rects); free(blocks); free(to_at); free(block_of);
    return ready ? moved : SIZE_MAX;
}
static size_t hwm_plane_push_aside(struct view *view,HWMPlaneRect from,HWMPlaneRect to,
                                   const uint32_t *skip,size_t skip_count,void (*remember)(uint32_t,HWMPlaneRect))
{
    return hwm_plane_push_calculate(view,from,to,skip,skip_count,remember,NULL,false);
}
static bool hwm_tile_effects(struct view *view,const HWMPlaneTilePlan *plan,HWMTileEffect *effects,size_t *count)
{
    HWMPlaneRect from={0,0,0,0};
    for(size_t i=0;i<plan->count;i++) if(i!=plan->moving) {
        struct window *w=window_manager_find_window(&g_window_manager,plan->ids[i]);
        if(!w || !hwm_plane_split_member(view,w)) return false;
        from=hwm_tile_union(from,hwm_tile_world_rect(w));
    }
    size_t n=hwm_plane_push_calculate(view,from,plan->block,plan->ids,plan->count,NULL,effects,true);
    if(n==SIZE_MAX || n+plan->count>HWM_TILE_RESTORE_MAX) return false;
    HWMPlaneRect whole=plan->block;
    for(size_t i=0;i<n;i++) whole=hwm_tile_union(whole,effects[i].after);
    if(whole.width*hwm_plane_scale>16380 || whole.height*hwm_plane_scale>16380) return false;
    *count=n; return true;
}
static bool hwm_tile_commit(struct view *view,struct window *moving)
{
    if(!view || !moving || !hwm_tile_offer.armed || hwm_tile_offer.moving!=moving->id) return false;
    HWMPlaneTilePlan plan=hwm_tile_offer.plan;
    struct window *members[HWM_PLANE_SPLIT_MAX];
    for(size_t i=0;i<plan.count;i++) {
        members[i]=window_manager_find_window(&g_window_manager,plan.ids[i]);
        // A window that closed or left the plane while held: never tile a stale preview.
        if(!members[i] || !members[i]->application || members[i]->application->pid!=hwm_tile_offer.member_pid[i] ||
           !hwm_plane_split_member(view,members[i])) { hwm_tile_reason="target-gone"; return false; }
        if(i!=plan.moving && !hwm_tile_rect_matches(hwm_tile_world_rect(members[i]),hwm_tile_offer.member_before[i])) {
            hwm_tile_reason="preview-changed"; return false;
        }
    }
    HWMTileEffect current[HWM_TILE_EFFECT_MAX]; size_t current_count=0;
    if(!hwm_tile_effects(view,&plan,current,&current_count) || current_count!=hwm_tile_offer.effect_count) {
        hwm_tile_reason="preview-changed"; return false;
    }
    for(size_t i=0;i<current_count;i++) if(current[i].id!=hwm_tile_offer.effects[i].id ||
        memcmp(&current[i].before,&hwm_tile_offer.effects[i].before,sizeof(HWMPlaneRect)) ||
        memcmp(&current[i].after,&hwm_tile_offer.effects[i].after,sizeof(HWMPlaneRect))) {
        hwm_tile_reason="preview-changed"; return false;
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
    for(size_t i=0;i<current_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,current[i].id);
        if(w) { hwm_tile_remember(w->id,current[i].before); w->strip_world_x=current[i].after.x; w->strip_world_y=current[i].after.y; w->strip_transform_dirty=true; }
    }
    hwm_tile_seal_restore();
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
        if(!view || !w || !w->application || i>=hwm_tile_split.restore_count ||
           hwm_tile_split.restore[i].id!=w->id || hwm_tile_split.restore[i].pid!=w->application->pid ||
           !view_find_window_node(view,w->id) || w->strip_close_pending ||
           hwm_drag_window==w->id || hwm_edge_window==w->id || hwm_paused) { hwm_tile_split.active=false; return false; }
        // A new user placement owns the geometry; never roll it back.
        if(!hwm_tile_rect_matches(hwm_tile_world_rect(w),hwm_tile_split.restore[i].assigned)) { hwm_tile_split.active=false; return false; }
    }
#ifdef HWM_NATIVE_ZOOM
    // Verified native handoffs already compared the projected and actual
    // frames. A successful split can be used again straight away, without
    // another round of synchronous bounds queries or a fixed cooldown.
    bool landed=hwm_plane_scale==1 && !hwm_camera_animating;
    for(size_t i=0;landed && i<plan.count;i++) {
        struct window *w=members[i];
        landed=w->strip_native_verified_at>=hwm_tile_split.began && w->strip_native_verified_epoch==atomic_load(&hwm_zoom_epoch) &&
               !w->strip_transform_dirty && !w->strip_plane_scaled && !w->strip_size_pending && !w->strip_native_resize_pending &&
               fabs(w->frame.size.width-plan.slots[i].width)<=1 && fabs(w->frame.size.height-plan.slots[i].height)<=1;
    }
    if(landed) { hwm_tile_split.active=false; return false; }
#endif
    if(hwm_camera_animating || now-hwm_tile_split.began<.65) return true;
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
        HWMTileRestore *saved=&hwm_tile_split.restore[i];
        struct window *w=window_manager_find_window(&g_window_manager,saved->id);
        if(w && w->application && w->application->pid==saved->pid && view_find_window_node(view,w->id) &&
           hwm_tile_rect_matches(hwm_tile_world_rect(w),saved->assigned)) {
            hwm_tile_assign(w,saved->rect);
            w->strip_full_width=saved->full_width;
        }
    }
    hwm_layout(view,true);
    const char *name=refused->application && refused->application->name ? refused->application->name : "An app";
    hwm_hud([NSString stringWithFormat:@"%s can't get that narrow, so the windows were put back",name]);
    return true;
}
