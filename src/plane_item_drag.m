/* A native drag session puts a drag image above the applications. Look for
 * that layer only while a possible content drag is held at an edge or over a possible destination. A text
 * selection, scrollbar or drawing stroke has no such layer. Never inspect
 * the pasteboard or intercept the application's mouse stream. */
#ifndef HWM_ITEM_DRAG_PROBE
static bool hwm_item_drag_layer(CGPoint point)
{
    int level=CGWindowLevelForKey(kCGDraggingWindowLevelKey);
    CFArrayRef list=CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID);
    bool found=false;
    for(NSDictionary *entry in (NSArray *)list) {
        if([entry[(id)kCGWindowLayer] intValue]!=level) continue;
        CGRect frame;
        if(CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)entry[(id)kCGWindowBounds],&frame) &&
           CGRectContainsPoint(CGRectInset(frame,-32,-32),point)) { found=true; break; }
    }
    if(list) CFRelease(list);
    return found;
}

/* WindowServer can stall. Keep at most one read in flight, and never apply
 * a result to a later press, even if the previous release was missed. */
static bool hwm_item_drag_probe(uint64_t generation,CGPoint point,double now)
{
    static dispatch_group_t pending;
    static uint64_t owner;
    static double requested,seen;
    static bool found;
    if(!pending) pending=dispatch_group_create();
    if(!dispatch_group_wait(pending,DISPATCH_TIME_NOW)) {
        if(owner!=generation) seen=-1;
        else seen=found ? requested : -1;
        if(owner!=generation || now-requested>=.1) {
            owner=generation; requested=now;
            dispatch_group_async(pending,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                @autoreleasepool { found=hwm_item_drag_layer(point); }
            });
        }
    }
    return owner==generation && seen>=0 && now-seen<.3;
}
#else
#define hwm_item_drag_probe HWM_ITEM_DRAG_PROBE
#endif

static double hwm_drop_axis(double p,double lo,double hi,double v)
{
    return v>0 ? lo-p : v<0 ? hi-p : fmax(0,fmax(lo-p,p-hi));
}

/* Project from the model, including tiles just beyond the viewport. Avoid
 * probing the window stack, which is covered by the system drag image. */
static struct window *hwm_drop_near(struct view *view,CGPoint p,uint32_t source,CGVector ahead,double *distance)
{
    CGRect b=hwm_bounds(view);
    struct window *best=NULL;
    double closest=140;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=hwm_tile(n->window_list[i]);
        if(!w || w->id==source || w->strip_close_ghost || w->strip_close_pending || !w->application ||
           w->application->is_hidden || window_check_flag(w,WINDOW_MINIMIZE) || hwm_workflow_tab_hidden(w)) continue;
        CGRect r=CGRectMake(b.origin.x+(w->strip_world_x-view->strip_offset)*hwm_plane_scale,
                            b.origin.y+(w->strip_world_y-hwm_plane_y)*hwm_plane_scale,
                            w->strip_width*hwm_plane_scale,w->strip_height*hwm_plane_scale);
        if(!distance) {
            if(CGRectContainsPoint(r,p) && (hwm_plane_scale<.96 || !CGRectContainsRect(b,r)) &&
               hwm_plane_window_selectable(view,w)) return w;
            continue;
        }
        // Ease over the leading edge, then recover full speed inside a large tile.
        double dx=hwm_drop_axis(p.x,CGRectGetMinX(r),CGRectGetMaxX(r),ahead.dx);
        double dy=hwm_drop_axis(p.y,CGRectGetMinY(r),CGRectGetMaxY(r),ahead.dy);
        double d=hypot(dx,dy);
        if(d<closest) { closest=d; best=w; }
    }
    if(distance) *distance=closest;
    return best;
}

static bool hwm_drag_pan_camera(struct view *view,HWMPlanePoint velocity,CGPoint point,uint32_t source,double now,double dt)
{
    if((!velocity.x && !velocity.y) || dt<=0) return false;
    double distance;
    if(hwm_drop_near(view,point,source,CGVectorMake(velocity.x,velocity.y),&distance)) {
        double gain=.4+.6*distance/140;
        velocity.x*=gain; velocity.y*=gain;
    }
    hwm_drag_edge_panned_at=now;
    hwm_drag_camera_owned=true;
    hwm_plane_set_camera(view,view->strip_offset+velocity.x*dt,hwm_plane_y+velocity.y*dt,false);
    hwm_drag_camera_owned=false;
    return true;
}

/* Return true once the native transfer owns this press. The source window
 * must render with the rest of the plane, including when it goes offscreen. */
static bool hwm_item_drag_tick(struct view *view,double now,double dt)
{
    uint64_t generation=hwm_item_drag.generation;
    if(!generation) return false;
    CGPoint point;
    if(!hwm_pointer_sample_active_point_for_generation(generation,&point) ||
       (hwm_item_drag.confirmed && !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft)) ||
       hwm_edge_window || hwm_resize_owned || (hwm_drag_window &&
       (!hwm_drag_native || hwm_drag_native_moved || hwm_drag_pointer_generation!=generation))) {
        bool settle=hwm_item_drag.panned && !hwm_drag_window && hwm_plane_scale==1;
        hwm_item_drag=(HWMItemDrag){0};
        if(settle) hwm_plane_set_camera(view,round(view->strip_offset),round(hwm_plane_y),true);
        return false;
    }
    if(atomic_load(&hwm_item_cancelled)==generation || hwm_planes_drag_elsewhere(point)) {
        hwm_item_drag.edge=(HWMPlaneEdgePan){0};
        hwm_item_drag.stationary=0; hwm_item_drag.waiting=false;
        return hwm_item_drag.confirmed;
    }
    CGRect b=hwm_bounds(view);
    HWMPlanePoint velocity=hwm_plane_drag_pan(&hwm_item_drag.edge,
        (HWMPlaneRect){b.origin.x,b.origin.y,b.size.width,b.size.height},hwm_planes_live_display(),
        (HWMPlanePoint){point.x,point.y},now,hwm_plane_scale,(HWMPlaneRect){0},hwm_item_drag.press,false);
    HWMItemDrag *drag=&hwm_item_drag;
    struct window *destination=NULL;
    drag->waiting=false;
    if(drag->edge.side) drag->stationary=0;
    else {
        if(!drag->stationary || hypot(point.x-drag->anchor.x,point.y-drag->anchor.y)>10) {
            drag->anchor=point; drag->stationary=now; drag->inspected=false;
        }
        if(drag->inspected || !CGRectContainsPoint(b,point) || hypot(point.x-drag->press.x,point.y-drag->press.y)<64)
            return drag->confirmed;
        double dwell=now-drag->stationary;
        drag->waiting=dwell<.8;
        if(dwell<.32) return drag->confirmed;
        destination=hwm_drop_near(view,point,drag->source,CGVectorMake(0,0),NULL);
        if(!destination || !drag->waiting) { drag->waiting=false; drag->inspected=true; return drag->confirmed; }
    }
    if(!hwm_item_drag_probe(generation,point,now)) return drag->confirmed;
    if(destination && now-drag->stationary<.48) return drag->confirmed;
    if(!hwm_item_drag.confirmed) {
        if(hwm_drag_window) {
            // The speculative title-bar observer never saw a window move.
            // End it before any camera update can look like a native move.
            if(!g_mouse_state.window || g_mouse_state.window->id!=hwm_drag_window) return false;
            hwm_drag_complete(view,g_mouse_state.window,false);
            hwm_plane_clear_legacy_pointer(NULL);
        }
        hwm_item_drag.confirmed=true;
    }
    if(destination) {
        // Keep the destination under the held pointer. At 100% reveal only
        // its clipped portion. The app continues to receive the entire drag.
        double x=hwm_drop_camera_axis(view->strip_offset,point.x-b.origin.x,hwm_plane_scale,
            destination->strip_world_x,destination->strip_width,b.size.width);
        double y=hwm_drop_camera_axis(hwm_plane_y,point.y-b.origin.y,hwm_plane_scale,
            destination->strip_world_y,destination->strip_height,b.size.height);
        drag->inspected=true; drag->waiting=false;
        hwm_drag_camera_owned=true;
        hwm_plane_transition_to(view,x,y,1,true);
        hwm_drag_camera_owned=false;
    } else if(hwm_drag_pan_camera(view,velocity,point,drag->source,now,dt)) drag->panned=true;
    return true;
}
