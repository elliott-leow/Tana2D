#include "plane_display_fit.h"

/* Give a tile that has just joined the strip its place: beside the window it
 * was opened from, or in the gap between columns nearest the middle of the
 * screen. It is never left at the far end unless the configuration asks. */
static void hwm_place_new(struct view *view,struct window *w,NSDictionary *rule)
{
    if(!view || !w || !w->application) return;
    CGRect bounds=hwm_bounds(view);
    /* New plane windows appear in the current camera, beside the opener when
     * available. This changes only the new point; existing windows never make
     * room or get reordered. */
    w->strip_placed=true; w->strip_shelf=0; w->strip_column=w->id;
    CGRect native=CGRectNull;
    bool measured=SLSGetWindowBounds(g_connection,w->id,&native)==kCGErrorSuccess &&
                  isfinite(native.origin.x) && isfinite(native.origin.y) && isfinite(native.size.width) && isfinite(native.size.height) &&
                  native.size.width>=160 && native.size.height>=100;
    double width=measured?native.size.width:(w->frame.size.width>0?w->frame.size.width:fmax(160,w->strip_width));
    double height=measured?native.size.height:(w->frame.size.height>0?w->frame.size.height:fmax(100,w->strip_height));
    double now=hwm_now();
    bool late=hwm_adopt_was_late(w->id,w->application->pid,now);
    if(window_can_resize(w) && (rule[@"width"] || [rule[@"autoWidth"] boolValue]) && isfinite(w->strip_width) && w->strip_width>=160)
        width=w->strip_width;
    NSDictionary *saved=hwm_late_take(w->id,w->application->pid,now);
    if(saved) {
        NSString *display=[saved[@"display"] isKindOfClass:NSString.class] ? saved[@"display"] : nil;
        int index=display.length ? hwm_planes_for_display_uuid(display) : -1;
        bool local=!display.length || (index>=0 && hwm_planes.plane[index].space==view->sid);
        HWMPlaneRect original={[saved[@"x"] doubleValue],[saved[@"y"] doubleValue],
            window_can_resize(w) ? [saved[@"width"] doubleValue] : width,
            window_can_resize(w) ? [saved[@"height"] doubleValue] : height};
        HWMPlaneRect placed=original;
        bool restored=local || hwm_saved_local_rect(saved,view,&placed);
        if(!restored) {
            HWMPlanePoint point=hwm_rehome_fallback(view,w,hwm_view_camera(view,hwm_now()),bounds,measured?native:w->frame,width,height);
            placed=(HWMPlaneRect){point.x,point.y,width,height};
        }
        w->strip_world_x=placed.x; w->strip_world_y=placed.y;
        w->strip_width=window_can_resize(w)?placed.width:width;
        w->strip_height=window_can_resize(w)?placed.height:height;
        hwm_display_read_preference(w,saved);
        hwm_display_fit_window(w,bounds);
        if(restored) hwm_display_request_size(w);
        hwm_layout(view,false);
        if(!local) hwm_saved_transfer(w,view,display,original,index>=0);
        return;
    }
    w->strip_width=width; w->strip_height=height;
    hwm_display_fit_window(w,bounds);
    width=w->strip_width; height=w->strip_height;
    /* A window the engine missed when it opened (hwm_adopt_missed_windows)
     * has been in sight, pinned to the screen, for a while already. It joins
     * the plane where it is shown, at the nearest free place, and the camera
     * stays put unless that place is out of view: flying it off beside the
     * focused window and taking the camera after it read as the window
     * snapping away long after it had appeared. */
    HWMPlaneCamera camera=hwm_view_camera(view,now);
    bool live=hwm_view_live(view);
    if(live) camera.x=hwm_offset(view,now);
    double scale=camera.scale>0 ? camera.scale : 1;
    bool follow=live && !hwm_middle_protects_camera(now);
    if(measured && late && CGRectIntersectsRect(native,bounds)) {
        double x=camera.x+(CGRectGetMidX(native)-bounds.origin.x)/scale-width*.5;
        double y=camera.y+(CGRectGetMidY(native)-bounds.origin.y)/scale-height*.5;
        hwm_plane_free_near(view,w,&x,&y,width,height);
        w->strip_world_x=x; w->strip_world_y=y;
        ++hwm_adopt_late_placed;
        hwm_layout(view,true);
        CGRect seen=CGRectMake(bounds.origin.x+(x-camera.x)*scale,bounds.origin.y+(y-camera.y)*scale,width*scale,height*scale);
        if(follow && !CGRectContainsRect(CGRectInset(bounds,-1,-1),seen))
            hwm_plane_set_camera(view,x-(bounds.size.width/scale-width)*.5,y-fmax(0,(bounds.size.height/scale-height)*.5),true);
        return;
    }
    struct window *anchor=w->strip_rule_anchor!=w->id ? hwm_tile(w->strip_rule_anchor) : NULL;
    if(!hwm_plane_window_selectable(view,anchor))
        anchor=window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
    // Panning into empty space can leave keyboard focus far outside the
    // viewport. Do not send the new window and camera back to that tile.
    bool beside=!rule[@"openBesideCurrent"] || [rule[@"openBesideCurrent"] boolValue];
    if(beside && anchor!=w && hwm_plane_window_selectable(view,anchor)) {
        w->strip_world_x=anchor->strip_world_x+anchor->strip_width+view->window_gap;
        w->strip_world_y=anchor->strip_world_y;
    } else {
        w->strip_world_x=(live ? view->strip_target_offset : camera.x)+(bounds.size.width/scale-width)*.5;
        w->strip_world_y=(live ? hwm_plane_y_target : camera.y)+(bounds.size.height/scale-height)*.5;
    }
    /* The free place nearest that spot, as for windows a new split group
     * covers: it fills holes near the window in use instead of stepping out
     * past the edge of the arrangement, which spread windows out over time. */
    hwm_plane_free_near(view,w,&w->strip_world_x,&w->strip_world_y,width,height);
    hwm_layout(view,true);
    if(follow) hwm_plane_set_camera(view,w->strip_world_x-(bounds.size.width/scale-width)*.5,w->strip_world_y-(bounds.size.height/scale-height)*.5,true);
}
