/* Serialized strip layout; also exercised with a fake WindowServer in tests. */
/* Opacity Tana wants a window to rest at: full for the focused window, the
 * configured dim level for the rest. 1 disables dimming entirely. */
static float hwm_inactive_alpha=1;
static uint32_t hwm_alpha_focus;
static float hwm_window_alpha(struct window *w)
{
    if(w->strip_offscreen) return 0;
    if(w->strip_rule_alpha>0) return w->strip_rule_alpha;
    return hwm_inactive_alpha<1 && w->id!=hwm_alpha_focus ? hwm_inactive_alpha : 1;
}
/* One compositor transaction for everything a frame changes. Mutators open
 * the batch only when they have something to submit; while a frame holds it,
 * nothing is presented until the frame has finished, so a window that is moved
 * and re-scaled in the same frame is never shown half-updated. */
static int hwm_batch_depth;
static bool hwm_batch_open, hwm_batch_hold, hwm_batch_updates;
static void hwm_batch_require_updates(void)
{
    if(hwm_batch_open && !hwm_batch_updates) {
        SLSDisableUpdate(g_connection); hwm_batch_updates=true;
    }
}
static void hwm_batch_begin_plane(void)
{
    /* A single helper transform transaction is already atomic. Ordinary
     * commands, intermediate flushes and capacity splits escalate through the
     * thread-local barrier before presenting any partial work. */
    if(!hwm_batch_open) {
        scripting_addition_batch_set_barrier(hwm_batch_require_updates);
        scripting_addition_batch_begin(); hwm_batch_open=true;
    }
    ++hwm_batch_depth;
}
static void hwm_batch_begin(void)
{
    hwm_batch_begin_plane(); hwm_batch_require_updates();
}
/* Set when a helper batch failed. Alpha records travel in the same batch as
 * transforms, and the window's own state (strip_offscreen) was updated when
 * they were queued, so a dropped batch left a window transparent while the
 * model said it was shown: nothing sends alpha again until that state next
 * changes, so it stayed invisible at rest. The next good frame sends every
 * window's alpha again (hwm_alpha_resync_flush). */
static bool hwm_alpha_resync,hwm_transitions_live;
// A final sample queued into a held frame is only confirmed when the
// helper settles. Advancing the generation avoids a per-frame window walk.
static uint64_t hwm_fade_delivery=1;
static void hwm_fade_retry(struct window *w,double now);
static const double HWMCloseDuration=.15;
static int hwm_close_style; /* 1 slides the projected image while closing */

/* A worker on a legacy helper can outlive an immediate hide. Keep the
 * animation on our existing display clock instead, in the same transaction
 * as the window. No worker, extra timer or additional bounds query. */
static float hwm_fade_sample(struct window *w,double now)
{
    double t=fmax(0,fmin(1,(now-w->strip_fade_start)/w->strip_fade_duration));
    return w->strip_fade_from+(w->strip_fade_to-w->strip_fade_from)*t;
}
static bool hwm_alpha_transition(struct window *w,float from,float to,double duration)
{
    w->strip_fade_delivery=0;
    if(duration>0 && !w->strip_offscreen && !scripting_addition_ordered_fade_supported() &&
       scripting_addition_plane_alpha_supported()) {
        double now=hwm_now();
        w->strip_fade_from=w->strip_fade_duration>0 ? hwm_fade_sample(w,now) : from;
        w->strip_fade_to=to; w->strip_fade_start=now; w->strip_fade_duration=duration;
        hwm_transitions_live=true; hwm_wake();
        return true;
    }
    w->strip_fade_duration=0;
    return scripting_addition_set_opacity(w->id,to,duration);
}
/* Visibility and close transactions own alpha until they reveal the window.
 * A focus fade started here must never outlive an immediate reveal. */
static void hwm_alpha_apply(struct window *w,bool restore)
{
    if(w->strip_offscreen || w->strip_close_pending || w->strip_close_ghost || w->strip_close_restore_at>0) return;
    float current=w->strip_alpha>0 ? w->strip_alpha : 1;
    float target=restore ? 1 : hwm_window_alpha(w);
    if(fabsf(current-target)<.001f && !(restore && (w->strip_fade_duration!=0 || w->strip_fade_delivery==hwm_fade_delivery))) return;
    if(hwm_alpha_transition(w,current,target,restore ? 0 : .16)) w->strip_alpha=target;
    else hwm_alpha_resync=true;
}
static void hwm_visibility_batch_failed(void);
static void hwm_batch_failed(void)
{
    hwm_backend_ok=false; ++hwm_move_failures; hwm_alpha_resync=true;
    hwm_visibility_batch_failed();
    hwm_plane_border_batch_failed();
    hwm_plane_labels_batch_failed();
    // Queued commands updated caches before the helper acknowledged them.
    // Retain reset ownership, but retry every initialized plane transform.
    table_for(struct window *w,g_window_manager.window, {
        if(w->strip_initialized) w->strip_transform_dirty=true;
        if(w->strip_fade_delivery==hwm_fade_delivery) hwm_fade_retry(w,hwm_now());
    })
    ++hwm_fade_delivery;
}
/* deferred: a frame of transforms alone is handed to the helper without
 * waiting for its reply; the next event collects it (horizontal_event_settle). */
static void hwm_batch_present_as(bool deferred)
{
    bool ok=deferred && !hwm_batch_updates ? scripting_addition_batch_end_deferred() : scripting_addition_batch_end();
    if(!ok) hwm_batch_failed();
    if(hwm_batch_updates) SLSReenableUpdate(g_connection);
    hwm_batch_updates=false; hwm_batch_open=false;
    scripting_addition_batch_set_barrier(NULL);
}
static void hwm_batch_end_as(bool deferred)
{
    if(hwm_batch_depth>0) --hwm_batch_depth;
    if(!hwm_batch_depth && !hwm_batch_hold && hwm_batch_open) hwm_batch_present_as(deferred);
}
static void hwm_batch_end(void) { hwm_batch_end_as(false); }
static void hwm_batch_release(void)
{
    hwm_batch_hold=false;
    if(!hwm_batch_depth && hwm_batch_open) hwm_batch_present_as(true);
}
/* WindowServer is about to be asked where a window is: anything this batch
 * has queued for the helper must have been applied first. */
static bool hwm_batch_settle(void)
{
    if(hwm_batch_open && !scripting_addition_batch_flush()) {
        hwm_batch_failed();
        return false;
    }
    return true;
}
/* Damping ratio for tile positions; below 1 overshoots. Sizes never bounce:
 * an overshooting width would ask the application for a size it then undoes. */
static double hwm_window_zeta=1;
/* Sample one spring-driven component. hwm_duration is the settle horizon: the
 * response is within a fraction of a pixel by then, so the snap is invisible. */
static double hwm_window_sample(double from,double target,double velocity,double elapsed,double zeta,double *out_velocity)
{
    if(elapsed>=hwm_duration || from==target) { *out_velocity=0; if(elapsed>=hwm_duration || velocity==0) return target; }
    return hstrip_spring_damped(from,target,velocity,elapsed,hstrip_spring_omega(hwm_duration,zeta),zeta,out_velocity);
}
/* Strips are stacked vertically and one is on screen at a time. Every strip
 * keeps its own camera position and length; a second camera, which only ever
 * rests on a whole number, says which strip is in view and glides between
 * them. Windows of the other strips are simply further down the same desktop. */
enum { HWM_SHELVES=9 };
static int hwm_shelf;
static double hwm_shelf_offsets[HWM_SHELVES];
static double hwm_shelf_from, hwm_shelf_start=-100;
/* The same spring as a tile's own position, so a window carried from one
 * strip to another stays exactly where it is while the strips change under it. */
static double hwm_shelf_camera(double now)
{
    double unused;
    return hwm_window_sample(hwm_shelf_from,hwm_shelf,0,fmax(0,now-hwm_shelf_start),hwm_window_zeta,&unused);
}
static bool hwm_shelf_moving(double now) { return now-hwm_shelf_start<hwm_duration; }
/* How far below its own place a strip's windows are drawn. Once the strips
 * are at rest, those above the one in view are kept below it instead: nothing
 * can be seen of them either way, and applications misbehave when resized far
 * above the top of the display. */
static __attribute__((unused)) double hwm_shelf_shift(struct view *view,int shelf,double now)
{
    double pitch=hwm_bounds(view).size.height+240, shift=(shelf-hwm_shelf_camera(now))*pitch;
    return shift<0 && !hwm_shelf_moving(now) ? -shift : shift;
}
static double hwm_shelf_offset(struct view *view,int shelf,double now)
{
    return shelf==hwm_shelf ? hwm_offset(view,now) : hwm_shelf_offsets[shelf];
}
static int hwm_shelf_of(struct window *w) { return w->strip_shelf>=0 && w->strip_shelf<HWM_SHELVES ? w->strip_shelf : 0; }
static __attribute__((unused)) size_t hwm_shelf_items(struct view *view, CGRect bounds, int shelf, HStripColumnItem **out)
{
    size_t count=0;
    for (struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) count+=n->window_count;
    HStripColumnItem *items=calloc(count ? count : 1,sizeof(*items));
    if (!items) { *out=NULL; return 0; }
    size_t i=0;
    for (struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int j=0;j<n->window_count;j++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[j]);
        // A window fading out for a close no longer takes up room in the strip.
        if (!w || w->strip_close_ghost || hwm_shelf_of(w)!=shelf) continue;
        if (!w->strip_column) w->strip_column=w->id;
        if (!(w->strip_weight>0)) w->strip_weight=1;
        if (!(w->strip_width>0)) w->strip_width=fmax(320,bounds.size.width*.58);
        uint64_t column=w->strip_full_width ? ((uint64_t)w->id<<32)|w->id : w->strip_column;
        items[i++]=(HStripColumnItem){w->id,column,w->strip_full_width ? bounds.size.width : fmax(160,w->strip_width),w->strip_weight};
    }
    *out=items; return i;
}
static void hwm_layout(struct view *view, bool animate)
{
#ifdef HWM_PLANE_GROUPS_H
    hwm_snap_index_invalidate();
#endif
    if (!view || view->layout!=VIEW_STRIP || !hwm_ready || hwm_paused) return;
    hwm_state_pending=true;
    CGRect bounds=hwm_bounds(view);
    double now=hwm_now();
    /* Another display's plane lays out with its own camera, not the live one
     * (plane_displays.m). */
    HWMPlaneCamera camera=hwm_view_camera(view,now);
    uint32_t display=hwm_planes_display_of(view->sid);
    /* The former strip/column layout is deliberately no longer consulted here.
     * A managed window owns a point on the plane. Layout only initializes a
     * new point and retargets its animation; it never repacks neighbours. */
    for (struct window_node *node=window_node_find_first_leaf(view->root);node;node=window_node_find_next_leaf(node)) for(int index=0;index<node->window_count;index++) {
        struct window *w=window_manager_find_window(&g_window_manager,node->window_list[index]);
        if(!w || w->strip_close_ghost) continue;
        if(display) w->strip_plane_display=display;
        CGRect source=w->strip_last_frame;
        if(CGRectIsNull(source) || source.size.width<=0 || source.size.height<=0) {
            if(SLSGetWindowBounds(g_connection,w->id,&source)!=kCGErrorSuccess ||
               CGRectIsNull(source) || source.size.width<=0 || source.size.height<=0) source=w->frame;
        }
        if(CGRectIsNull(source) || source.size.width<=0 || source.size.height<=0)
            source=CGRectMake(bounds.origin.x,bounds.origin.y,fmax(320,bounds.size.width*.5),fmax(180,bounds.size.height*.6));
        if(!w->strip_initialized) {
            if(!w->strip_placed) {
                w->strip_world_x=(source.origin.x-bounds.origin.x)/camera.scale+camera.x;
                w->strip_world_y=(source.origin.y-bounds.origin.y)/camera.scale+camera.y;
            }
            // Explicit placement (including a late restore) already chose
            // the requested size. Native bounds describe the starting frame.
            if(!w->strip_placed) {
                w->strip_width=fmax(160,source.size.width); w->strip_height=fmax(100,source.size.height);
            }
            w->strip_shelf=0; w->strip_column=w->id;
        }
        if(!(w->strip_width>0)) w->strip_width=fmax(160,source.size.width);
        if(!(w->strip_height>0)) w->strip_height=fmax(100,source.size.height);
        // Retargeting keeps the velocity the window already has, so chained
        // actions bend its path instead of stopping and restarting it.
        double vx=0,vy=0,vw=0,vh=0,elapsed=now-w->strip_start;
        if(animate && w->strip_initialized && elapsed>=0 && elapsed<hwm_duration) {
            hwm_window_sample(w->strip_from_x,w->strip_world_x,w->strip_vel_x,elapsed,hwm_window_zeta,&vx);
            hwm_window_sample(w->strip_from_y,w->strip_world_y,w->strip_vel_y,elapsed,hwm_window_zeta,&vy);
            hwm_window_sample(w->strip_from_width,w->strip_width,w->strip_vel_width,elapsed,1,&vw);
            hwm_window_sample(w->strip_from_height,w->strip_height,w->strip_vel_height,elapsed,1,&vh);
        }
        double source_offset=w->strip_initialized ? w->strip_last_offset : camera.x;
        /* The base frame was projected with this camera, not necessarily the
         * camera at a later layout request. Retaining it avoids a pan followed
         * by a resize/reflow jumping a tile along y. */
        double source_camera_y=w->strip_initialized ? w->strip_last_camera_y : camera.y;
        double source_shift=w->strip_last_shift;
        double source_scale=w->strip_initialized && w->strip_last_plane_scale>0 ? w->strip_last_plane_scale : camera.scale;
        bool restoring_tab=false;
        if(animate && !CGRectIsNull(source) && source.size.width>0 && source.size.height>0) {
            w->strip_from_x=(source.origin.x-bounds.origin.x)/source_scale+source_offset;
            w->strip_from_y=(source.origin.y-bounds.origin.y-source_shift)/source_scale+source_camera_y;
            w->strip_from_width=source.size.width; w->strip_from_height=source.size.height;
        } else {
            w->strip_from_x=w->strip_world_x; w->strip_from_y=w->strip_world_y;
            w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height;
        }
        if(!w->strip_initialized) {
            w->strip_last_frame=source; w->strip_last_offset=source_offset; w->strip_last_camera_y=source_camera_y; w->strip_last_shift=source_shift; w->strip_initialized=true;
            w->layer=LAYER_AUTO; scripting_addition_set_layer(w->id,LAYER_BELOW);
        }
        w->strip_start=animate && !restoring_tab?now:now-hwm_duration;
        bool carry=animate && !restoring_tab;
        w->strip_vel_x=carry?vx:0; w->strip_vel_y=carry?vy:0; w->strip_vel_width=carry?vw:0; w->strip_vel_height=carry?vh:0;
        if (!animate) { w->strip_from_x=w->strip_world_x; w->strip_from_y=w->strip_world_y; w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height; }
    }
    /* Removing a plane window leaves every other point and the camera alone. */
    if(hwm_close_source && view->sid==hwm_close_space && !view_find_window_node(view,hwm_close_source)) { hwm_close_source=0; hwm_close_time=now; }
    view_clear_flag(view,VIEW_IS_DIRTY); hwm_wake();
}
