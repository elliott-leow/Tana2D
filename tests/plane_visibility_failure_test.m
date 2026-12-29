/* Primary visibility failures must not separate an app window from a recorded
 * companion border.  This keeps the test at the visibility seam rather than
 * depending on a live WindowServer/helper failure. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

struct application { pid_t pid; };
struct window {
    uint32_t id;
    struct application *application;
    bool strip_offscreen,strip_close_pending; float strip_alpha; double strip_close_restore_at,strip_fade_duration;
    uint64_t strip_fade_delivery;
};
struct view { int unused; };

static struct application application={.pid=4242};
static struct window windows[2]={{.id=1,.application=&application},{.id=2,.application=&application}};
static struct { int unused; } g_window_manager;
static int g_connection;
static bool hwm_borders_external,hwm_overview_active,hwm_plane_fit_active,hwm_backend_ok=true;
static uint64_t hwm_move_failures;
static uint32_t hwm_drag_window;
static bool direct_pan;
static bool hwm_mouse_pan_active(double now) { (void)now; return direct_pan; }
static int desktop_scans,wakes;
static dispatch_block_t scheduled_check;
static bool associated_two,empty_associations,missing_old_parent,missing_current_parent;
static unsigned association_reads;
static float alpha[3]={0,1,.75f};
static CGRect frames[3];
static int primary_opacity_failures,companion_opacity_failures,companion_moves;
static bool batch_fails,plane_native_supported,native_fail,legacy_move_fail;
static int native_moves,barriers;

#define table_for(declaration,table,body) for(int slot=0;slot<2;slot++) { declaration=&windows[slot]; body; }

static float hwm_window_alpha(struct window *w) { (void)w; return 1; }
static void hwm_batch_require_updates(void) { ++barriers; }
static void hwm_wake(void) { ++wakes; }
static bool hwm_visibility_owned(uint32_t wid,pid_t pid);
static struct window *window_manager_find_window(void *manager,uint32_t wid)
{ (void)manager; return wid>=1 && wid<=2 ? &windows[wid-1] : NULL; }
static struct view *window_manager_find_managed_window(void *manager,struct window *window)
{ (void)manager; (void)window; return NULL; }
static CGError SLSGetWindowOwner(int connection,uint32_t wid,int *owner)
{ (void)connection; if((missing_old_parent && wid==999) || (missing_current_parent && wid==1)) return kCGErrorFailure; *owner=1; return kCGErrorSuccess; }
static CGError SLSConnectionGetPID(int owner,pid_t *pid)
{ (void)owner; *pid=application.pid; return kCGErrorSuccess; }
static CGError SLSGetWindowAlpha(int connection,uint32_t wid,float *out)
{ (void)connection; *out=alpha[wid]; return kCGErrorSuccess; }
static CGError SLSGetWindowBounds(int connection,uint32_t wid,CGRect *out)
{ (void)connection; *out=frames[wid]; return kCGErrorSuccess; }
static CFArrayRef SLSCopyAssociatedWindows(int connection,uint32_t wid)
{ (void)connection; (void)wid; ++association_reads; return associated_two ? (CFArrayRef)[@[@2] copy] : empty_associations ? (CFArrayRef)[@[] copy] : NULL; }
static CFArrayRef test_window_list(CGWindowListOption option,CGWindowID wid)
{ (void)option; (void)wid; ++desktop_scans; return NULL; }
static bool plane_alpha_supported;
static bool scripting_addition_plane_alpha_supported(void) { return plane_alpha_supported; }
static bool scripting_addition_set_opacity(uint32_t wid,float value,float duration)
{
    (void)duration;
    if(wid==1 && primary_opacity_failures) { --primary_opacity_failures; return false; }
    if(wid==2 && companion_opacity_failures) { --companion_opacity_failures; return false; }
    alpha[wid]=value;
    return true;
}
static bool scripting_addition_move_window(uint32_t wid,double x,double y)
{
    ++companion_moves;
    if(legacy_move_fail) return false;
    frames[wid].origin=CGPointMake(x,y);
    return true;
}

static bool scripting_addition_plane_native_supported(void) { return plane_native_supported; }
static bool scripting_addition_set_plane_native(uint32_t wid,double x,double y)
{ ++native_moves; if(native_fail)return false; frames[wid].origin=CGPointMake(x,y); return true; }

#define CGWindowListCopyWindowInfo test_window_list
#define HWM_VISIBILITY_SCHEDULE(work) (work)()
#define HWM_VISIBILITY_DELAYED_WAKE(work) (scheduled_check=[work copy])
static void scripting_addition_batch_begin(void) {}
static bool scripting_addition_batch_end(void) { if(batch_fails) { alpha[1]=0; return false; } return true; }
static void hwm_batch_failed(void) {}
#include "../src/strip_visibility.m"
#undef HWM_VISIBILITY_SCHEDULE
#undef CGWindowListCopyWindowInfo

static void reset_scene(bool hidden)
{
    windows[0].strip_offscreen=hidden;
    windows[0].strip_close_pending=false;
    alpha[1]=hidden ? 0 : 1;
    alpha[2]=hidden ? 0 : .75f;
    frames[1]=CGRectMake(20,80,400,300);
    frames[2]=CGRectMake(6,66,428,328);
    primary_opacity_failures=companion_opacity_failures=0;
    companion_moves=native_moves=barriers=0;
    plane_native_supported=plane_alpha_supported=native_fail=legacy_move_fail=false;
    hwm_backend_ok=true;
    hwm_move_failures=0;
    hwm_overview_active=false;
    hwm_plane_fit_active=false;
    if(!hwm_visibility_companions) hwm_visibility_companions=[NSMutableDictionary new];
    [hwm_visibility_companions removeAllObjects];
    hwm_visibility_companions[@2]=[NSMutableDictionary dictionaryWithDictionary:@{
        @"id":@2,@"pid":@(application.pid),@"parent":@1,@"parentPid":@(application.pid),
        @"alpha":@(.75f),@"hidden":@(hidden),@"dx":@(-14),@"dy":@(-14)}];
}

static void test_failed_hide_keeps_companion_visible(void)
{
    reset_scene(false);
    primary_opacity_failures=1;
    hwm_visibility_set(&windows[0],true,CGRectNull);
    assert(!windows[0].strip_offscreen && alpha[1]==1 && alpha[2]==.75f);
    assert(![hwm_visibility_companions[@2][@"hidden"] boolValue]);
    assert(!companion_moves && !hwm_backend_ok && hwm_move_failures==1);
}

static void test_failed_reveal_keeps_companion_hidden(void)
{
    reset_scene(true);
    frames[2].origin=CGPointMake(-900,38);
    primary_opacity_failures=1;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(windows[0].strip_offscreen && alpha[1]==0 && alpha[2]==0);
    assert([hwm_visibility_companions[@2][@"hidden"] boolValue]);
    assert(!companion_moves && !hwm_backend_ok && hwm_move_failures==1);
}

static void test_failed_deferred_reveal_is_retried(void)
{
    reset_scene(true); [hwm_visibility_companions removeAllObjects];
    ++hwm_visibility_generation; plane_alpha_supported=false;
    assert(hwm_visibility_defer_reveal(&windows[0]));
    batch_fails=true; hwm_visibility_flush_reveals();
    assert(windows[0].strip_offscreen && alpha[1]==0);
    batch_fails=false; hwm_visibility_set(&windows[0],false,frames[1]);
    assert(!windows[0].strip_offscreen && alpha[1]==1);
}

static void test_reassigned_companion_is_tracked_by_new_parent(void)
{
    reset_scene(false); associated_two=true;
    hwm_visibility_companions[@2][@"parent"]=@999;
    hwm_visibility_set(&windows[0],true,CGRectNull);
    assert([hwm_visibility_companions[@2][@"parent"] unsignedIntValue]==1);
    assert([hwm_visibility_companions[@2][@"hidden"] boolValue] && alpha[2]==0);
    associated_two=false;
}

static void test_hidden_companion_restored_when_parent_disappears(void)
{
    reset_scene(true); missing_old_parent=true;
    hwm_visibility_companions[@2][@"parent"]=@999;
    hwm_borders_external=false; hwm_visibility_prepare(NULL,100);
    assert(alpha[2]==.75f && !hwm_visibility_companions[@2]);
    missing_old_parent=false;
}

static void test_failed_orphan_restore_retains_retry(void)
{
    reset_scene(true); missing_old_parent=true;
    hwm_visibility_companions[@2][@"parent"]=@999;
    companion_opacity_failures=1;
    hwm_visibility_prepare(NULL,200);
    assert(alpha[2]==0 && hwm_visibility_companions[@2]);
    hwm_visibility_prepare(NULL,201);
    assert(alpha[2]==.75f && !hwm_visibility_companions[@2]);
    missing_old_parent=false;
}
static void test_deferred_reveal_ignores_reused_id(void)
{
    reset_scene(true); [hwm_visibility_companions removeAllObjects]; ++hwm_visibility_generation;
    assert(hwm_visibility_defer_reveal(&windows[0]));
    struct application other={.pid=1111}; windows[0].application=&other;
    alpha[1]=.4f; hwm_visibility_flush_reveals();
    assert(alpha[1]==.4f);
    windows[0].application=&application;
}

static void test_pause_flushes_pending_deferred_reveal(void)
{
    reset_scene(true); [hwm_visibility_companions removeAllObjects]; ++hwm_visibility_generation;
    assert(hwm_visibility_defer_reveal(&windows[0]));
    hwm_visibility_restore_all();
    assert(alpha[1]==1 && !windows[0].strip_offscreen);
}

static void test_live_parent_loses_hidden_companion(void)
{
    reset_scene(true); empty_associations=true;
    hwm_visibility_prepare(NULL,300);
    assert(alpha[2]==.75f && !hwm_visibility_companions[@2]);
    empty_associations=false;
}

static void test_reparent_restore_retry_and_idle_wake(void)
{
    reset_scene(false); associated_two=true; hwm_visibility_set(&windows[0],true,CGRectNull);
    assert(alpha[2]==0);
    if(scheduled_check) { [scheduled_check release]; scheduled_check=nil; }
    atomic_store(&hwm_visibility_check_scheduled,false);
    hwm_visibility_association_scan=-100; wakes=0;
    hwm_visibility_prepare(NULL,400);
    assert(hwm_visibility_companions[@2] && scheduled_check);
    dispatch_block_t timer=scheduled_check; scheduled_check=nil; timer(); [timer release];
    assert(wakes==1);
    associated_two=false; empty_associations=true; companion_opacity_failures=1;
    hwm_visibility_prepare(NULL,400.6);
    assert(alpha[2]==0 && hwm_visibility_companions[@2] && scheduled_check);
    timer=scheduled_check; scheduled_check=nil; timer(); [timer release];
    hwm_visibility_prepare(NULL,401.2);
    assert(alpha[2]==.75f && !hwm_visibility_companions[@2]);
    empty_associations=false;
}
static void test_pan_and_failed_association_lookup_preserve_hidden(void)
{
    reset_scene(true); associated_two=false; empty_associations=false;
    hwm_visibility_association_scan=-100;
    unsigned reads=association_reads;
    direct_pan=true; hwm_visibility_prepare(NULL,500);
    assert(association_reads==reads && alpha[2]==0);
    direct_pan=false; hwm_visibility_prepare(NULL,500);
    assert(association_reads==reads+1 && alpha[2]==0 && hwm_visibility_companions[@2]);
}

static void test_other_plane_companions(void)
{
    reset_scene(true); hwm_plane_fit_active=true;
    hwm_visibility_set_for_plane(&windows[0],false,frames[1],false);
    assert(alpha[1]==1 && alpha[2]==.75f && hwm_plane_fit_active && companion_moves==1);
    reset_scene(true);
    hwm_visibility_set_for_plane(&windows[0],false,frames[1],true);
    assert(alpha[1]==1 && alpha[2]==0 && !hwm_plane_fit_active && companion_moves==0);
    // Pausing or quitting while zoomed out must release every hidden companion.
    hwm_plane_fit_active=true;
    hwm_visibility_restore_all();
    assert(alpha[1]==1 && alpha[2]==.75f && ![hwm_visibility_companions[@2][@"hidden"] boolValue]);
}
static void test_transactional_companion_reveal(void)
{
    reset_scene(true); plane_native_supported=plane_alpha_supported=true;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==1 && companion_moves==0 && barriers==0);
    assert(alpha[1]==1 && alpha[2]==.75f && ![hwm_visibility_companions[@2][@"hidden"] boolValue]);
}
static void test_companion_reveal_fallback_and_failure(void)
{
    reset_scene(true); plane_alpha_supported=true;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(companion_moves==1 && native_moves==0 && barriers>0 && alpha[2]==.75f);
    reset_scene(true); plane_native_supported=plane_alpha_supported=true; native_fail=true;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==1 && companion_moves==0 && alpha[2]==0 && [hwm_visibility_companions[@2][@"hidden"] boolValue]);
}

static void test_atomic_reveal_partial_failure_retries(void)
{
    reset_scene(true); plane_native_supported=plane_alpha_supported=true;
    companion_opacity_failures=1;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==1 && alpha[2]==0 && [hwm_visibility_companions[@2][@"hidden"] boolValue]);
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==2 && alpha[2]==.75f && ![hwm_visibility_companions[@2][@"hidden"] boolValue]);
}
static void test_reveal_position_bounds_and_legacy_rounding(void)
{
    reset_scene(true); plane_native_supported=plane_alpha_supported=true;
    CGRect frame=CGRectMake(20.9,-80.9,400,300);
    hwm_visibility_set(&windows[0],false,frame);
    assert(native_moves==1 && frames[2].origin.x==6 && frames[2].origin.y==-94);
    reset_scene(true); plane_native_supported=plane_alpha_supported=true;
    frame.origin.x=(double)INT_MAX+100.;
    hwm_visibility_set(&windows[0],false,frame);
    assert(!native_moves && !companion_moves && alpha[2]==0);
    reset_scene(true); plane_native_supported=true; plane_alpha_supported=false;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(!native_moves && companion_moves==1 && barriers>0 && alpha[2]==.75f);
}
static void test_visibility_rejects_missing_app_and_stale_parent(void)
{
    reset_scene(true); windows[0].application=NULL;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(!hwm_visibility_defer_reveal(&windows[0]) && alpha[1]==0 && alpha[2]==0);
    windows[0].application=&application; missing_current_parent=true;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(windows[0].strip_offscreen && alpha[1]==0 && alpha[2]==0);
    missing_current_parent=false;
}
static void test_queued_reveal_rejects_lost_parent(void)
{
    reset_scene(true); [hwm_visibility_companions removeAllObjects]; ++hwm_visibility_generation;
    assert(hwm_visibility_defer_reveal(&windows[0]));
    windows[0].application=NULL; hwm_visibility_flush_reveals();
    assert(alpha[1]==0); windows[0].application=&application;
    windows[0].strip_offscreen=true; assert(hwm_visibility_defer_reveal(&windows[0]));
    missing_current_parent=true; hwm_visibility_flush_reveals();
    assert(alpha[1]==0); missing_current_parent=false;
}

static void test_failed_plane_batch_retries_companion_state(void)
{
    reset_scene(true); plane_native_supported=plane_alpha_supported=true;
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==1 && ![hwm_visibility_companions[@2][@"hidden"] boolValue]);
    /* Queue acceptance did not mean the frame committed. */
    alpha[2]=0; hwm_visibility_batch_failed();
    assert([hwm_visibility_companions[@2][@"dirty"] boolValue]);
    hwm_visibility_set(&windows[0],false,frames[1]);
    assert(native_moves==2 && alpha[2]==.75f && ![hwm_visibility_companions[@2][@"dirty"] boolValue]);
    reset_scene(false); plane_native_supported=plane_alpha_supported=true;
    hwm_visibility_set(&windows[0],true,frames[1]);
    assert(alpha[2]==0);
    alpha[2]=.75f; hwm_visibility_batch_failed();
    hwm_visibility_set(&windows[0],true,frames[1]);
    assert(alpha[2]==0 && ![hwm_visibility_companions[@2][@"dirty"] boolValue]);
}

int main(void)
{
    @autoreleasepool {
        test_transactional_companion_reveal();
        test_other_plane_companions();
        test_failed_plane_batch_retries_companion_state();
        test_atomic_reveal_partial_failure_retries();
        test_reveal_position_bounds_and_legacy_rounding();
        test_visibility_rejects_missing_app_and_stale_parent();
        test_queued_reveal_rejects_lost_parent();
        test_companion_reveal_fallback_and_failure();
        test_failed_hide_keeps_companion_visible();
        test_failed_reveal_keeps_companion_hidden();
        test_failed_deferred_reveal_is_retried();
        test_reassigned_companion_is_tracked_by_new_parent();
        test_hidden_companion_restored_when_parent_disappears();
        test_failed_orphan_restore_retains_retry();
        test_deferred_reveal_ignores_reused_id();
        test_pause_flushes_pending_deferred_reveal();
        test_live_parent_loses_hidden_companion();
        test_reparent_restore_retry_and_idle_wake();
        test_pan_and_failed_association_lookup_preserve_hidden();
        hwm_visibility_frame=hwm_visibility_scan=-100;
        hwm_borders_external=true; hwm_drag_window=1;
        for(int i=0;i<240;i++) hwm_visibility_prepare(NULL,10+i/120.0);
        assert(desktop_scans==0);
        hwm_drag_window=0; hwm_visibility_prepare(NULL,12);
        assert(desktop_scans==1);
        puts("plane visibility failure tests passed");
    }
    return 0;
}
