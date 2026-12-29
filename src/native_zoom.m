/* Align AppKit frames behind the shared camera image at 100%. Native input
 * is never covered while another application is being placed. */
@interface TanaNativeZoomJob : NSObject {
@public
    AXUIElementRef element;
    AXUIElementRef application;
    uint64_t epoch;
    pid_t pid;
    CGPoint target;
    CGPoint resizeOrigin;
    CGSize requestedSize;
    CGRect accepted;
    bool running, success;
    double completedAt;
    AXError error;
    dispatch_group_t completion;
}
@end
@implementation TanaNativeZoomJob
- (void)dealloc { if(element) CFRelease(element); if(application)CFRelease(application); if(completion)dispatch_release(completion);[super dealloc]; }
@end

static os_unfair_lock hwm_zoom_lock=OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary *hwm_zoom_jobs;
static NSMutableSet *hwm_zoom_restore_sizes;
static _Atomic uint64_t hwm_zoom_epoch=1;
static dispatch_group_t hwm_zoom_group;
static bool hwm_zoom_size_restoring(uint32_t wid) { return [hwm_zoom_restore_sizes containsObject:@(wid)]; }

static bool hwm_zoom_native_busy(uint32_t wid)
{
    os_unfair_lock_lock(&hwm_zoom_lock);
    TanaNativeZoomJob *job=hwm_zoom_jobs[@(wid)];bool busy=job && job->running;
    os_unfair_lock_unlock(&hwm_zoom_lock);return busy;
}

static void hwm_zoom_cancel_native(void)
{
    atomic_fetch_add(&hwm_zoom_epoch,1);
    // An application can be busy. Cancellation must never wait for its AX
    // round trip on the input/render loop. A superseding placement waits only
    // for this window's runner and checks the accepted frame before reveal.
}

/* A press during camera motion fences only its own in-flight placement.
 * Never wait on another app, and never hold this lock during an AX request. */
static bool hwm_zoom_wait_native(uint32_t wid)
{
    os_unfair_lock_lock(&hwm_zoom_lock);
    TanaNativeZoomJob *job=hwm_zoom_jobs[@(wid)];
    dispatch_group_t completion=job && job->running ? job->completion : NULL;
    if(completion)dispatch_retain(completion);
    os_unfair_lock_unlock(&hwm_zoom_lock);
    if(!completion)return true;
    bool done=dispatch_group_wait(completion,dispatch_time(DISPATCH_TIME_NOW,25*NSEC_PER_MSEC))==0;
    dispatch_release(completion);return done;
}

/* 0 is pending, 1 is verified, -1 failed. A queued placement is never treated
 * as a completed placement. Only the worker accesses Accessibility. */
static int hwm_zoom_native_position(struct window *w,CGPoint target,CGSize requestedSize,CGPoint resizeOrigin,CGRect *accepted)
{
    if(!w->ref) return -1; // No native anchor to adjust for a server-only tile.
    uint64_t epoch=atomic_load(&hwm_zoom_epoch);
    os_unfair_lock_lock(&hwm_zoom_lock);
    if(!hwm_zoom_jobs) hwm_zoom_jobs=[NSMutableDictionary new];
    TanaNativeZoomJob *job=hwm_zoom_jobs[@(w->id)];
    if(job && job->epoch==epoch && job->pid==w->application->pid &&
       CFEqual(job->element,w->ref) && CGPointEqualToPoint(job->target,target) &&
       (CGSizeEqualToSize(requestedSize,CGSizeZero) || CGSizeEqualToSize(job->requestedSize,requestedSize)) &&
       (job->running || job->success || hwm_now()-job->completedAt<.1)) {
        int state=job->running ? 0 : job->success ? 1 : -1;
        if(state==1) *accepted=job->accepted;
        os_unfair_lock_unlock(&hwm_zoom_lock); return state;
    }
    if(job && job->running) { os_unfair_lock_unlock(&hwm_zoom_lock); return 0; }
    job=[[[TanaNativeZoomJob alloc]init]autorelease];
    job->element=CFRetain(w->ref); job->epoch=epoch; job->pid=w->application->pid;
    if(w->application->ref)job->application=CFRetain(w->application->ref);
    job->target=target; job->running=true;
    job->completion=dispatch_group_create();dispatch_group_enter(job->completion);
    job->requestedSize=requestedSize;job->resizeOrigin=resizeOrigin;
    if(requestedSize.width>0)++hwm_resize_operations;
    hwm_zoom_jobs[@(w->id)]=job;
    if(!hwm_zoom_group) hwm_zoom_group=dispatch_group_create();
    uint32_t wid=w->id;
    os_unfair_lock_unlock(&hwm_zoom_lock);
    dispatch_group_async(hwm_zoom_group,hwm_ax_queue(),^{ @autoreleasepool {
        bool ok=false; CGRect native=CGRectNull;AXError finalError=kAXErrorFailure;
        if(job->epoch==atomic_load(&hwm_zoom_epoch)) {
            AXUIElementSetMessagingTimeout(job->element,.2f);
            AXError error=kAXErrorSuccess;
            // Position-only AX writes can also animate the app's native
            // window for a quarter second after the camera has stopped.
            // Share the same per-application gate through the last write.
            if(job->application)AXUIElementSetMessagingTimeout(job->application,.2f);
            TanaAXAppBurst *burst=hwm_ax_app_begin(job->application);
            if(job->requestedSize.width>0) {
                AXValueRef origin=AXValueCreate(kAXValueTypeCGPoint,&job->resizeOrigin);
                error=origin && job->epoch==atomic_load(&hwm_zoom_epoch) ?
                    AXUIElementSetAttributeValue(job->element,kAXPositionAttribute,origin) : kAXErrorCannotComplete;
                if(origin)CFRelease(origin);
                if(error==kAXErrorSuccess && job->epoch==atomic_load(&hwm_zoom_epoch)) {
                    AXValueRef size=AXValueCreate(kAXValueTypeCGSize,&job->requestedSize);
                    error=size ? AXUIElementSetAttributeValue(job->element,kAXSizeAttribute,size) : kAXErrorFailure;
                    if(size)CFRelease(size);
                }
                /* Keep the safe anchor until the application's actual size
                 * lands. Moving it back early can constrain a deferred resize. */
                if(error==kAXErrorSuccess) {
                    bool landed=false;
                    // Polled finely: each window hands over as soon as it lands,
                    // not on the next 10 ms boundary. The total wait is unchanged.
                    for(int i=0;i<200 && job->epoch==atomic_load(&hwm_zoom_epoch);i++) {
                        if(SLSGetWindowBounds(g_connection,wid,&native)==kCGErrorSuccess &&
                           fabs(native.size.width-job->requestedSize.width)<1.1 && fabs(native.size.height-job->requestedSize.height)<1.1) {landed=true;break;}
                        usleep(2000);
                    }
                    if(!landed)error=kAXErrorCannotComplete;
                }
            }
            if(error==kAXErrorSuccess && job->epoch==atomic_load(&hwm_zoom_epoch)) {
                AXValueRef value=AXValueCreate(kAXValueTypeCGPoint,&job->target);
                error=value ? AXUIElementSetAttributeValue(job->element,kAXPositionAttribute,value) : kAXErrorFailure;
                if(value)CFRelease(value);
            }
            hwm_ax_app_end(burst);
            CFTypeRef position=NULL; CGPoint point=CGPointZero;
            if(error==kAXErrorSuccess && AXUIElementCopyAttributeValue(job->element,kAXPositionAttribute,&position)==kAXErrorSuccess &&
               position && CFGetTypeID(position)==AXValueGetTypeID() && AXValueGetValue(position,kAXValueTypeCGPoint,&point)) {
                /* Verify AppKit against native bounds while the card may
                 * still have locked presentation bounds. Reveal separately
                 * checks the untransformed surface. */
                for(int i=0;i<60;i++) {
                    if(SLSGetWindowBounds(g_connection,wid,&native)==kCGErrorSuccess &&
                       fabs(native.origin.x-point.x)<1.1 && fabs(native.origin.y-point.y)<1.1) { ok=true; break; }
                    usleep(2000);
                }
            }
            if(position) CFRelease(position);
            finalError=error;
        }
        os_unfair_lock_lock(&hwm_zoom_lock);
        job->success=ok && job->epoch==atomic_load(&hwm_zoom_epoch); job->accepted=native; job->error=finalError; job->completedAt=hwm_now();job->running=false;
        os_unfair_lock_unlock(&hwm_zoom_lock);
        dispatch_group_leave(job->completion);
        hwm_wake();
    }});
    return 0;
}

static NSArray *hwm_zoom_native_diagnostics(void)
{
    NSMutableArray *rows=[NSMutableArray array];os_unfair_lock_lock(&hwm_zoom_lock);
    for(NSNumber *wid in hwm_zoom_jobs) {
        TanaNativeZoomJob *job=hwm_zoom_jobs[wid];
        [rows addObject:@{@"id":wid,@"running":@(job->running),@"success":@(job->success),@"error":@(job->error),
            @"requestedSize":@[@(job->requestedSize.width),@(job->requestedSize.height)],
            @"acceptedSize":@[@(job->accepted.size.width),@(job->accepted.size.height)]}];
    }
    os_unfair_lock_unlock(&hwm_zoom_lock);return rows;
}

/* Set by the last native render: what remains is only placements still in
 * flight. Each one wakes the clock when it finishes, so there is no need to
 * keep drawing frames (and reading every window's bounds) until then. */
static bool hwm_zoom_waiting_only;
static void hwm_zoom_native_adopt(struct view *view,struct window *w,CGRect native,double now)
{
    bool tiling_adoption=(fabs(w->strip_width-native.size.width)>.5 || fabs(w->strip_height-native.size.height)>.5) &&
        hwm_tile_split_begin_renderer_adoption(view,w);
    w->strip_native_failures=0;w->strip_native_riding=false;
    w->strip_native_verified_at=now;
    w->strip_native_verified_epoch=atomic_load(&hwm_zoom_epoch);
    w->frame=native;w->strip_last_frame=native;
    w->strip_width=native.size.width;w->strip_height=native.size.height;
    if(tiling_adoption) hwm_tile_split_end_renderer_adoption(view);
    w->strip_transform_dirty=false;w->strip_native_move_pending=w->strip_native_move_confirmed=false;w->strip_size_pending=false;
    w->strip_native_resize_pending=w->strip_native_resize_pending && now<w->strip_native_resize_until;
    w->strip_from_width=w->strip_width;w->strip_from_height=w->strip_height;
    [hwm_zoom_restore_sizes removeObject:@(w->id)];
    // Keep a settled tile settled, including when subtraction rounds down.
    w->strip_start=nextafter(now-hwm_duration,-INFINITY);
}

/* The compositor owns motion for the entire plane. At rest, place native
 * AppKit frames behind their unchanged locked bounds, then clear each lock
 * only when doing so cannot move or hide a visible pixel. */
/* Native bounds of the windows a native frame places, one query a frame
 * rather than two or three round trips per window: at 100% a drag, a pinch
 * coming to rest and every landing frame run this on each display refresh. */

/* Only visible tiles need native positions. Keep each window beside its
 * result across the projection and handoff passes. Offscreen windows never
 * consume batch slots or force visible windows into individual reads. */
typedef struct {
    struct window *window;
    struct window_node *node;
    CGRect desired, native, shown;
} HWMNativeTile;
#ifndef HWM_ZOOM_READ_BOUNDS
#define hwm_zoom_read_bounds hwm_plane_native_bounds
#include "plane_snapshot.m"
#else
/* Deterministic mock boundary for the native handoff unit tests. */
static bool hwm_zoom_snapshot(HWMNativeTile *tiles,int count,uint64_t epoch)
{
    (void)epoch;
    for(int base=0;base<count;base+=64) {
        uint32_t ids[64]; CGRect bounds[64],shown[64]; bool found[64];
        int n=count-base<64 ? count-base : 64;
        for(int i=0;i<n;i++) ids[i]=tiles[base+i].window->id;
        hwm_zoom_read_bounds(ids,n,bounds,shown,found);
        for(int i=0;i<n;i++) {
            tiles[base+i].native=found[i] ? bounds[i] : CGRectNull;
            tiles[base+i].shown=found[i] ? shown[i] : CGRectNull;
        }
    }
    return true;
}
#endif
static double hwm_rendered_camera_y,hwm_rendered_plane_scale; // With hwm_rendered_offset: the camera of the frame last drawn.
/* A native frame can match for a few frames before AppKit moves it back
 * under the menu bar or onto one display. In that zone the projection
 * owns the visible position even after AX acknowledges the request. */
static bool hwm_zoom_keep_projection(CGRect desired,CGRect screen)
{
    return desired.origin.y<screen.origin.y-.5 || hwm_planes_overlaps_other(desired);
}
static bool hwm_zoom_render_native(struct view *view,double now)
{
    hwm_plane_selecting=false;hwm_plane_fit_active=false;hwm_zoom_waiting_only=false;
    bool pending=false,unready=false,batched=false,waiting=false;
    CGRect bounds=hwm_bounds(view),screen=hwm_screen(view),surface=hwm_display_surface(view);
    double camera_x=hwm_offset(view,now),camera_y=hwm_plane_camera_y(now);
    hwm_rendered_offset=camera_x;hwm_rendered_camera_y=camera_y;hwm_rendered_plane_scale=1;hwm_visibility_prepare(view,now);
    HWMNativeTile local[64], *tiles=local;
    int count=0, hides=0, capacity=64; uint64_t seen=0;
    uint64_t epoch=atomic_load(&hwm_zoom_epoch);
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!w || !w->application || !w->strip_initialized || w->id==hwm_drag_window || w->id==hwm_edge_window)continue;
        // Whole points, as native frames are. At 100% the camera comes to rest
        // on whole points (hwm_plane_set_camera), where hwm_render agrees.
        CGRect desired=CGRectMake(round(bounds.origin.x)+round(w->strip_world_x)-round(camera_x),
                                  round(bounds.origin.y)+round(w->strip_world_y)-round(camera_y),w->strip_width,w->strip_height);
        bool hidden=hwm_workflow_tab_hidden(w) || !CGRectIntersectsRect(desired,surface);
        if(hidden && w->strip_offscreen && !hwm_visibility_has_companion(w->id)) continue;
        // Border paints, label retirement and AX completions can each
        // wake a settled camera. Reuse only a recent verified native frame
        // in the same placement epoch, never a projection or a pending move.
        if(!hidden && !hwm_zoom_keep_projection(desired,screen) && w->strip_native_verified_epoch==epoch && now-w->strip_native_verified_at<.25 &&
           !w->strip_offscreen && !w->strip_transform_dirty && !w->strip_plane_scaled && !w->strip_plane_carried &&
           !w->strip_native_riding && !w->strip_size_pending && !w->strip_native_move_pending && !w->strip_native_resize_pending &&
           !w->strip_fullscreen_probe && w->strip_last_plane_scale==1 && w->strip_last_offset==camera_x &&
           w->strip_last_camera_y==camera_y && CGRectEqualToRect(desired,w->strip_last_frame) &&
           CGRectEqualToRect(desired,w->frame) && !hwm_zoom_size_restoring(w->id) && !hwm_resize_busy(w)) {
            n->area=(struct area){desired.origin.x,desired.origin.y,desired.size.width,desired.size.height};
            continue;
        }
        // During a display handoff the same id can occur in two leaves.
        // WindowServer returns one result per id. A duplicate slot would
        // wait for a missing sample on every refresh.
        uint64_t bit=UINT64_C(1)<<(w->id&63);
        if(seen&bit) {
            int j=0;
            while(j<count && tiles[j].window!=w) ++j;
            if(j<count) continue;
        }
        seen|=bit;
        if(count+hides==capacity) {
            HWMNativeTile *more=malloc(sizeof(*more)*capacity*2);
            if(!more) { if(tiles!=local) free(tiles); return true; }
            memcpy(more,tiles,sizeof(*more)*count);
            if(hides) memcpy(more+capacity*2-hides,tiles+capacity-hides,sizeof(*more)*hides);
            if(tiles!=local) free(tiles);
            tiles=more; capacity*=2;
        }
        // Hide only after the visible snapshot succeeds. Otherwise an
        // interrupted camera change can show the outgoing windows gone
        // while their replacements are still waiting for native bounds.
        if(hidden) { tiles[capacity-++hides].window=w; continue; }
        tiles[count++]=(HWMNativeTile){w,n,desired,CGRectNull,CGRectNull};
    }
    if(!hwm_zoom_snapshot(tiles,count,epoch)) {
        if(tiles!=local) free(tiles);
        hwm_zoom_waiting_only=true; return true; // completion wakes the clock
    }
    if(hides) {
        hwm_batch_begin_plane(); batched=true;
        for(int i=capacity-hides;i<capacity;i++) {
            struct window *w=tiles[i].window;
            hwm_visibility_set(w,true,CGRectNull);
            if(!w->strip_offscreen) pending=true;
        }
    }
    for(int i=0;i<count;i++) {
        struct window *w=tiles[i].window;
        struct window_node *n=tiles[i].node;
        CGRect desired=tiles[i].desired;
        /* Mostly over another display: a native frame there would make macOS
         * give the window to that display's desktop. It is drawn by its
         * transform alone and its native frame stays (plane_displays.m). */
        bool locked=hwm_planes_spills(desired) || hwm_zoom_keep_projection(desired,screen);
        CGRect native=tiles[i].native;
        /* A notification can precede its WindowServer size. Keep sampling
         * through its deadline, and do not adopt an older snapshot while a
         * just-submitted AX resize may still be landing. */
        if(w->strip_native_resize_pending && now<w->strip_native_resize_until) pending=true;
        if(w->strip_size_pending && (hwm_resize_busy(w) || now-w->strip_size_sent_at<.25)) {
            pending=unready=true; continue;
        }
        if(CGRectIsNull(native)) {pending=unready=true;continue;}
        // A display-sized frame may be native fullscreen: ask before placing it.
        if(!hwm_fullscreen_frame_adoptable(w,native)) {pending=true;continue;}
        // A recently restored surface may still have a different native
        // size. The next pan must preserve the projection's size ratio.
        if(hwm_zoom_size_restoring(w->id)) w->frame=native;
        // A constrained tile can stay projected indefinitely. Once an
        // eligible snapshot has arrived, age out its resize notification
        // here too, so the idle sweep can repair a lost presentation.
        if(locked && now>=w->strip_native_resize_until && !hwm_resize_busy(w))
            w->strip_native_resize_pending=false;
        if(!w->ref || w->application->firefox_ax_unavailable) {
            // Restoring an old size would leave the tile projected forever
            // when the only available operation is a server move.
            bool tiling_adoption=hwm_tile_split_begin_renderer_adoption(view,w);
            w->strip_from_width=w->strip_width=desired.size.width=native.size.width;
            w->strip_from_height=w->strip_height=desired.size.height=native.size.height;
            if(tiling_adoption) hwm_tile_split_end_renderer_adoption(view);
        } else if(![hwm_zoom_restore_sizes containsObject:@(w->id)] && !hwm_resize_busy(w) &&
           fabs(w->strip_from_width-w->strip_width)<1 && fabs(w->strip_from_height-w->strip_height)<1 &&
           (fabs(native.size.width-w->strip_width)>1 || fabs(native.size.height-w->strip_height)>1)) {
            bool tiling_adoption=hwm_tile_split_begin_renderer_adoption(view,w);
            w->strip_width=desired.size.width=native.size.width;w->strip_height=desired.size.height=native.size.height;
            if(tiling_adoption) hwm_tile_split_end_renderer_adoption(view);
        }
        // A cached destination says what was sent, not necessarily what
        // WindowServer displays. Re-lock a lost or dirty projection before
        // revealing it, including a tile whose cached origin never changed.
        CGRect shown=tiles[i].shown;
        bool lost=(w->strip_plane_scaled || w->strip_transform_dirty) && !CGRectIsNull(shown) &&
            (fabs(shown.origin.x-desired.origin.x)>1.1 || fabs(shown.origin.y-desired.origin.y)>1.1 ||
             fabs(shown.size.width-desired.size.width)>1.1 || fabs(shown.size.height-desired.size.height)>1.1);
        bool project=w->strip_offscreen || lost || w->strip_plane_carried ||
            (w->strip_transform_dirty && (w->strip_plane_scaled || CGRectIsNull(shown))) ||
            (w->strip_plane_scaled || locked ?
                !w->strip_plane_scaled || !CGRectEqualToRect(w->strip_last_frame,desired) || w->strip_last_plane_scale!=1 :
                fabs(native.origin.x-desired.origin.x)>1.1 || fabs(native.origin.y-desired.origin.y)>1.1 ||
                fabs(native.size.width-desired.size.width)>1.1 || fabs(native.size.height-desired.size.height)>1.1);
        if(project) {
            if(!batched) {hwm_batch_begin_plane();batched=true;}
            if(!scripting_addition_set_plane_transform_xy(w->id,desired.origin.x,desired.origin.y,
                 desired.size.width/native.size.width,desired.size.height/native.size.height)) {
                w->strip_transform_dirty=true; tiles[i].native=CGRectNull;
                hwm_backend_ok=false; pending=unready=true; continue;
            }
            w->strip_transform_dirty=false;
            w->strip_plane_scaled=true; w->strip_plane_carried=false; w->strip_native_riding=false;
            tiles[i].shown=CGRectNull; // The transform postdates the snapshot.
        }
        w->strip_last_frame=desired;w->strip_last_offset=camera_x;w->strip_last_camera_y=camera_y;w->strip_last_plane_scale=1;
        hwm_visibility_set(w,false,desired);
        if(w->strip_offscreen) pending=unready=true;
        n->area=(struct area){desired.origin.x,desired.origin.y,desired.size.width,desired.size.height};
    }
    if(batched)hwm_batch_end();
    /* All visible projections must be committed before any app can move its
     * native frame underneath them. Only this frame's own projections need
     * waiting for: settling whatever else the frame holds (a drag's move)
     * made every drag frame wait on Dock's reply. */
    if(batched && !hwm_batch_settle()) { if(tiles!=local) free(tiles); return true; }
    struct window *resets[64];CGRect reset_frames[64];int reset_count=0;

    for(int i=0;i<count;i++) {
        struct window *w=tiles[i].window;
        if(w->strip_offscreen || w->strip_fullscreen_probe) continue;
        if(w->strip_size_pending && (hwm_resize_busy(w) || now-w->strip_size_sent_at<.25)) continue;
        // The projections above move no native frame: the snapshot still holds.
        CGRect desired=w->strip_last_frame,native=tiles[i].native,accepted=CGRectNull;
        if(CGRectIsNull(native) || hwm_resize_busy(w)) {pending=unready=true;continue;}
        bool resize=(fabs(native.size.width-desired.size.width)>1 || fabs(native.size.height-desired.size.height)>1) &&
            ([hwm_zoom_restore_sizes containsObject:@(w->id)] || fabs(w->strip_from_width-w->strip_width)>1 || fabs(w->strip_from_height-w->strip_height)>1);
        // An offscreen midpoint is inconclusive. A corner can be on the
        // other display and AppKit can pull the title bar onto that screen,
        // taking the entire window to its Space. Do not move its AX frame.
        bool spills=hwm_planes_overlaps_other(desired) || hwm_planes_spills(desired);
        // A visible edge of a saved tile may be on this display while its
        // center lies on a smaller monitor. Resize at the safe home anchor,
        // never at the other monitor's origin or after the first pan.
        if(spills && !resize) {
            if(fabs(native.size.width-desired.size.width)<=1 && fabs(native.size.height-desired.size.height)<=1) {
                w->strip_size_pending=false;
                [hwm_zoom_restore_sizes removeObject:@(w->id)];
            }
            continue;
        }
        int state;
        if(!w->ref || w->application->firefox_ax_unavailable) {
            // A Firefox document whose app stopped answering AX. Retain its
            // actual size and verify the server move on a later frame.
            if(fabs(native.origin.x-desired.origin.x)>1.1 || fabs(native.origin.y-desired.origin.y)>1.1) {
                hwm_batch_begin();
                bool ok=scripting_addition_move_window(w->id,desired.origin.x,desired.origin.y);
                hwm_batch_end();
                if(ok && !CGPointEqualToPoint(w->strip_server_moved,desired.origin)) pending=true;
                if(ok) w->strip_server_moved=desired.origin;
                else hwm_backend_ok=false;
                unready=true;
                continue;
            }
            accepted=native; state=1;
        } else state=hwm_zoom_native_position(w,spills ? bounds.origin : desired.origin,
                                               resize?desired.size:CGSizeZero,bounds.origin,&accepted);
        if(state==0) {waiting=unready=true;continue;}
        if(state<0) {
            unready|=w->strip_plane_scaled;
            /* A busy application misses the AX timeout. Left alone, the window
             * stayed drawn away from its native frame (or, after riding, away
             * from where AppKit believes it is) until the camera next moved,
             * and every menu or panel it opened appeared detached. */
            if((w->strip_plane_scaled || w->strip_native_riding) && w->strip_native_failures<6) {
                int64_t delay=(int64_t)(100*NSEC_PER_MSEC)<<w->strip_native_failures; ++w->strip_native_failures;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay),dispatch_get_main_queue(),^{ hwm_wake(); });
            }
            continue;
        }
        if(w->strip_plane_scaled && (spills || hwm_zoom_keep_projection(desired,screen))) {
            // Acknowledge any applied resize without releasing the position
            // lock. Never force a clamped title bar through a second move.
            if(!CGRectIsNull(native) && fabs(native.size.width-desired.size.width)<=1.1 &&
               fabs(native.size.height-desired.size.height)<=1.1) {
                w->strip_size_pending=false;
                w->strip_from_width=desired.size.width; w->strip_from_height=desired.size.height;
                [hwm_zoom_restore_sizes removeObject:@(w->id)];
            }
            continue;
        }
        // The worker may have finished since the snapshot was taken.
        bool aligned=fabs(native.origin.x-desired.origin.x)<=1.1 && fabs(native.origin.y-desired.origin.y)<=1.1 &&
            fabs(native.size.width-desired.size.width)<=1.1 && fabs(native.size.height-desired.size.height)<=1.1;
        // If AppKit confirmed the very frame we just sampled (including
        // a clamped titlebar), another synchronous query adds no evidence.
        if(!aligned && !CGRectEqualToRect(native,accepted)) {
            // A worker may have landed during this tick. Never clear a
            // lock against a presentation sampled before that move.
            if(SLSGetWindowBounds(g_connection,w->id,&native)!=kCGErrorSuccess) {pending=unready=true;continue;}
            if(!CGRectEqualToRect(native,tiles[i].native)) tiles[i].shown=CGRectNull;
        }
        if(w->strip_plane_scaled) {
            // AppKit can clamp an above-screen native titlebar. Keep that
            // window visible at its correct plane position until it can align.
            // A clamp is not a reason to hide it or retry the same AX move.
            if(fabs(native.origin.x-desired.origin.x)>1.1 || fabs(native.origin.y-desired.origin.y)>1.1 ||
               fabs(native.size.width-desired.size.width)>1.1 || fabs(native.size.height-desired.size.height)>1.1) {
                unready=true;continue;
            }
            // Verify native and presented bounds from the SAME sample.
            // A newly projected window stays locked until the next tick.
            CGRect shown=tiles[i].shown;
            if(reset_count>=64 || CGRectIsNull(shown) || fabs(shown.origin.x-native.origin.x)>1.1 ||
               fabs(shown.origin.y-native.origin.y)>1.1 || fabs(shown.size.width-native.size.width)>1.1 ||
               fabs(shown.size.height-native.size.height)>1.1) {pending=unready=true;continue;}
            resets[reset_count]=w;reset_frames[reset_count++]=native;
            continue;
        }
        hwm_zoom_native_adopt(view,w,native,now);
    }
    if(tiles!=local) free(tiles);
    if(reset_count) {
        /* One compositor transaction and one acknowledgement for every window
         * whose native frame landed, so they hand over together. */
        hwm_plane_reset_transforms(resets,reset_count);
        for(int i=0;i<reset_count;i++) {
            if(resets[i]->strip_plane_scaled) {pending=unready=true;continue;}
            hwm_zoom_native_adopt(view,resets[i],reset_frames[i],now);
        }
    }
    hwm_plane_selecting=false;hwm_plane_fit_active=false;
    (void)unready;
    hwm_zoom_waiting_only=waiting && !pending;
    return pending || waiting;
}
