/* Selection is explicit; saved groups survive selection changes for this WM session. */
#include "plane_group_geometry.h"
#define HWM_GROUP_LIMIT 256
struct hwm_group_entry { uint32_t id, group; bool marked; };
static struct hwm_group_entry hwm_groups[HWM_GROUP_LIMIT];
static size_t hwm_group_count;
static uint32_t hwm_group_next=1;
static bool hwm_group_tiling;
static struct { uint32_t id; pid_t pid; double x,y; } hwm_group_drag[HWM_GROUP_LIMIT];
static size_t hwm_group_drag_count;
static CGPoint hwm_group_drag_origin;

static struct hwm_group_entry *hwm_group_entry(uint32_t id,bool create)
{
    for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].id==id) return &hwm_groups[i];
    if(!create || hwm_group_count==HWM_GROUP_LIMIT) return NULL;
    struct hwm_group_entry *e=&hwm_groups[hwm_group_count++];
    *e=(struct hwm_group_entry){.id=id}; return e;
}
static void hwm_group_forget(uint32_t id)
{
    for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].id==id) {
        hwm_groups[i]=hwm_groups[--hwm_group_count]; return;
    }
}
/* Entries without a selection or group carry no state and must not consume
 * the fixed-size registry after a window is deselected or ungrouped. */
static void hwm_group_prune(void)
{
    for(size_t i=0;i<hwm_group_count;) {
        if(!hwm_groups[i].marked && !hwm_groups[i].group)
            hwm_groups[i]=hwm_groups[--hwm_group_count];
        else i++;
    }
}
static NSArray *hwm_group_export(void)
{
    NSMutableArray *entries=[NSMutableArray array];
    for(size_t i=0;i<hwm_group_count;i++) {
        struct hwm_group_entry *e=&hwm_groups[i];
        struct window *w=window_manager_find_window(&g_window_manager,e->id);
        if(e->group && w && w->application)
            [entries addObject:@{@"id":@(e->id),@"pid":@(w->application->pid),@"group":@(e->group)}];
    }
    return entries;
}
static void hwm_group_restore(NSArray *entries)
{
    if(![entries isKindOfClass:[NSArray class]]) return;
    for(id item in entries) {
        if(![item isKindOfClass:[NSDictionary class]]) continue;
        id wid=item[@"id"],pid=item[@"pid"],group=item[@"group"];
        if(![wid isKindOfClass:[NSNumber class]] || ![pid isKindOfClass:[NSNumber class]] || ![group isKindOfClass:[NSNumber class]]) continue;
        uint32_t id=[wid unsignedIntValue],g=[group unsignedIntValue];
        struct window *w=window_manager_find_window(&g_window_manager,id);
        if(!g || !w || !w->application || w->application->pid!=[pid intValue]) continue;
        struct hwm_group_entry *e=hwm_group_entry(id,true);
        if(e) e->group=g;
        if(g>=hwm_group_next && g<UINT32_MAX) hwm_group_next=g+1;
    }
}
static bool hwm_group_any_marked(void)
{
    for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].marked) return true;
    return false;
}
static bool hwm_group_is_marked(uint32_t id)
{ struct hwm_group_entry *e=hwm_group_entry(id,false); return e && e->marked; }
static bool hwm_group_tile_selected(void) { return hwm_group_tiling; }
static bool hwm_group_toggle_window(struct view *view,uint32_t id)
{
    if(!view || !view_find_window_node(view,id)) return false;
    struct hwm_group_entry *e=hwm_group_entry(id,true);
    if(!e) { hwm_hud(@"Too many selected windows"); return false; }
    e->marked=!e->marked;
    bool marked=e->marked;
    if(!marked && !e->group) hwm_group_forget(id);
    hwm_hud(marked ? @"Window selected" : @"Window deselected");
    return true;
}
static bool hwm_group_action(struct view *view,const char *name)
{
    if(!name || !view) return false;
    uint32_t focused=g_window_manager.focused_window_id;
    if(!strcmp(name,"mark-window")) return hwm_group_toggle_window(view,focused);
    if(!strcmp(name,"clear-marks")) {
        for(size_t i=0;i<hwm_group_count;i++) hwm_groups[i].marked=false;
        hwm_group_prune();
        hwm_hud(@"Selection cleared"); return true;
    }
    if(!strcmp(name,"tile-marked")) {
        hwm_group_tiling=true; hwm_plane_tile_screen(view); hwm_group_tiling=false; return true;
    }
    if(!strcmp(name,"group-windows")) {
        size_t count=0; uint32_t same=0; bool allsame=true;
        for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].marked && view_find_window_node(view,hwm_groups[i].id)) {
            if(!count) same=hwm_groups[i].group;
            else if(hwm_groups[i].group!=same) allsame=false;
            count++;
        }
        if(count<2) {
            struct hwm_group_entry *e=hwm_group_entry(focused,false);
            if(!e || !e->group) { hwm_hud(@"Select at least two windows"); return true; }
            uint32_t old=e->group;
            for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].group==old) hwm_groups[i].group=0;
            hwm_group_prune();
            hwm_hud(@"Group dissolved"); return true;
        }
        if(allsame && same) {
            for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].group==same) { hwm_groups[i].group=0; hwm_groups[i].marked=false; }
            hwm_group_prune();
            hwm_hud(@"Group dissolved"); return true;
        }
        /* Restored identifiers and wraparound can leave the next candidate
         * occupied. At most HWM_GROUP_LIMIT identifiers are in use. */
        uint32_t group;
        bool used;
        do {
            group=hwm_group_next++;
            if(!hwm_group_next) hwm_group_next=1;
            used=!group;
            for(size_t i=0;i<hwm_group_count && !used;i++)
                used=hwm_groups[i].group==group;
        } while(used);
        for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].marked && view_find_window_node(view,hwm_groups[i].id)) hwm_groups[i].group=group;
        hwm_hud(group ? @"Windows grouped" : @"Group dissolved"); return true;
    }
    return false;
}
static void hwm_group_drag_begin(struct view *view,struct window *window)
{
    hwm_group_drag_count=0;
    struct hwm_group_entry *leader=hwm_group_entry(window->id,false);
    if(!leader) return;
    size_t marked=0;
    for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].marked && view_find_window_node(view,hwm_groups[i].id) &&
        hwm_plane_split_shown(window_manager_find_window(&g_window_manager,hwm_groups[i].id))) marked++;
    bool selection=leader->marked && marked>=2;
    if(!selection && !leader->group) return;
    hwm_group_drag_origin=CGPointMake(window->strip_world_x,window->strip_world_y);
    for(size_t i=0;i<hwm_group_count;i++) {
        struct hwm_group_entry *e=&hwm_groups[i];
        if(e->id==window->id || !(selection ? e->marked : e->group==leader->group) || !view_find_window_node(view,e->id)) continue;
        struct window *w=window_manager_find_window(&g_window_manager,e->id);
        if(!hwm_plane_split_shown(w)) continue;
        hwm_group_drag[hwm_group_drag_count++]=(__typeof__(hwm_group_drag[0])){w->id,w->application->pid,w->strip_world_x,w->strip_world_y};
    }
}
static void hwm_group_drag_move(struct view *view,struct window *window,CGPoint world)
{
    (void)window;
    double dx=world.x-hwm_group_drag_origin.x,dy=world.y-hwm_group_drag_origin.y;
    for(size_t i=0;i<hwm_group_drag_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,hwm_group_drag[i].id);
        if(hwm_plane_split_shown(w) && w->application->pid==hwm_group_drag[i].pid && view_find_window_node(view,w->id))
            hwm_drag_present_plane(view,w,CGPointMake(hwm_group_drag[i].x+dx,hwm_group_drag[i].y+dy),false,NULL);
    }
}

static bool hwm_group_drag_active(void) { return hwm_group_drag_count>0; }
static void hwm_group_drag_finish(struct view *view,struct window *window,bool cancelled)
{
    if(hwm_group_drag_count) hwm_group_drag_move(view,window,cancelled ? hwm_group_drag_origin : CGPointMake(window->strip_world_x,window->strip_world_y));
    hwm_group_drag_count=0;
}
/* Capture neighbours once. Subsequent native AX replies cannot change the
 * geometry the user grabbed. Resize followers once the leader has settled. */
static struct { uint32_t id; pid_t pid; HWMPlaneRect rect; unsigned edge; } hwm_group_resize[HWM_GROUP_LIMIT];
static size_t hwm_group_resize_count;
static HWMPlaneRect hwm_group_resize_leader;
static unsigned hwm_group_resize_edge;
static double hwm_group_xmin,hwm_group_xmax,hwm_group_ymin,hwm_group_ymax;
static void hwm_group_resize_begin(struct view *view,struct window *window,unsigned edge)
{
    hwm_group_resize_count=0; hwm_group_resize_edge=edge;
    hwm_group_resize_leader=(HWMPlaneRect){window->strip_world_x,window->strip_world_y,window->strip_width,window->strip_height};
    hwm_group_xmin=hwm_group_ymin=-20000; hwm_group_xmax=hwm_group_ymax=20000;
    hwm_group_limit_delta(hwm_group_resize_leader,edge,&hwm_group_xmin,&hwm_group_xmax,&hwm_group_ymin,&hwm_group_ymax);
    struct hwm_group_entry *leader=hwm_group_entry(window->id,false);
    size_t marked=0;
    for(size_t i=0;i<hwm_group_count;i++) if(hwm_groups[i].marked && view_find_window_node(view,hwm_groups[i].id) &&
        hwm_plane_split_shown(window_manager_find_window(&g_window_manager,hwm_groups[i].id))) marked++;
    bool selection=leader && leader->marked && marked>=2;
    bool grouped=leader && (selection || leader->group);
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_split_shown(w) || w==window || !window_check_flag(w,WINDOW_RESIZABLE)) continue;
        HWMPlaneRect r={w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
        struct hwm_group_entry *e=hwm_group_entry(w->id,false);
        bool member=grouped && e && (selection ? e->marked : e->group==leader->group);
        unsigned other=member ? edge : (!grouped ? hwm_group_adjacent_edge(hwm_group_resize_leader,r,edge,fmax(0,view->window_gap)) : 0);
        if(!other || hwm_group_resize_count==HWM_GROUP_LIMIT) continue;
        hwm_group_resize[hwm_group_resize_count++]=(__typeof__(hwm_group_resize[0])){w->id,w->application->pid,r,other};
        hwm_group_limit_delta(r,other,&hwm_group_xmin,&hwm_group_xmax,&hwm_group_ymin,&hwm_group_ymax);
    }
}
static CGRect hwm_group_resize_limit(CGRect target)
{
    double dx=(hwm_group_resize_edge&HWM_EDGE_LEFT) ? target.origin.x-hwm_group_resize_leader.x : target.size.width-hwm_group_resize_leader.width;
    double dy=(hwm_group_resize_edge&HWM_EDGE_TOP) ? target.origin.y-hwm_group_resize_leader.y : target.size.height-hwm_group_resize_leader.height;
    dx=fmax(hwm_group_xmin,fmin(hwm_group_xmax,dx)); dy=fmax(hwm_group_ymin,fmin(hwm_group_ymax,dy));
    HWMPlaneRect r=hwm_group_edge_rect(hwm_group_resize_leader,hwm_group_resize_edge,dx,dy);
    return CGRectMake(r.x,r.y,r.width,r.height);
}
static void hwm_group_resize_finish(struct view *view,struct window *window)
{
    if(!view || !window) { hwm_group_resize_count=0; return; }
    double dx=(hwm_group_resize_edge&HWM_EDGE_LEFT) ? window->strip_world_x-hwm_group_resize_leader.x : window->strip_width-hwm_group_resize_leader.width;
    double dy=(hwm_group_resize_edge&HWM_EDGE_TOP) ? window->strip_world_y-hwm_group_resize_leader.y : window->strip_height-hwm_group_resize_leader.height;
    for(size_t i=0;i<hwm_group_resize_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,hwm_group_resize[i].id);
        if(!hwm_plane_split_shown(w) || w->application->pid!=hwm_group_resize[i].pid || !view_find_window_node(view,w->id)) continue;
        HWMPlaneRect r=hwm_group_edge_rect(hwm_group_resize[i].rect,hwm_group_resize[i].edge,dx,dy);
        hwm_tile_assign(w,r);
    }
    if(hwm_group_resize_count) { hwm_layout(view,false); hwm_wake(); }
    hwm_group_resize_count=0;
}
