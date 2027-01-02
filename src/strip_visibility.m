/* AppKit can pull a completely off-screen window back to a display edge after
 * a WindowServer move. Keep it transparent until it has been positioned for
 * re-entry. Do not order it out: that changes application/window lifecycle. */
#include <pthread.h>
#include <stdatomic.h>
#include <limits.h>
#include "../vendor/yabai/src/misc/plane_transform.h"
#ifndef HWM_VISIBILITY_SCHEDULE
#define HWM_VISIBILITY_SCHEDULE(work) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),work)
#define HWM_VISIBILITY_OWNS_SCHEDULE 1
#endif
static NSMutableDictionary *hwm_visibility_companions;
/* The windows that have a companion, kept as plain ids: frames ask about
 * every window, and walking the companions (an array copied each time) for
 * each one cost every frame once any companion had been recorded. */
static uint64_t hwm_visibility_generation,hwm_visibility_parents_generation;
static uint32_t hwm_visibility_parents[128]; static int hwm_visibility_parent_count; static bool hwm_visibility_parents_overflow;
static bool hwm_visibility_has_companion(uint32_t wid)
{
    if(!hwm_visibility_companions.count) return false;
    if(hwm_visibility_parents_generation!=hwm_visibility_generation || !hwm_visibility_parents_generation) {
        hwm_visibility_parents_generation=hwm_visibility_generation; hwm_visibility_parent_count=0; hwm_visibility_parents_overflow=false;
        for(NSNumber *key in hwm_visibility_companions) {
            uint32_t parent=[hwm_visibility_companions[key][@"parent"] unsignedIntValue];
            if(hwm_visibility_parent_count<128) hwm_visibility_parents[hwm_visibility_parent_count++]=parent;
            else hwm_visibility_parents_overflow=true;
        }
    }
    if(hwm_visibility_parents_overflow) return true;
    for(int i=0;i<hwm_visibility_parent_count;i++) if(hwm_visibility_parents[i]==wid) return true;
    return false;
}
static NSMutableDictionary *hwm_external_border_surfaces;
static double hwm_visibility_scan=-100, hwm_visibility_frame=-100;
static double hwm_visibility_association_scan=-100;
static _Atomic bool hwm_visibility_check_scheduled;
#ifndef HWM_VISIBILITY_DELAYED_WAKE
#define HWM_VISIBILITY_DELAYED_WAKE(work) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),work)
#define HWM_VISIBILITY_OWNS_DELAYED_WAKE 1
#endif
static void hwm_visibility_schedule_check(void)
{
    bool expected=false;
    if(!atomic_compare_exchange_strong(&hwm_visibility_check_scheduled,&expected,true)) return;
    HWM_VISIBILITY_DELAYED_WAKE(^{
        atomic_store(&hwm_visibility_check_scheduled,false);
        hwm_wake();
    });
}
/* Called when a helper frame fails after accepting queued records. The
 * cached desired state may have landed nowhere; force the next render to
 * submit companion alpha and placement again. */
static void hwm_visibility_batch_failed(void)
{
    if(!hwm_visibility_companions.count) return;
    for(NSNumber *key in hwm_visibility_companions)
        hwm_visibility_companions[key][@"dirty"]=@YES;
    hwm_visibility_schedule_check();
}
/* Discovery snapshots are immutable. The worker publishes one under this
 * short lock; the render thread retains it, then validates every WindowServer
 * identity before touching a surface. */
static pthread_mutex_t hwm_visibility_snapshot_lock=PTHREAD_MUTEX_INITIALIZER;
static NSArray *hwm_visibility_border_snapshot;
static _Atomic bool hwm_visibility_discovery_pending;
static _Atomic bool hwm_visibility_discovery_ready;

static bool hwm_visibility_owned(uint32_t wid,pid_t pid)
{
    int owner=0; pid_t actual=0;
    return SLSGetWindowOwner(g_connection,wid,&owner)==kCGErrorSuccess &&
           SLSConnectionGetPID(owner,&actual)==kCGErrorSuccess && actual==pid;
}

static void hwm_visibility_record(struct window *w,uint32_t wid,pid_t pid,CGRect frame,CGRect parent)
{
    if(!w || !w->application) return;
    if(wid==w->id || hwm_visibility_companions[@(wid)]) return;
    float alpha=1;
    if(SLSGetWindowAlpha(g_connection,wid,&alpha)!=kCGErrorSuccess || alpha<=0) return;
    ++hwm_visibility_generation;
    hwm_visibility_companions[@(wid)]=[NSMutableDictionary dictionaryWithDictionary:
        @{@"id":@(wid),@"pid":@(pid),@"parent":@(w->id),@"parentPid":@(w->application->pid),
          @"alpha":@(alpha),@"hidden":@NO,@"dx":@(frame.origin.x-parent.origin.x),@"dy":@(frame.origin.y-parent.origin.y)}];
}

/* Each border's alpha is read here too, off the render thread: asking
 * WindowServer about every border window each half second cost frames. */
static NSArray *hwm_visibility_discover_borders(void)
{
#ifdef HWM_VISIBILITY_OWNS_SCHEDULE
    /* With the tool's process known, read only what is on screen, in one
     * query, and keep just its windows. A description of every window on
     * the system, twice a second, was the cost of running it beside Tana2D. */
    pid_t tool=atomic_load(&hwm_borders_pid);
    if(tool>0 && kill(tool,0)==0) {
        enum { HWM_BORDER_SCAN_MAX=1024 };
        uint32_t ids[HWM_BORDER_SCAN_MAX]; int count=0;
        if(SLSGetOnScreenWindowList(g_connection,0,HWM_BORDER_SCAN_MAX,ids,&count)==kCGErrorSuccess && count>0) {
            if(count>HWM_BORDER_SCAN_MAX) count=HWM_BORDER_SCAN_MAX;
            NSMutableArray *numbers=[NSMutableArray arrayWithCapacity:(NSUInteger)count];
            for(int i=0;i<count;i++) [numbers addObject:@(ids[i])];
            CFTypeRef query=SLSWindowQueryWindows(g_connection,(CFArrayRef)numbers,count);
            CFTypeRef iterator=query ? SLSWindowQueryResultCopyWindows(query) : NULL;
            NSMutableArray *snapshot=[NSMutableArray array];
            while(iterator && SLSWindowIteratorAdvance(iterator)) {
                if(SLSWindowIteratorGetPID(iterator)!=tool) continue;
                [snapshot addObject:@{@"id":@(SLSWindowIteratorGetWindowID(iterator)),@"pid":@(tool),@"alpha":@(SLSWindowIteratorGetAlpha(iterator))}];
            }
            if(iterator) CFRelease(iterator);
            if(query) CFRelease(query);
            return [snapshot copy];
        }
    }
#endif
    CFArrayRef list=CGWindowListCopyWindowInfo(kCGWindowListOptionAll,kCGNullWindowID);
    NSMutableArray *snapshot=[NSMutableArray array];
    for(NSDictionary *entry in (NSArray *)list) {
        if(![entry[(id)kCGWindowOwnerName] isEqualToString:@"borders"]) continue;
        NSNumber *wid=entry[(id)kCGWindowNumber],*pid=entry[(id)kCGWindowOwnerPID];
        if(!wid || !pid || !hwm_visibility_owned(wid.unsignedIntValue,pid.intValue)) continue;
        float alpha=0; if(SLSGetWindowAlpha(g_connection,wid.unsignedIntValue,&alpha)!=kCGErrorSuccess) continue;
        [snapshot addObject:@{@"id":wid,@"pid":pid,@"alpha":@(alpha)}];
    }
    if(list) CFRelease(list);
    return [snapshot copy];
}

static void hwm_visibility_publish_borders(NSArray *snapshot)
{
    pthread_mutex_lock(&hwm_visibility_snapshot_lock);
    NSArray *old=hwm_visibility_border_snapshot;
    hwm_visibility_border_snapshot=snapshot;
    pthread_mutex_unlock(&hwm_visibility_snapshot_lock);
    [old release];
}

static NSArray *hwm_visibility_copy_borders(void)
{
    pthread_mutex_lock(&hwm_visibility_snapshot_lock);
    NSArray *snapshot=[hwm_visibility_border_snapshot retain];
    pthread_mutex_unlock(&hwm_visibility_snapshot_lock);
    return snapshot;
}

static void hwm_visibility_discover_async(void)
{
    bool expected=false;
    if(!atomic_compare_exchange_strong(&hwm_visibility_discovery_pending,&expected,true)) return;
    HWM_VISIBILITY_SCHEDULE(^{ @autoreleasepool {
        NSArray *snapshot=hwm_visibility_discover_borders();
        hwm_visibility_publish_borders(snapshot);
        atomic_store(&hwm_visibility_discovery_ready,true);
        atomic_store(&hwm_visibility_discovery_pending,false);
        hwm_wake();
    }});
}

/* Border windows belong to another process and are not returned by
 * SLSCopyAssociatedWindows. Match their concentric padded frames before the
 * first movement, then retain that identity while their positions lag behind.
 * The periodic refresh picks up new borders without scanning each frame. */
static void hwm_visibility_prepare(struct view *view,double now)
{
    /* Discovery enumerates the whole desktop and can block on WindowServer.
     * Keep it outside the pointer-owned path; cached companions still update
     * normally, and the first frame after release refreshes discovery. */
    if(hwm_drag_window || hwm_mouse_pan_active(now)) return;
    bool fresh=now-hwm_visibility_frame>.1;
    hwm_visibility_frame=now;
    bool due=fresh || now-hwm_visibility_scan>=.5;
    bool published=atomic_exchange(&hwm_visibility_discovery_ready,false);
    if(!due && !published) return;
    if(due) hwm_visibility_scan=now;
    if(!hwm_visibility_companions) hwm_visibility_companions=[NSMutableDictionary new];
    bool check_associations=now-hwm_visibility_association_scan>=.5;
    if(check_associations) hwm_visibility_association_scan=now;
    NSMutableDictionary *associations=check_associations ? [NSMutableDictionary dictionary] : nil;
    bool hidden_companion=false;
    for(NSNumber *key in [[hwm_visibility_companions.allKeys copy] autorelease]) {
        NSDictionary *entry=hwm_visibility_companions[key];
        bool companion_live=hwm_visibility_owned(key.unsignedIntValue,[entry[@"pid"] intValue]);
        bool parent_live=hwm_visibility_owned([entry[@"parent"] unsignedIntValue],[entry[@"parentPid"] intValue]);
        bool detached=false;
        if(companion_live && parent_live && check_associations) {
            NSNumber *parent=entry[@"parent"];
            id list=associations[parent];
            if(!list) {
                CFArrayRef result=SLSCopyAssociatedWindows(g_connection,parent.unsignedIntValue);
                list=result ? [(NSArray *)result autorelease] : (id)[NSNull null];
                associations[parent]=list;
            }
            /* A failed lookup is not evidence that the sheet detached. */
            detached=list!=[NSNull null] && ![(NSArray *)list containsObject:key];
        }
        if(!companion_live || !parent_live || detached) {
            /* A dialog can outlive its parent. Do not forget an alpha we own
             * until the still-live companion has been restored successfully. */
            if(companion_live && [entry[@"hidden"] boolValue] &&
               !scripting_addition_set_opacity(key.unsignedIntValue,[entry[@"alpha"] floatValue],0)) {
                ++hwm_move_failures; hwm_backend_ok=false; hidden_companion=true; continue;
            }
            [hwm_visibility_companions removeObjectForKey:key]; ++hwm_visibility_generation;
        } else if([entry[@"hidden"] boolValue]) hidden_companion=true;
    }
    if(hidden_companion) hwm_visibility_schedule_check();
    if(!hwm_borders_external) return;
    if(due) hwm_visibility_discover_async();
    // Each snapshot is acted on once; a stale one would re-hide what is hidden.
    if(!published) return;
    NSArray *snapshot=hwm_visibility_copy_borders();
    if(!snapshot) return;
    if(!hwm_external_border_surfaces) hwm_external_border_surfaces=[NSMutableDictionary new];
    for(NSDictionary *entry in snapshot) {
        NSNumber *key=entry[@"id"]; uint32_t wid=key.unsignedIntValue;
        pid_t pid=[entry[@"pid"] intValue];
        float alpha=[entry[@"alpha"] floatValue];
        NSDictionary *saved=hwm_external_border_surfaces[key];
        bool record=!saved || [saved[@"pid"] intValue]!=pid;
        if(!record && alpha<=0) continue;
        // Recheck the identity just before touching another process's surface.
        if(!hwm_visibility_owned(wid,pid)) continue;
        if(record) hwm_external_border_surfaces[key]=@{@"pid":@(pid),@"alpha":@(alpha)};
        if(alpha>0) scripting_addition_set_opacity(wid,0,0);
    }
    [snapshot release];
    (void)view;

}

/* Records the companions of `w` not yet recorded. Local checks come before
 * WindowServer round trips, and the parent's bounds are read only once a
 * companion is found: most windows have none. */
static void hwm_visibility_attached(struct window *w)
{
    if(!w || !w->application || !hwm_visibility_owned(w->id,w->application->pid)) return;
    if(!hwm_visibility_companions) hwm_visibility_companions=[NSMutableDictionary new];
    CFArrayRef list=SLSCopyAssociatedWindows(g_connection,w->id);
    CGRect parent=CGRectNull; bool measured=false;
    for(NSNumber *wid in (NSArray *)list) {
        uint32_t id=wid.unsignedIntValue;
        if(id==w->id) continue;
        NSMutableDictionary *existing=hwm_visibility_companions[wid];
        if(existing && [existing[@"parent"] unsignedIntValue]==w->id &&
           [existing[@"parentPid"] intValue]==w->application->pid &&
           [existing[@"pid"] intValue]==w->application->pid) continue;
        struct window *other=window_manager_find_window(&g_window_manager,id);
        if(other && window_manager_find_managed_window(&g_window_manager,other)) continue;
        if(!hwm_visibility_owned(id,w->application->pid)) continue;
        if(!measured) {
            measured=true;
            if(SLSGetWindowBounds(g_connection,w->id,&parent)!=kCGErrorSuccess) break;
        }
        CGRect frame=CGRectNull;
        if(SLSGetWindowBounds(g_connection,id,&frame)==kCGErrorSuccess) {
            if(existing && [existing[@"pid"] intValue]==w->application->pid) {
                /* Association is authoritative even when a cached companion
                 * was reparented while discovery was paused during a pan. */
                existing[@"parent"]=@(w->id); existing[@"parentPid"]=@(w->application->pid);
                existing[@"dx"]=@(frame.origin.x-parent.origin.x);
                existing[@"dy"]=@(frame.origin.y-parent.origin.y);
                ++hwm_visibility_generation;
            } else {
                if(existing) { [hwm_visibility_companions removeObjectForKey:wid]; ++hwm_visibility_generation; }
                hwm_visibility_record(w,id,w->application->pid,frame,parent);
            }
        }
    }
    if(list) CFRelease(list);
}

static void hwm_visibility_set_for_plane(struct window *w,bool hidden,CGRect frame,bool fit)
{
    if(!w || !w->application) return;
    if(w->strip_offscreen!=hidden && !hwm_visibility_owned(w->id,w->application->pid)) return;
    if(hidden && !w->strip_offscreen) hwm_visibility_attached(w);
    if(w->strip_offscreen!=hidden) {
        bool old=w->strip_offscreen; w->strip_offscreen=hidden;
        // An alpha record is part of the frame's own transaction; only an
        // ordinary helper command needs screen updates held around it.
        if(!scripting_addition_plane_alpha_supported() || (w->id&HWM_PLANE_TRANSFORM_FLAGS)) hwm_batch_require_updates();
        float alpha=hidden || w->strip_close_pending || w->strip_close_restore_at>0 ? 0 : hwm_window_alpha(w);
        if(!scripting_addition_set_opacity(w->id,alpha,0)) {
            w->strip_offscreen=old; ++hwm_move_failures; hwm_backend_ok=false;
            // The primary did not change state, so neither may a companion.
            // Otherwise a failed hide leaves a visible app without its border,
            // while a failed reveal can expose a border without its app.
            return;
        }
        w->strip_fade_duration=0; w->strip_fade_delivery=0;
        if(alpha>0) w->strip_alpha=alpha;
    }
    if(!hwm_visibility_has_companion(w->id)) return;
    for(NSNumber *key in hwm_visibility_companions) {
        NSMutableDictionary *entry=hwm_visibility_companions[key];
        if([entry[@"parent"] unsignedIntValue]!=w->id || [entry[@"parentPid"] intValue]!=w->application->pid) continue;
        bool hide=hidden || hwm_overview_active || fit;
        if([entry[@"hidden"] boolValue]==hide && ![entry[@"dirty"] boolValue]) continue;
        if(!hwm_visibility_owned(w->id,w->application->pid)) return;
        uint32_t wid=[entry[@"id"] unsignedIntValue];
        if(!hwm_visibility_owned(wid,[entry[@"pid"] intValue])) continue;
        // A border may still be at the application's constrained edge. Place
        // it beside the window before restoring its alpha in the same batch.
        bool atomic_alpha=scripting_addition_plane_alpha_supported() && !(wid&HWM_PLANE_TRANSFORM_FLAGS);
        if(!hide && !CGRectIsNull(frame)) {
            double x=trunc(frame.origin.x+[entry[@"dx"] doubleValue]);
            double y=trunc(frame.origin.y+[entry[@"dy"] doubleValue]);
            /* The legacy move takes ints; keep its rounding and avoid an
             * undefined conversion for malformed or out-of-range geometry. */
            if(!isfinite(x) || !isfinite(y) || x<INT_MIN || x>INT_MAX || y<INT_MIN || y>INT_MAX) {
                ++hwm_move_failures; hwm_backend_ok=false; continue;
            }
            bool atomic_move=atomic_alpha && scripting_addition_plane_native_supported();
            if(!atomic_move) hwm_batch_require_updates();
            bool moved=atomic_move ? scripting_addition_set_plane_native(wid,x,y) :
                                     scripting_addition_move_window(wid,(int)x,(int)y);
            if(!moved) { ++hwm_move_failures; hwm_backend_ok=false; continue; }
        }
        if(!atomic_alpha) hwm_batch_require_updates();
        if(scripting_addition_set_opacity(wid,hide ? 0 : [entry[@"alpha"] floatValue],0)) {
            entry[@"hidden"]=@(hide); entry[@"dirty"]=@NO;
            if(hide) hwm_visibility_schedule_check();
        }
        else { ++hwm_move_failures; hwm_backend_ok=false; }
    }
}

static void hwm_visibility_set(struct window *w,bool hidden,CGRect frame)
{
    hwm_visibility_set_for_plane(w,hidden,frame,hwm_plane_fit_active);
}

/* A window coming on screen while the camera travels is revealed after the
 * frame's transforms are handed over, never in the middle of them. An
 * ordinary helper command inside a frame flushes the transforms queued so
 * far and suspends screen updates to keep the frame whole; a pan or zoom
 * that brought several windows into view stalled on that. Revealing a frame
 * late is safe: until its new transform lands, the window is where it was
 * hidden, off screen. A helper that takes alpha in the transform transaction
 * needs none of this: the reveal lands in the frame that moves it on screen. */
static struct HWMVisibilityReveal { uint32_t id; pid_t pid; } hwm_visibility_reveals[256];
static int hwm_visibility_reveal_count;
static bool hwm_visibility_defer_reveal(struct window *w)
{
    if(!w || !w->application || !w->strip_offscreen || hwm_visibility_companions.count || hwm_visibility_reveal_count>=256 ||
       scripting_addition_plane_alpha_supported() || !hwm_visibility_owned(w->id,w->application->pid)) return false;
    w->strip_offscreen=false; w->strip_fade_duration=0; w->strip_fade_delivery=0;
    hwm_visibility_reveals[hwm_visibility_reveal_count++]=(struct HWMVisibilityReveal){w->id,w->application->pid};
    return true;
}
/* After the frame has been released: one pipelined batch, one wait. */
static void hwm_visibility_flush_reveals(void)
{
    if(!hwm_visibility_reveal_count) return;
    scripting_addition_batch_begin();
    for(int i=0;i<hwm_visibility_reveal_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,hwm_visibility_reveals[i].id);
        // Hidden again, or taken over by an opening or closing animation.
        if(!w || w->strip_offscreen) continue;
        if(!w->application) { w->strip_offscreen=true; continue; }
        if(w->application->pid!=hwm_visibility_reveals[i].pid) continue;
        if(!hwm_visibility_owned(w->id,w->application->pid)) { w->strip_offscreen=true; continue; }
        float alpha=w->strip_close_pending || w->strip_close_restore_at>0 ? 0 : hwm_window_alpha(w);
        if(!scripting_addition_set_opacity(w->id,alpha,0)) {
            w->strip_offscreen=true; ++hwm_move_failures; hwm_backend_ok=false;
        } else if(alpha>0) w->strip_alpha=alpha;
    }
    if(!scripting_addition_batch_end()) {
        /* Individual writes were only queued: a failed batch cannot confirm
         * any reveal. Mark each still-live target for a later retry. */
        for(int i=0;i<hwm_visibility_reveal_count;i++) {
            struct window *w=window_manager_find_window(&g_window_manager,hwm_visibility_reveals[i].id);
            if(w && w->application && w->application->pid==hwm_visibility_reveals[i].pid &&
               hwm_visibility_owned(w->id,w->application->pid)) w->strip_offscreen=true;
        }
        hwm_batch_failed();
    }
    hwm_visibility_reveal_count=0;
}

static void hwm_visibility_restore_all(void)
{
    /* A deferred reveal has already cleared strip_offscreen in the model. */
    hwm_visibility_flush_reveals();
    for(NSNumber *wid in [[hwm_external_border_surfaces.allKeys copy] autorelease]) {
        NSDictionary *saved=hwm_external_border_surfaces[wid];
        if(hwm_visibility_owned(wid.unsignedIntValue,[saved[@"pid"] intValue]) &&
           !scripting_addition_set_opacity(wid.unsignedIntValue,[saved[@"alpha"] floatValue],0)) {
            ++hwm_move_failures; hwm_backend_ok=false; continue;
        }
        [hwm_external_border_surfaces removeObjectForKey:wid];
    }
    table_for(struct window *w,g_window_manager.window, {
        // Pausing and shutdown release the desktop even at overview zoom.
        hwm_visibility_set_for_plane(w,false,CGRectNull,false);
    })
}
#ifdef HWM_VISIBILITY_OWNS_SCHEDULE
#undef HWM_VISIBILITY_SCHEDULE
#undef HWM_VISIBILITY_OWNS_SCHEDULE
#endif

#ifdef HWM_VISIBILITY_OWNS_DELAYED_WAKE
#undef HWM_VISIBILITY_DELAYED_WAKE
#undef HWM_VISIBILITY_OWNS_DELAYED_WAKE
#endif
