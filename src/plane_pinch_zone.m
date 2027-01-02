#include "plane_pinch_zone.h"
/* The applications that take a two-finger pinch themselves, by bundle
 * identifier, when settings.pinchApps does not say. Browsers are left out:
 * a pinch over a page zooms the plane unless the browser is added. */
static NSArray *hwm_pinch_default_apps(void)
{
    return @[@"com.apple.Maps",@"com.apple.Preview",@"com.apple.Photos",@"com.apple.freeform",
             @"com.google.GoogleEarthPro",@"com.figma.Desktop",@"com.bohemiancoding.sketch3"];
}
/* Each gesture has its own exception list. Do not query LaunchServices on
 * every wheel report. Replacing a list also invalidates its PID cache. */
typedef struct {
    NSSet *bundles;
    struct { pid_t pid; bool takes; } pids[16];
    unsigned next;
} HWMGestureApps;
static HWMGestureApps hwm_pinch_apps,hwm_mouse_apps;
static os_unfair_lock hwm_apps_lock=OS_UNFAIR_LOCK_INIT;
// A PID may be reused. An in-flight LaunchServices lookup must also stop
// publishing its result after a process-exit notification.
static uint64_t hwm_gesture_app_generation;
static void horizontal_gesture_app_exited(pid_t pid)
{
    if(pid<=0) return;
    os_unfair_lock_lock(&hwm_apps_lock);
    ++hwm_gesture_app_generation;
    for(size_t i=0;i<16;i++) {
        if(hwm_mouse_apps.pids[i].pid==pid) hwm_mouse_apps.pids[i].pid=0;
        if(hwm_pinch_apps.pids[i].pid==pid) hwm_pinch_apps.pids[i].pid=0;
    }
    os_unfair_lock_unlock(&hwm_apps_lock);
}
static void hwm_gesture_apps_set(HWMGestureApps *apps,NSArray *bundles)
{
    NSMutableSet *set=[NSMutableSet set];
    for(id bundle in bundles) if([bundle isKindOfClass:[NSString class]] && [bundle length]) [set addObject:bundle];
    os_unfair_lock_lock(&hwm_apps_lock);
    [apps->bundles release];
    *apps=(HWMGestureApps){.bundles=[set copy]};
    os_unfair_lock_unlock(&hwm_apps_lock);
}
static void hwm_pinch_apps_set(NSArray *bundles) { hwm_gesture_apps_set(&hwm_pinch_apps,bundles); }
static NSArray *hwm_pinch_apps_list(void)
{
    os_unfair_lock_lock(&hwm_apps_lock);
    NSArray *list=[[hwm_pinch_apps.bundles allObjects] retain];
    os_unfair_lock_unlock(&hwm_apps_lock);
    return [[list autorelease] sortedArrayUsingSelector:@selector(compare:)];
}
static bool hwm_gesture_pid_takes(HWMGestureApps *apps,pid_t pid)
{
    if(pid<=0) return false;
    os_unfair_lock_lock(&hwm_apps_lock);
    for(size_t i=0;i<16;i++) if(apps->pids[i].pid==pid) {
        bool takes=apps->pids[i].takes;
        os_unfair_lock_unlock(&hwm_apps_lock);
        return takes;
    }
    NSSet *list=[apps->bundles retain];
    uint64_t generation=hwm_gesture_app_generation;
    os_unfair_lock_unlock(&hwm_apps_lock);
    bool takes=false,resolved=false;
    @autoreleasepool {
        NSString *bundle=[[NSRunningApplication runningApplicationWithProcessIdentifier:pid] bundleIdentifier];
        resolved=bundle.length>0;
        takes=resolved && [list containsObject:bundle];
    }
    os_unfair_lock_lock(&hwm_apps_lock);
    if(resolved && list==apps->bundles && generation==hwm_gesture_app_generation) {
        unsigned slot=apps->next++%16;
        apps->pids[slot].pid=pid; apps->pids[slot].takes=takes;
    }
    os_unfair_lock_unlock(&hwm_apps_lock);
    [list release];
    return takes;
}
static bool hwm_mouse_pointer_app(CGPoint point)
{
    if(atomic_load(&hwm_workspace_browsing)) return false;
    os_unfair_lock_lock(&hwm_apps_lock);
    bool enabled=hwm_mouse_apps.bundles.count>0;
    os_unfair_lock_unlock(&hwm_apps_lock);
    if(!enabled) return false;
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    // An old display's zoom cannot opt another app out of its mouse bindings.
    HWMDesktopHits *d=hwm_desktop_at_point(point);
    bool native=d ? d->native : hwm_published_scale>=1 && !hwm_click_published_animating;
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(!native) return false;
    CGPoint local; uint32_t wid=0; int owner=0; pid_t pid=0;
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&wid,&owner);
    if(owner==g_connection && hwm_plane_overlay_owns(wid)) hwm_plane_overlay_look_through(&point,&local,&wid,&owner);
    return wid && owner && owner!=g_connection && SLSConnectionGetPID(owner,&pid)==kCGErrorSuccess &&
           hwm_gesture_pid_takes(&hwm_mouse_apps,pid);
}
/* The pair that has just landed belongs to the application under the
 * pointer (plane_pinch_zone.h). Called on the multitouch thread: it reads
 * only WindowServer and the published hit geometry, as the event tap does. */
static bool hwm_pinch_pointer_app(void)
{
    CGPoint point,local; uint32_t id=0; int owner=0;
    HWMPinchZone zone={.browsing=atomic_load(&hwm_workspace_browsing),.scale=hwm_plane_scale};
    if(zone.browsing || !(zone.scale>=1)) return false;
    if(SLSGetCurrentCursorLocation(g_connection,&point)!=kCGErrorSuccess) return false;
    SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&id,&owner);
    if(owner==g_connection && hwm_plane_overlay_owns(id)) hwm_plane_overlay_look_through(&point,&local,&id,&owner);
    pid_t pid=0;
    if(!id || !owner || owner==g_connection || SLSConnectionGetPID(owner,&pid)!=kCGErrorSuccess) return false;
    zone.found=true;
    zone.takes=hwm_gesture_pid_takes(&hwm_pinch_apps,pid);
    if(!zone.takes) return false;
    HWMPlaneResizeHit hit={0};
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    for(size_t i=0;i<hwm_resize_hit_count;i++) if(hwm_resize_hits[i].id==id) { hit=hwm_resize_hits[i]; break; }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(hit.id && CGRectContainsPoint(hit.frame,point)) {
        zone.managed=true;
        zone.frame=(HWMPlaneRect){hit.frame.origin.x,hit.frame.origin.y,hit.frame.size.width,hit.frame.size.height};
        zone.edge=hwm_plane_resize_hit_scaled(zone.frame,(HWMPlanePoint){point.x,point.y},1)!=0;
    }
    return hwm_pinch_zone_app(zone,(HWMPlanePoint){point.x,point.y});
}
