/* A window can be opaque and still be unreachable. WindowServer clips a
 * projected image to its own Space. Compare each screen with its own
 * camera, including a screen the pointer has since left. */
typedef struct {
    CGRect bounds[HWM_DISPLAY_PLANES];
    struct view *repaired[HWM_DISPLAY_PLANES];
} HWMRecoveryPass;
static double hwm_reveal_last;
static bool hwm_reveal_due(HWMRecoveryPass *pass,struct view *view,struct window *w,double now,CGRect shown,CGRect *expected)
{
    if(!view || !w || !w->application || !w->strip_initialized || hwm_view_in_motion(view,now) ||
       w->strip_native_move_pending || (w->strip_native_resize_pending && now<w->strip_native_resize_until) ||
       w->strip_close_pending || w->strip_close_ghost || w->strip_close_restore_at>0 || w->strip_ordered_out ||
       hwm_workflow_tab_hidden(w) || window_check_flag(w,WINDOW_MINIMIZE) || window_check_flag(w,WINDOW_FULLSCREEN) ||
       w->strip_fullscreen_away || w->application->is_hidden || w->id==hwm_drag_window || w->id==hwm_edge_window ||
       now-w->strip_start<hwm_duration+.1) return false;
    bool live=hwm_view_live(view);
    int index=hwm_display_planes_for_space(&hwm_planes,view->sid);
    if(!live && (index<0 || !hwm_planes.plane[index].visible || !hwm_planes.plane[index].kept)) return false;
    HWMPlaneCamera camera=live ? hwm_view_camera(view,now) : hwm_planes.plane[index].camera;
    if(!hwm_plane_camera_valid(camera)) return false;
    // Reading the usable frame of another display makes several trips to
    // WindowServer. Do it at most once per display for the entire sweep.
    CGRect bounds=index>=0 ? pass->bounds[index] : CGRectZero;
    if(CGRectIsEmpty(bounds)) {
        bounds=hwm_bounds(view);
        if(index>=0) pass->bounds[index]=bounds;
    }
    CGRect surface=hwm_display_surface(view);
    if(CGRectIsEmpty(bounds) || !CGRectIntersectsRect(bounds,surface)) return false;
    // Match the renderer's separate rounding of world and camera terms.
    double scale=camera.scale;
    double grid=scale==1 || index<0 ? 1 : fmax(1,hwm_planes.plane[index].backing_scale);
    CGRect should=CGRectMake((round(bounds.origin.x*grid)+round(w->strip_world_x*scale*grid)-round(camera.x*scale*grid))/grid,
                             (round(bounds.origin.y*grid)+round(w->strip_world_y*scale*grid)-round(camera.y*scale*grid))/grid,
                             w->strip_width*scale,w->strip_height*scale);
    // Resume invalidates the last frame. A partial commit can also land
    // the primary transform but miss its panel or its desktop hit region.
    bool incomplete=CGRectIsNull(w->strip_last_frame) ||
        (!live && w->strip_reveal_suspect_at>0 && w->strip_transform_dirty);
    if(!hwm_plane_rect_valid(hwm_planes_rect(should)) ||
       !hwm_projection_missing(should,shown,surface,w->strip_offscreen || incomplete)) return false;
    if(expected) *expected=should;
    return true;
}

/* Loading an inactive plane would redirect the next shortcut, cancel
 * gestures and overwrite the live camera. Repair just the affected image
 * in a single transaction using its own native size from this sweep. */
static bool hwm_restore_projection(struct window *w,CGRect native,CGRect desired,const HWMDisplayPlane *plane)
{
    w->strip_transform_dirty=true;
    hwm_batch_begin_plane();
    bool sent=scripting_addition_set_plane_transform_xy(w->id,desired.origin.x,desired.origin.y,
        desired.size.width/native.size.width,desired.size.height/native.size.height);
    if(sent) {
        w->strip_plane_scaled=true;
        hwm_visibility_set_for_plane(w,false,desired,plane->fit);
    }
    hwm_batch_end();
    if(!sent || !hwm_backend_ok || w->strip_offscreen) return false;
    w->strip_native_riding=false; w->strip_plane_carried=false; w->strip_transform_dirty=false;
    w->strip_last_frame=(CGRect){desired.origin,CGSizeMake(w->strip_width,w->strip_height)};
    w->strip_last_offset=plane->camera.x; w->strip_last_camera_y=plane->camera.y;
    w->strip_last_plane_scale=plane->camera.scale; w->strip_last_shift=0;
    return true;
}

static void hwm_check_projection(HWMRecoveryPass *pass,struct view *view,struct window *w,double now,CGRect shown,CGRect native)
{
    CGRect expected;
    if(!hwm_reveal_due(pass,view,w,now,shown,&expected)) { w->strip_reveal_suspect_at=0; return; }
    if(!(w->strip_reveal_suspect_at>0)) { w->strip_reveal_suspect_at=now; return; }
    if(now-w->strip_reveal_suspect_at<.1 || (now!=hwm_reveal_last && now-hwm_reveal_last<2)) return;
    if(hwm_view_live(view)) {
        w->strip_transform_dirty=true;
        hwm_wake();
    } else {
        int index=hwm_display_planes_for_space(&hwm_planes,view->sid);
        if(index<0 || hwm_middle_protects_camera(now) || hwm_nav_pending || !hwm_planes_switchable(false) ||
           !hwm_backend_ok || !hwm_plane_rect_valid(hwm_planes_rect(native)) || hwm_zoom_native_busy(w->id) ||
           !space_is_visible(view->sid) || window_space(w->id)!=view->sid ||
           !hwm_visibility_owned(w->id,w->application->pid)) return;
        if(!hwm_restore_projection(w,native,expected,&hwm_planes.plane[index])) {
            hwm_reveal_last=now;
            hwm_wake();
            return;
        }
        pass->repaired[index]=view;
    }
    w->strip_reveal_suspect_at=0;
    hwm_reveal_last=now;
    ++hwm_reveal_repairs;
}

static void hwm_finish_recovery(HWMRecoveryPass *pass)
{
    for(int i=0;i<hwm_planes.count;i++)
        if(pass->repaired[i]) hwm_plane_resize_publish(pass->repaired[i]);
}
