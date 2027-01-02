/* Split groups on the live plane (see plane_tile_geometry.h). Anything that
 * shows a window at 100% frames the group the window is tiled into, so the
 * group fills the screen exactly instead of one column being centred with
 * its neighbours cut off at the screen's edges. */
#include "plane_tile_geometry.h"

/* Windows that hold a column: on the plane and shown. A culled (offscreen)
 * window still holds its place. */
static bool hwm_plane_split_shown(struct window *w)
{
    return w && w->application && w->strip_initialized &&
           !w->strip_close_ghost && !w->strip_close_pending && !hwm_workflow_tab_hidden(w) &&
           !window_check_flag(w,WINDOW_MINIMIZE) && !w->application->is_hidden;
}
static bool hwm_plane_split_member(struct view *view,struct window *w)
{
    return view && hwm_plane_split_shown(w) && view_find_window_node(view,w->id);
}
static struct window **hwm_plane_split_windows;
static HWMPlaneRect *hwm_plane_split_rects;
static size_t hwm_plane_split_capacity;
/* Every member candidate's world rectangle. `moving`, when given, is counted
 * at `moving_rect` (where a held window's column is) rather than where it is
 * being carried. Returns the count; the arrays stay valid until the next call. */
static size_t hwm_plane_split_collect(struct view *view,struct window *moving,HWMPlaneRect moving_rect)
{
    size_t needed=0;
    for(struct window_node *n=view?window_node_find_first_leaf(view->root):NULL;n;n=window_node_find_next_leaf(n)) needed+=n->window_count;
    if(needed>hwm_plane_split_capacity) {
        struct window **windows=realloc(hwm_plane_split_windows,needed*sizeof(*windows));
        if(windows) hwm_plane_split_windows=windows;
        HWMPlaneRect *rects=realloc(hwm_plane_split_rects,needed*sizeof(*rects));
        if(rects) hwm_plane_split_rects=rects;
        if(!windows || !rects) return 0;
        hwm_plane_split_capacity=needed;
    }
    size_t count=0;
    for(struct window_node *n=view?window_node_find_first_leaf(view->root):NULL;n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count && count<needed;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        // Walking the view's own leaves: no need to look each one up in it again.
        if(!hwm_plane_split_shown(w)) continue;
        hwm_plane_split_windows[count]=w;
        hwm_plane_split_rects[count++]=w==moving ? moving_rect : (HWMPlaneRect){w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
    }
    return count;
}
/* The group the collected window at `self` is tiled into. */
static bool hwm_plane_split_find_collected(struct view *view,size_t count,size_t self,HWMPlaneSplit *out)
{
    CGRect bounds=hwm_bounds(view);
    return hwm_plane_split_find(hwm_plane_split_rects,count,self,bounds.size.width,bounds.size.height,fmax(0,view->window_gap),out);
}
static bool hwm_plane_split_of(struct view *view,struct window *w,HWMPlaneSplit *out)
{
    if(!hwm_plane_split_member(view,w)) return false;
    size_t count=hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0});
    for(size_t i=0;i<count;i++) if(hwm_plane_split_windows[i]==w) return hwm_plane_split_find_collected(view,count,i,out);
    return false;
}
/* What showing w frames: its group's block, else w itself. */
static HWMPlaneRect hwm_plane_frame_rect(struct view *view,struct window *w)
{
    HWMPlaneSplit split;
    if(view && w && hwm_plane_split_of(view,w,&split)) return split.block;
    return w ? (HWMPlaneRect){w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height} : (HWMPlaneRect){0,0,0,0};
}
static HWMPlanePoint hwm_plane_frame_target(struct view *view,struct window *w,CGSize viewport)
{
    HWMPlaneRect group=hwm_plane_frame_rect(view,w);
    HWMPlaneRect member={w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
    return hwm_plane_explicit_camera(group,member,viewport.width,viewport.height);
}
/* The 100% camera of the group block nearest (x, y) within `reach` points. */
static bool hwm_plane_split_nearest(struct view *view,double x,double y,double reach,HWMPlanePoint *out)
{
    if(!view || !out || !(reach>0)) return false;
    size_t count=hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0});
    double best=reach; bool found=false;
    for(size_t i=0;i<count;i++) {
        HWMPlaneSplit split;
        if(!hwm_plane_split_find_collected(view,count,i,&split) || split.members[0]!=i) continue;
        double distance=hypot(split.block.x-x,split.block.y-y);
        if(distance<=best) { best=distance; *out=(HWMPlanePoint){round(split.block.x),round(split.block.y)}; found=true; }
    }
    return found;
}

/* New windows use the nearest free rectangle; existing points never move. */
static bool hwm_plane_place_free(struct view *view,struct window *window,double x,double y,double width,double height)
{
    CGRect candidate=CGRectMake(x,y,width,height);
    double gap=view->window_gap*.5;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *other=hwm_tile(n->window_list[i]);
        if(!other || other==window || other->strip_close_ghost) continue;
        CGRect occupied=CGRectInset(CGRectMake(other->strip_world_x,other->strip_world_y,other->strip_width,other->strip_height),-gap,-gap);
        if(CGRectIntersectsRect(candidate,occupied)) return false;
    }
    return true;
}
static void hwm_plane_find_free(struct view *view,struct window *window,double *x,double *y,double width,double height)
{
    if(hwm_plane_place_free(view,window,*x,*y,width,height)) return;
    double best=INFINITY,bx=*x,by=*y,gap=view->window_gap;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *other=hwm_tile(n->window_list[i]);
        if(!other || other==window || other->strip_close_ghost) continue;
        CGPoint candidates[]={
            {other->strip_world_x+other->strip_width+gap,other->strip_world_y},
            {other->strip_world_x,other->strip_world_y+other->strip_height+gap},
            {other->strip_world_x-width-gap,other->strip_world_y},
            {other->strip_world_x,other->strip_world_y-height-gap}};
        for(int j=0;j<4;j++) {
            double distance=hypot(candidates[j].x-*x,candidates[j].y-*y);
            if(distance<best && hwm_plane_place_free(view,window,candidates[j].x,candidates[j].y,width,height)) {
                best=distance; bx=candidates[j].x; by=candidates[j].y;
            }
        }
    }
    *x=bx; *y=by;
}
