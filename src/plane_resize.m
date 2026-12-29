/* Own edge drags from press through release. AppKit's native resize loop uses
 * its independent native anchor, so it must not run beside plane resizing. */
#include "plane_resize_geometry.h"
_Static_assert(HANDLE_LEFT==HWM_EDGE_LEFT && HANDLE_TOP==HWM_EDGE_TOP &&
               HANDLE_RIGHT==HWM_EDGE_RIGHT && HANDLE_BOTTOM==HWM_EDGE_BOTTOM,"resize edge flags");
typedef struct { uint32_t id; CGRect frame; double camera_x,camera_y,camera_scale; bool resizable; } HWMPlaneResizeHit;
typedef struct { CGEventType type; CGPoint point; uint32_t id; unsigned direction; uint64_t generation; double camera_x,camera_y,camera_scale; } HWMPlaneResizeInput;
static CGRect hwm_feedback_plane_frame(struct view *view,struct window *w);
static os_unfair_lock hwm_resize_hit_lock=OS_UNFAIR_LOCK_INIT;
#include "plane_desktop_hits.h"
static HWMPlaneResizeHit hwm_resize_hits[HWM_MAX_HITS];
static size_t hwm_resize_hit_count;
static uint64_t hwm_resize_hit_revision;
static double hwm_published_scale=1;
static bool hwm_click_published_animating;
/* Below this zoom a click on a window opens it at 100% instead of reaching
 * the app; at or above it the app receives the click. 0 disables. */
static double hwm_zoom_click_threshold=.5;

static _Atomic bool hwm_resize_captured;
static bool hwm_resize_releasing;
static CGPoint hwm_resize_pointer_origin,hwm_resize_pointer;
static CGSize hwm_resize_requested;
static double hwm_resize_scale,hwm_resize_released_at;
static uint64_t hwm_resize_pointer_generation;
enum { HWM_PLANE_RESIZE_RELEASE_GRACE_MS=150, HWM_PLANE_RESIZE_RELEASE_TIMEOUT_MS=750 };

/* Tear down the plane-owned half of an interaction in one place. `true`
 * preserves event-tap capture for cancellation paths that still need to eat
 * the physical mouse-up; a replacement press always clears it. */
static bool hwm_plane_resize_abort_interaction(struct window *window,bool keep_capture_until_up)
{
    uint32_t owned_id=hwm_edge_window;
    bool active=hwm_resize_owned || owned_id;
    struct window *owned=window;
    if(!owned && owned_id) owned=window_manager_find_window(&g_window_manager,owned_id);
    struct view *view=hwm_view();
    if(owned && owned_id==owned->id && view && view_find_window_node(view,owned->id)) {
        hwm_edge_finish(owned,view);
        if(hwm_edge_changed) hwm_group_resize_finish(view,owned);
    } else if(owned) {
        owned->strip_native_resize_pending=true;
        owned->strip_native_resize_until=hwm_now()+.15;
        owned->strip_transform_dirty=true;
        hwm_wake();
    }
    hwm_resize_owned=false;
    hwm_resize_releasing=false;
    hwm_resize_released_at=0;
    hwm_resize_pointer_generation=0;
    hwm_edge_window=0;
    hwm_edge_direction=0;
    hwm_edge_changed=false;
    if(!keep_capture_until_up) atomic_store(&hwm_resize_captured,false);
    return active;
}
static void hwm_plane_resize_publish(struct view *view)
{
    HWMPlaneResizeHit hits[HWM_MAX_HITS]; size_t count=0;
    bool overflow=false;
    bool background=view && !hwm_view_live(view);
    if(view) for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!w || w->strip_offscreen || w->strip_close_ghost || hwm_workflow_tab_hidden(w) ||
           CGRectIsNull(w->strip_last_frame)) continue;
        /* Use the same current native-size reconciliation as the visible
         * feedback rectangle.  strip_last_frame supplies the presented
         * origin, while an async resize can make w->frame stale for a frame. */
        CGRect frame;
        if(background && w->strip_plane_scaled && w->strip_last_plane_scale>0) {
            // The transform can fit a constrained native size into the
            // requested rectangle. Use its full presented area for input.
            frame=w->strip_last_frame;
            frame.size.width*=w->strip_last_plane_scale;
            frame.size.height*=w->strip_last_plane_scale;
        } else frame=hwm_feedback_plane_frame(view,w);
        if(CGRectIsNull(frame)) continue;
        if(count<HWM_MAX_HITS) hits[count++]=(HWMPlaneResizeHit){w->id,frame,w->strip_last_offset,
            w->strip_last_camera_y,w->strip_last_plane_scale,window_check_flag(w,WINDOW_RESIZABLE)};
        else overflow=true;
    }
    CGRect screen=view ? hwm_screen(view) : CGRectNull;
    if(background) {
        // A background repair only changes the desktop's occupied area.
        // Leave the live pointer, focus and click/resize routing untouched.
        bool native=hwm_view_camera(view,hwm_now()).scale>=1;
        os_unfair_lock_lock(&hwm_resize_hit_lock);
        hwm_desktop_publish_hits(view->sid,screen,hits,count+overflow,native);
        os_unfair_lock_unlock(&hwm_resize_hit_lock);
        return;
    }
    atomic_store(&hwm_click_published_focus,g_window_manager.focused_window_id);
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    if(view) hwm_desktop_publish_hits(view->sid,screen,hits,count+overflow,hwm_plane_scale>=1 && !hwm_camera_animating);
    hwm_click_published_animating=hwm_camera_animating;
    bool changed=count!=hwm_resize_hit_count;
    for(size_t i=0;!changed && i<count;i++)
        changed=hits[i].id!=hwm_resize_hits[i].id || !CGRectEqualToRect(hits[i].frame,hwm_resize_hits[i].frame);
    if(changed) ++hwm_resize_hit_revision;
    memcpy(hwm_resize_hits,hits,count*sizeof(*hits)); hwm_resize_hit_count=count; hwm_published_scale=hwm_plane_scale;
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
}
/* Published geometry and deliberate interaction history decide whether a
 * plain click selects a window or belongs to app content. The tap never
 * queries Accessibility or reads mutable window objects. */
/* Reuse a recent hit only while the pointer, focused app, and published
 * visible geometry stay unchanged. A new location or phase is resolved at
 * once, even if another app was scrolled less than 250 ms ago. */
static void hwm_plane_click_native_scroll(CGEventRef event)
{
    static struct { CGPoint point; uint32_t id,focus; uint64_t revision; double time; } cached;
    if(CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase)) return;
    if(CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1)==0 &&
       CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2)==0 &&
       CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1)==0 &&
       CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2)==0) return;
    double now=hwm_now();
    CGPoint point=CGEventGetLocation(event),local; uint32_t id=0; int owner=0;
    uint32_t focus=atomic_load(&hwm_click_published_focus);
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    uint64_t revision=hwm_resize_hit_revision;
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    bool began=(CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase)&1)!=0;
    if(cached.id && !began && now>=cached.time && now-cached.time<.25 &&
       cached.revision==revision && cached.focus==focus && CGPointEqualToPoint(cached.point,point)) {
        hwm_click_interaction(cached.id,now);
        return;
    }
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
    if(owner==g_connection) {
        if(!hwm_plane_overlay_owns(id)) { cached.id=0; return; }
        hwm_plane_overlay_look_through(&point,&local,&id,&owner);
    }
    bool managed=false;
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    for(size_t i=0;i<hwm_resize_hit_count;i++)
        if(hwm_resize_hits[i].id==id && CGRectContainsPoint(hwm_resize_hits[i].frame,point)) { managed=true; break; }
    revision=hwm_resize_hit_revision;
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    cached=(__typeof__(cached)){point,managed ? id : 0,focus,revision,now};
    if(managed) hwm_click_interaction(id,now);
}
/* Published hit geometry only: no synchronous Accessibility on the tap. */
static bool hwm_plane_content_hit(CGEventRef event,uint32_t *window)
{
    CGPoint point=CGEventGetLocation(event),local; uint32_t id=0; int owner=0;
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
    if(owner==g_connection) {
        if(!hwm_plane_overlay_owns(id)) return false;
        hwm_plane_overlay_look_through(&point,&local,&id,&owner);
    }
    HWMPlaneResizeHit hit={0};
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    for(size_t i=0;i<hwm_resize_hit_count;i++) if(hwm_resize_hits[i].id==id) { hit=hwm_resize_hits[i]; break; }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(!hit.id || !CGRectContainsPoint(hit.frame,point)) return false;
    double scale=hit.camera_scale>0?hit.camera_scale:1;
    if(point.y<hit.frame.origin.y+fmax(8,32*scale) ||
       hwm_plane_resize_hit_scaled((HWMPlaneRect){hit.frame.origin.x,hit.frame.origin.y,hit.frame.size.width,hit.frame.size.height},
                                   (HWMPlanePoint){point.x,point.y},scale)) return false;
    *window=id; return true;
}
static bool hwm_plane_center_click(CGEventRef event)
{
    if(hwm_suspended || hwm_overview_active || atomic_load(&hwm_resize_captured)) return false;
    CGEventFlags flags=CGEventGetFlags(event);
    bool modified=(flags&(kCGEventFlagMaskAlternate|kCGEventFlagMaskControl|kCGEventFlagMaskCommand|kCGEventFlagMaskShift))!=0;
    CGPoint point=CGEventGetLocation(event),local; uint32_t id=0; int owner=0;
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
    if(owner==g_connection) {
        if(!hwm_plane_overlay_owns(id)) return false;
        hwm_plane_overlay_look_through(&point,&local,&id,&owner);
    }
    HWMPlaneResizeHit hit={0}; double scale; bool animating;
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    scale=hwm_published_scale; animating=hwm_click_published_animating;
    for(size_t i=0;i<hwm_resize_hit_count;i++) if(hwm_resize_hits[i].id==id) { hit=hwm_resize_hits[i]; break; }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(!hit.id || !CGRectContainsPoint(hit.frame,point)) return false;
    if(modified) { hwm_click_native_pending=id; return false; }
    bool fn=(flags&kCGEventFlagMaskSecondaryFn)!=0;
    // Native title bars, traffic lights, edges and corners retain their own
    // click/drag semantics. This is geometry from the displayed frame, never
    // an Accessibility query on the event-tap thread.
    double shownScale=hit.camera_scale>0 ? hit.camera_scale : scale;
    bool chrome=point.y<hit.frame.origin.y+fmax(8,32*shownScale);
    unsigned edge=hwm_plane_resize_hit_scaled((HWMPlaneRect){hit.frame.origin.x,hit.frame.origin.y,hit.frame.size.width,hit.frame.size.height},(HWMPlanePoint){point.x,point.y},shownScale);
    bool eligible=!chrome && !edge;
    double now=hwm_now();
    os_unfair_lock_lock(&hwm_click_history_lock);
    bool landing=id==hwm_click_selected_window && animating && now>=hwm_click_selected_time && now-hwm_click_selected_time<.45;
    bool single=CGEventGetIntegerValueField(event,kCGMouseEventClickState)<=1;
    bool capture=(fn || (eligible && landing)) ||
        hwm_plane_click_should_select(&hwm_click_history,(HWMPlaneClickContext){.window=id,.now=now,.scale=shownScale,.far_threshold=hwm_zoom_click_threshold,.eligible=eligible && single});
    os_unfair_lock_unlock(&hwm_click_history_lock);
    if(!capture) hwm_click_native_pending=id;
    return capture;
}
static bool hwm_plane_resize_event(CGEventType type,CGEventRef event)
{
    bool captured=atomic_load(&hwm_resize_captured);
    /* A new physical left press terminates a predecessor whose up never
     * arrived.  Drop only tap capture here: the queued replacement down owns
     * serialized teardown of the old model session.  If it is not another
     * eligible edge press, its native stream must remain whole. */
    if(captured && type==kCGEventLeftMouseDown) {
        atomic_store(&hwm_resize_captured,false);
        captured=false;
    }
    if(captured && type!=kCGEventLeftMouseDragged && type!=kCGEventLeftMouseUp) return false;
    if(!captured && (type!=kCGEventLeftMouseDown || hwm_paused || hwm_plane_selecting || hwm_overview_active || hwm_suspended ||
       (CGEventGetFlags(event)&(kCGEventFlagMaskAlternate|kCGEventFlagMaskControl|kCGEventFlagMaskCommand|kCGEventFlagMaskShift)))) return false;
    CGPoint point=CGEventGetLocation(event); uint32_t id=0; unsigned direction=0;
    double camera_x=0,camera_y=0,camera_scale=0;
    if(!captured) {
        CGPoint local; int owner=0;
        SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
        if(owner==g_connection) {
            if(!hwm_plane_overlay_owns(id)) return false; // Keep interactive native panels intact.
            hwm_plane_overlay_look_through(&point,&local,&id,&owner);
        }
        os_unfair_lock_lock(&hwm_resize_hit_lock);
        for(size_t i=0;i<hwm_resize_hit_count;i++) if(hwm_resize_hits[i].id==id && hwm_resize_hits[i].resizable) {
            CGRect f=hwm_resize_hits[i].frame;
            direction=hwm_plane_resize_hit_scaled((HWMPlaneRect){f.origin.x,f.origin.y,f.size.width,f.size.height},(HWMPlanePoint){point.x,point.y},hwm_resize_hits[i].camera_scale);
            camera_x=hwm_resize_hits[i].camera_x;
            camera_y=hwm_resize_hits[i].camera_y;
            camera_scale=hwm_resize_hits[i].camera_scale;
            break;
        }
        os_unfair_lock_unlock(&hwm_resize_hit_lock);
        /* The narrow perimeter is resize chrome on every side. The rest of
         * the title bar remains available for native dragging. */
        if(!direction) return false;
    }
    HWMPlaneResizeInput *input=malloc(sizeof(*input));
    if(!input) { if(type==kCGEventLeftMouseUp) atomic_store(&hwm_resize_captured,false); return captured; }
    *input=(HWMPlaneResizeInput){type,point,id,direction,hwm_pointer_sample_generation_for_event(type),camera_x,camera_y,camera_scale};
    atomic_store(&hwm_resize_captured,type!=kCGEventLeftMouseUp);
    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,input,HWM_PLANE_RESIZE);
    return true;
}
static void hwm_plane_resize_input(HWMPlaneResizeInput *input)
{
    struct view *view=hwm_view();
    if(input->type==kCGEventLeftMouseDown && view) {
        /* The event tap can queue an old press behind a newer one.  A stale
         * press must not tear down the session that superseded it. */
        if(hwm_resize_owned && input->generation && hwm_resize_pointer_generation &&
           input->generation<hwm_resize_pointer_generation) { free(input); return; }
        /* This queued down already claimed the replacement physical press at
         * the tap. Retiring its missing-up predecessor must not clear that new
         * press's capture before its drag and up arrive. */
        if(hwm_resize_owned) hwm_plane_resize_abort_interaction(NULL,true);
        struct window *w=window_manager_find_window(&g_window_manager,input->id);
        if(w && view_find_window_node(view,w->id) && !hwm_paused && !hwm_suspended) {
            (void)hwm_ax_cancel_resize(w->id);
            bool displayed_camera=isfinite(input->camera_x) && isfinite(input->camera_y) &&
                isfinite(input->camera_scale) && input->camera_scale>0;
            if(displayed_camera) hwm_plane_transition_to(view,input->camera_x,input->camera_y,input->camera_scale,false);
            else {
                /* Direct fixture callers from older integrations have no
                 * presentation snapshot; preserve their current-camera path. */
                hwm_plane_camera_stop(view,hwm_now());
                hwm_plane_set_camera(view,hwm_offset(view,hwm_now()),hwm_plane_camera_y(hwm_now()),false);
            }
            CGRect native=w->frame; SLSGetWindowBounds(g_connection,w->id,&native);
            hwm_edge_window=w->id; hwm_edge_origin=native; hwm_edge_direction=input->direction;
            hwm_edge_world_x=w->strip_world_x; hwm_edge_world_y=w->strip_world_y; hwm_edge_changed=false;
            hwm_group_resize_begin(view,w,input->direction);
            hwm_nav_pending=false; hwm_nav_window=0;
            hwm_resize_owned=true; hwm_resize_releasing=false;
            hwm_resize_pointer_origin=hwm_resize_pointer=input->point;
            hwm_resize_requested=native.size; hwm_resize_scale=displayed_camera?input->camera_scale:hwm_plane_scale;
            hwm_resize_pointer_generation=input->generation;
            w->strip_size_pending=false; hwm_hold_focus(); hwm_wake();
        }
    } else if(hwm_resize_owned && input->generation==hwm_resize_pointer_generation &&
              !hwm_pointer_sample_generation_is_aborted(input->generation)) {
        /* The tap may publish mouse-up before an older queued drag reaches
         * this thread. Once the terminal point is sampled, that drag cannot
         * replace it and roll the accepted size back. */
        if(hwm_resize_releasing && input->type==kCGEventLeftMouseDragged) { free(input); return; }
        hwm_resize_pointer=input->point;
        if(input->type==kCGEventLeftMouseUp) { hwm_resize_releasing=true; hwm_resize_released_at=hwm_now(); }
        hwm_wake();
    }
    free(input);
}
static void hwm_plane_resize_tick(struct view *view,double now)
{
    if(!hwm_resize_owned) return;
    struct window *w=window_manager_find_window(&g_window_manager,hwm_edge_window);
    if(!w || !view || !view_find_window_node(view,w->id) || hwm_paused || hwm_suspended || hwm_overview_active) {
        if(w) { w->strip_native_resize_pending=true; w->strip_native_resize_until=now+.15; w->strip_transform_dirty=true; }
        hwm_plane_resize_abort_interaction(w,true);
        // Keep consuming this press through mouse-up even if management pauses.
        return;
    }
    if(!hwm_resize_releasing) {
        CGPoint point;
        bool active=hwm_resize_pointer_generation &&
            hwm_pointer_sample_active_point_for_generation(hwm_resize_pointer_generation,&point);
        if(active || (hwm_resize_pointer_generation &&
                      hwm_pointer_sample_point_for_generation(hwm_resize_pointer_generation,&point))) {
            /* An up is sampled by the tap before its resize input reaches this
             * queue.  Its terminal point is still this press's final intended
             * size, even though the press is no longer active. */
            hwm_resize_pointer=point;
            if(!active) {
                hwm_resize_releasing=true; hwm_resize_released_at=now;
            }
        } else if(hwm_resize_pointer_generation || !atomic_load(&hwm_resize_captured)) {
            /* A missing/aborted press never substitutes a right click or later
             * left press from the global sample. */
            hwm_resize_releasing=true; hwm_resize_released_at=now;
        }
    }
    HWMPlaneRect target=hwm_plane_resize_target((HWMPlaneRect){hwm_edge_world_x,hwm_edge_world_y,hwm_edge_origin.size.width,hwm_edge_origin.size.height},
        (HWMPlanePoint){hwm_resize_pointer.x-hwm_resize_pointer_origin.x,hwm_resize_pointer.y-hwm_resize_pointer_origin.y},hwm_resize_scale,hwm_edge_direction);
    CGRect limited=hwm_group_resize_limit(CGRectMake(target.x,target.y,target.width,target.height));
    CGSize size=CGSizeMake(round(limited.size.width),round(limited.size.height));
    if(!CGSizeEqualToSize(size,hwm_resize_requested)) {
        if(!hwm_edge_changed) {
#ifdef HORIZONTAL_WM_H
            hwm_reconnect_forget(w->id);
#endif
            hwm_undo_capture(); hwm_edge_changed=true;
        }
        // Growing near the native display edge needs room for AppKit's size
        // constraint, but the visible projection stays under the same pointer.
        CGRect bounds=hwm_bounds(view),screen=hwm_screen(view); CGPoint anchor=w->frame.origin;
        if(anchor.x+size.width>CGRectGetMaxX(screen)) anchor.x=bounds.origin.x;
        if(anchor.y+size.height>CGRectGetMaxY(screen)) anchor.y=bounds.origin.y;
        if(!CGPointEqualToPoint(anchor,w->frame.origin)) {
            hwm_batch_begin();
            scripting_addition_move_window(w->id,anchor.x,anchor.y);
            scripting_addition_set_plane_transform(w->id,w->strip_last_frame.origin.x,w->strip_last_frame.origin.y,hwm_plane_scale);
            hwm_batch_end(); hwm_batch_settle(); w->frame.origin=anchor;
        }
        hwm_resize_requested=size;
        hwm_resize_submit(w,(CGRect){CGPointZero,size},true);
    }
    hwm_edge_update(w,view);
    if(hwm_resize_releasing && now-hwm_resize_released_at>=HWM_PLANE_RESIZE_RELEASE_GRACE_MS/1000.0 &&
       (!hwm_resize_busy(w) || now-hwm_resize_released_at>=HWM_PLANE_RESIZE_RELEASE_TIMEOUT_MS/1000.0)) {
        hwm_plane_resize_abort_interaction(w,false);
    }
}
