#include "plane_tile_intent.h"
/* Dropping a held window onto another tiles them side by side across one
 * screen (plane_tile_geometry.h). The pointer chooses: the window under it is
 * the target, and the half of that window it is over is the side the held
 * window takes. Over a split group the pointer picks the column boundary
 * nearest it: a third window joins as a third column, and a member dragged
 * over its partner trades places with it. The offer appears once the pointer
 * pauses over the target (plane_tile_intent.h) and shows every resulting
 * column; release accepts exactly what is shown. */
static struct {
    uint32_t moving;
    HWMPlanePoint grab;     // Pointer less the held window's origin, in world points.
    bool grab_known,armed;
    HWMPlaneTileIntent intent;
    uint64_t target;
    long index;
    HWMPlaneTilePlan plan;
} hwm_tile_offer={.index=-1};
static const char *hwm_tile_reason="idle";
static void hwm_tile_reset(void) { memset(&hwm_tile_offer,0,sizeof(hwm_tile_offer)); hwm_tile_offer.index=-1; }
/* While an offer is shown the held window follows the pointer exactly:
 * docking magnets would only drag it away from what the pointer aims at. */
static bool hwm_tile_holding(uint32_t wid) { return wid && hwm_tile_offer.armed && hwm_tile_offer.moving==wid; }
static void hwm_tile_withdraw(const char *reason)
{
    hwm_tile_reason=reason; hwm_tile_offer.armed=false;
}

typedef struct {
    uint64_t key;
    HWMPlaneRect area,block;    // What the pointer is over; where the columns go.
    size_t count;               // Windows other than the held one, left to right.
    long own;                   // The held window's column, when this is its own group; else -1.
    struct window *others[HWM_PLANE_SPLIT_MAX];
    HWMPlaneRect rects[HWM_PLANE_SPLIT_MAX];
} HWMTileTarget;
#define HWM_TILE_GROUP_KEY (1ULL<<63)

/* The target under world point p: a split group (including the held window's
 * own, counted at the column it left) or a lone window. The target already
 * offered keeps a little extra reach so a pointer resting on its edge does not
 * flicker; otherwise the smallest target under the pointer wins. */
static bool hwm_tile_target(struct view *view,struct window *moving,HWMPlanePoint p,HWMTileTarget *out)
{
    HWMPlaneRect origin={hwm_drag_world_start.x,hwm_drag_world_start.y,moving->strip_width,moving->strip_height};
    size_t count=hwm_plane_split_collect(view,moving,origin);
    CGRect bounds=hwm_bounds(view);
    double reach_x=bounds.size.width,reach_y=bounds.size.height,margin=12/hwm_plane_scale;
    double best=INFINITY; bool found=false;
    for(size_t i=0;i<count;i++) {
        struct window *w=hwm_plane_split_windows[i];
        HWMPlaneRect r=hwm_plane_split_rects[i];
        // No block reaches further than a screen from its members.
        if(p.x<r.x-reach_x || p.x>r.x+r.width+reach_x || p.y<r.y-reach_y || p.y>r.y+r.height+reach_y) continue;
        HWMTileTarget candidate={0};
        HWMPlaneSplit split;
        if(hwm_plane_split_find(hwm_plane_split_rects,count,i,reach_x,reach_y,fmax(0,view->window_gap),&split)) {
            if(split.members[0]!=i) continue; // Each group once, from its first column.
            candidate.key=HWM_TILE_GROUP_KEY|hwm_plane_split_windows[split.members[0]]->id;
            candidate.area=candidate.block=split.block; candidate.own=-1;
            for(size_t m=0;m<split.count;m++) {
                struct window *member=hwm_plane_split_windows[split.members[m]];
                if(member==moving) { candidate.own=(long)m; continue; }
                candidate.others[candidate.count]=member;
                candidate.rects[candidate.count++]=hwm_plane_split_rects[split.members[m]];
            }
        } else {
            if(w==moving) continue;
            candidate.key=w->id; candidate.area=r; candidate.count=1; candidate.own=-1;
            candidate.others[0]=w; candidate.rects[0]=r;
        }
        bool current=candidate.key==hwm_tile_offer.intent.target;
        double grow=current ? margin : 0;
        HWMPlaneRect a=candidate.area;
        if(p.x<a.x-grow || p.x>a.x+a.width+grow || p.y<a.y-grow || p.y>a.y+a.height+grow) continue;
        double size=a.width*a.height;
        if(!current && size>=best) continue;
        best=size; *out=candidate; found=true;
        if(current) break; // Nothing outranks a target still under the pointer.
    }
    if(found && !(out->key&HWM_TILE_GROUP_KEY)) {
        double now=hwm_now();
        HWMPlaneRect viewport={hwm_offset(view,now),hwm_plane_camera_y(now),
                               bounds.size.width/hwm_plane_scale,bounds.size.height/hwm_plane_scale};
        // At full scale the block is the viewport, independent of its neighbours.
        if(hwm_plane_scale==1) return hwm_plane_split_block(out->rects[0],viewport,1,&out->block);
        // Every window but the pair: what the block would make move aside.
        static HWMPlaneRect *around; static size_t room;
        if(count>room) {
            HWMPlaneRect *grown=realloc(around,count*sizeof(*grown));
            if(grown) { around=grown; room=count; }
        }
        size_t others=0;
        for(size_t i=0;i<count && others<room;i++)
            if(hwm_plane_split_windows[i]!=moving && hwm_plane_split_windows[i]!=out->others[0])
                around[others++]=hwm_plane_split_rects[i];
        if(!hwm_plane_split_block_among(out->rects[0],viewport,hwm_plane_scale,around,others,
                                        fmax(0,view->window_gap),&out->block)) return false;
    }
    return found;
}
/* The arrangement the pointer at p asks for over `target`. */
static bool hwm_tile_plan_for(struct view *view,struct window *moving,const HWMTileTarget *target,HWMPlanePoint p,HWMPlaneTilePlan *plan,long *index)
{
    long held=target->key==hwm_tile_offer.target ? hwm_tile_offer.index : -1;
    *index=(long)hwm_plane_split_index(target->rects,target->count,p.x,held);
    if(target->count+1>HWM_PLANE_SPLIT_MAX) { hwm_tile_reason="too-many-columns"; return false; }
    if(!window_check_flag(moving,WINDOW_RESIZABLE)) { hwm_tile_reason="fixed-size"; return false; }
    for(size_t i=0;i<target->count;i++) if(!window_check_flag(target->others[i],WINDOW_RESIZABLE)) { hwm_tile_reason="fixed-size"; return false; }
    if(!hwm_plane_split_plan(target->block,target->count+1,(size_t)*index,fmax(0,view->window_gap),plan)) { hwm_tile_reason="columns-too-narrow"; return false; }
    for(size_t i=0,j=0;i<plan->count;i++) plan->ids[i]=i==plan->moving ? moving->id : target->others[j++]->id;
    return true;
}
/* A plan's columns on screen. Only the block's corner follows the camera:
 * the columns are rounded from the block alone, so a camera resting between
 * points (an edge pan zoomed out) moves the proposal without changing what
 * is drawn. Rounded from the camera, columns and gaps took turns gaining a
 * point, and every such frame repainted a screen-sized surface. */
static void hwm_tile_screen_slots(struct view *view,const HWMPlaneTilePlan *plan,CGRect *slots,char (*labels)[HWM_PREVIEW_LABEL])
{
    CGRect bounds=hwm_bounds(view);
    double now=hwm_now(),x=hwm_offset(view,now),y=hwm_plane_camera_y(now),s=hwm_plane_scale;
    HWMPlaneRect b=plan->block;
    double ox=round(bounds.origin.x+(b.x-x)*s),oy=round(bounds.origin.y+(b.y-y)*s);
    for(size_t i=0;i<plan->count;i++) {
        HWMPlaneRect r=plan->slots[i];
        slots[i]=CGRectMake(ox+round((r.x-b.x)*s),oy+round((r.y-b.y)*s),round(r.width*s),round(r.height*s));
        struct window *w=window_manager_find_window(&g_window_manager,plan->ids[i]);
        const char *name=w && w->application && w->application->name ? w->application->name : "";
        // Ordinary ASCII app names need no Foundation objects.
        size_t len=0;
        while(len<sizeof(labels[i]) && name[len] && (unsigned char)name[len]<128) ++len;
        if(len<sizeof(labels[i]) && !name[len]) { memcpy(labels[i],name,len+1); continue; }
        // Cut on a whole character: half of one made the name unreadable, and the slot showed none.
        NSString *text=@(name) ?: @"";
        labels[i][0]=0;
        while(text.length && ![text getCString:labels[i] maxLength:sizeof(labels[i]) encoding:NSUTF8StringEncoding])
            text=[text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:text.length-1].location];
    }
}
/* Paint the neighbouring choice ahead. Changing the insertion index by
 * one swaps two labels. The columns and the camera sample are identical. */
static void hwm_tile_show(struct view *view,const HWMPlaneTilePlan *plan,HWMPlanePoint p)
{
    CGRect slots[HWM_PLANE_SPLIT_MAX];
    char labels[HWM_PLANE_SPLIT_MAX][HWM_PREVIEW_LABEL]={0};
    hwm_tile_screen_slots(view,plan,slots,labels);
    hwm_preview_split_show(slots,plan->count,plan->moving,labels);
    if(plan->count<2) return;
    size_t at=plan->moving;
    HWMPlaneRect slot=plan->slots[at];
    bool right=at==0 || (at+1<plan->count && p.x>=slot.x+slot.width*.5);
    size_t next=right ? at+1 : at-1;
    char tmp[HWM_PREVIEW_LABEL];
    memcpy(tmp,labels[at],sizeof(tmp));
    memcpy(labels[at],labels[next],sizeof(tmp));
    memcpy(labels[next],tmp,sizeof(tmp));
    hwm_preview_split_ahead(slots,plan->count,next,labels);
}
static bool hwm_tile_same_plan(const HWMPlaneTilePlan *a,const HWMPlaneTilePlan *b)
{
    if(a->count!=b->count || a->moving!=b->moving) return false;
    /* The same columns for the same windows. Where the block sits does not
     * count: at 100% it follows the camera, and an edge pan moved it every
     * frame, with a haptic tick each time. */
    for(size_t i=0;i<a->count;i++)
        if(a->ids[i]!=b->ids[i] ||
           fabs((a->slots[i].x-a->slots[0].x)-(b->slots[i].x-b->slots[0].x))>.5 ||
           fabs((a->slots[i].y-a->slots[0].y)-(b->slots[i].y-b->slots[0].y))>.5 ||
           fabs(a->slots[i].width-b->slots[i].width)>.5 || fabs(a->slots[i].height-b->slots[i].height)>.5) return false;
    return true;
}
static bool hwm_tile_preview(struct view *view,struct window *window,CGPoint raw)
{
    if(!view || !window || hwm_drag_window!=window->id) { hwm_tile_withdraw("idle"); return false; }
    if(hwm_tile_offer.moving!=window->id) { hwm_tile_reset(); hwm_tile_offer.moving=window->id; }
    if(hwm_snap_free) {
        // Command or Escape: place freely. Letting go of Command offers again after a fresh pause.
        hwm_tile_offer.intent.armed=false; hwm_tile_offer.intent.target=0;
        hwm_tile_withdraw("declined"); return false;
    }
    double now=hwm_now();
    bool down=!hwm_drag_native_finishing && (hwm_drag_pointer_generation ?
        hwm_pointer_sample_generation_is_active(hwm_drag_pointer_generation) : !atomic_load(&hwm_drag_release_pending));
    if(!down || hwm_tile_offer.intent.released) {
        // What is offered at release is what lands; late native frames change nothing.
        hwm_plane_tile_intent_update(&hwm_tile_offer.intent,now,0,0,0,false);
        return hwm_tile_offer.armed;
    }
    if(!hwm_tile_offer.grab_known) {
        CGRect bounds=hwm_bounds(view);
        double scale=hwm_drag_scale>0 ? hwm_drag_scale : hwm_plane_scale;
        hwm_tile_offer.grab=(HWMPlanePoint){hwm_drag_camera_x+(hwm_drag_pointer_origin.x-bounds.origin.x)/scale-hwm_drag_world_origin.x,
                                            hwm_drag_camera_y+(hwm_drag_pointer_origin.y-bounds.origin.y)/scale-hwm_drag_world_origin.y};
        hwm_tile_offer.grab_known=isfinite(hwm_tile_offer.grab.x) && isfinite(hwm_tile_offer.grab.y);
        if(!hwm_tile_offer.grab_known) { hwm_tile_withdraw("no-pointer"); return false; }
    }
    HWMPlanePoint p={raw.x+hwm_tile_offer.grab.x,raw.y+hwm_tile_offer.grab.y};
    HWMTileTarget target; HWMPlaneTilePlan plan; long index=-1;
    bool found=hwm_tile_target(view,window,p,&target);
    if(!found) hwm_tile_reason="no-target";
    else if(!hwm_tile_plan_for(view,window,&target,p,&plan,&index)) found=false;
    /* A member over its own column returns to it only when it is brought
     * back close to its place. Its group fills the screen at 100%, so taken
     * as "return" everywhere over its column, a member could never be put
     * down anywhere else on screen. Elsewhere it is placed freely. */
    if(found && target.own>=0 && index==target.own) {
        HWMPlaneRect slot=plan.slots[plan.moving];
        if(hypot(raw.x-slot.x,raw.y-slot.y)>fmax(48/hwm_plane_scale,.25*slot.width)) { found=false; hwm_tile_reason="free"; }
    }
    /* Windows sliding under a still pointer while the camera edge-pans are a
     * sweep, not a pause over a target. */
    if(now-hwm_drag_edge_panned_at<.05 && !hwm_tile_offer.intent.armed) hwm_tile_offer.intent.quiet_since=now;
    bool armed=hwm_plane_tile_intent_update(&hwm_tile_offer.intent,now,p.x*hwm_plane_scale,p.y*hwm_plane_scale,found?target.key:0,true);
    hwm_tile_offer.target=found ? target.key : 0;
    hwm_tile_offer.index=found ? index : -1;
    if(!found) { hwm_tile_withdraw(hwm_tile_reason); return false; }
    if(!armed) { hwm_tile_withdraw("waiting-for-pause"); return false; }
    bool changed=!hwm_tile_offer.armed || !hwm_tile_same_plan(&plan,&hwm_tile_offer.plan);
    hwm_tile_offer.plan=plan; hwm_tile_offer.armed=true;
    hwm_tile_reason="offering";
    if(changed) hwm_haptic(0);
    hwm_drag_snap_reset();
    hwm_tile_show(view,&plan,p);
    return true;
}
