/* Exercise the production menu and popup guards with deterministic AX and
 * WindowServer seams.  The real APIs are deliberately not queried here. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include "../src/focus_policy.h"

struct menu_probe {
    AXUIElementRef element;
    pid_t pid;
    AXError pid_error;
    bool menu_shown, owner_alive;
};

static struct menu_probe menu_probes[4];
static int menu_probe_count;
static uint64_t menu_test_time;
static uint32_t queued_focus_window;
static bool queued_focus_pending, queued_focus_automatic;

static struct menu_probe *menu_probe_for(AXUIElementRef element)
{
    for (int i = 0; i < menu_probe_count; ++i)
        if (menu_probes[i].element == element) return &menu_probes[i];
    return NULL;
}

static uint64_t menu_test_timer(void) { return menu_test_time; }
static uint64_t menu_test_freq(void) { return 1000; }
static void horizontal_cancel_automatic_focus(void)
{
    hwm_focus_queue_cancel_automatic(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic);
}
static AXError menu_test_get_pid(AXUIElementRef element, pid_t *pid)
{
    struct menu_probe *probe = menu_probe_for(element);
    if (!probe) return kAXErrorInvalidUIElement;
    *pid = probe->pid;
    return probe->pid_error;
}
/* WindowServer's on-screen list: each open menu shows a menu-level window
 * owned by its application. Counted, so a test can see it was not asked
 * more than once a check. */
static int menu_window_list_calls;
static CFArrayRef menu_test_window_list(CGWindowListOption option, CGWindowID relative)
{
    (void) option; (void) relative;
    ++menu_window_list_calls;
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (int i = 0; i < menu_probe_count; ++i) if (menu_probes[i].menu_shown) {
        int layer = (int) CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey);
        CFNumberRef pid = CFNumberCreate(NULL, kCFNumberIntType, &menu_probes[i].pid);
        CFNumberRef level = CFNumberCreate(NULL, kCFNumberIntType, &layer);
        const void *keys[] = { kCGWindowOwnerPID, kCGWindowLayer }, *values[] = { pid, level };
        CFDictionaryRef info = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFArrayAppendValue(list, info);
        CFRelease(info); CFRelease(pid); CFRelease(level);
    }
    return list;
}
static inline uint64_t event_section_begin(void) { return 0; }
static inline void event_section_end(const char *name, uint64_t began) { (void) name; (void) began; }
static int menu_test_kill(pid_t pid, int signal)
{
    (void) signal;
    for (int i = 0; i < menu_probe_count; ++i) if (menu_probes[i].pid == pid) {
        if (menu_probes[i].owner_alive) return 0;
        errno = ESRCH;
        return -1;
    }
    return 0;
}

#define read_os_timer menu_test_timer
#define read_os_freq menu_test_freq
#define AXUIElementGetPid menu_test_get_pid
#define CGWindowListCopyWindowInfo menu_test_window_list
#define kill menu_test_kill
#define debug(...) ((void) 0)
#include "../vendor/yabai/src/menu_focus_recovery.c"
#undef debug
#undef kill
#undef CGWindowListCopyWindowInfo
#undef AXUIElementGetPid
#undef read_os_freq
#undef read_os_timer

struct process_manager { pid_t front_pid; };
struct window_manager { uint32_t focused_window_id; };
struct window { uint32_t id; bool standard, custom_role, managed; };
static struct process_manager g_process_manager;
static struct window_manager g_window_manager;
static struct window popup_windows[4];
static int popup_window_count, popup_scan_count;
static CFMutableArrayRef popup_window_info;
static uint64_t popup_test_time;
static bool popup_window_list_available;

static uint64_t popup_test_timer(void) { return popup_test_time; }
static uint64_t popup_test_freq(void) { return 1000; }
static struct window *window_manager_find_window(struct window_manager *wm, uint32_t wid)
{
    (void) wm;
    for (int i = 0; i < popup_window_count; ++i)
        if (popup_windows[i].id == wid) return &popup_windows[i];
    return NULL;
}
static bool window_is_standard(struct window *window) { return window->standard; }
static bool window_is_real(struct window *window) { return !window->custom_role; }
static void *window_manager_find_managed_window(struct window_manager *wm, struct window *window)
{
    (void)wm; return window->managed ? window : NULL;
}
/* WindowServer's on-screen list and its batched query, over the fixture's
 * window descriptions. */
static CGError popup_test_window_ids(int cid, int owner, int max, uint32_t *list, int *count)
{
    (void) cid; (void) owner;
    ++popup_scan_count;
    if (!popup_window_list_available || !popup_window_info) return kCGErrorFailure;
    *count = (int) CFArrayGetCount(popup_window_info);
    assert(*count <= max);
    for (int i = 0; i < *count; ++i)
        CFNumberGetValue(CFDictionaryGetValue(CFArrayGetValueAtIndex(popup_window_info, i), kCGWindowNumber), kCFNumberSInt32Type, &list[i]);
    return kCGErrorSuccess;
}
static int popup_test_connection;
static CFIndex popup_test_cursor;
static CFTypeRef popup_test_query(int cid, CFArrayRef windows, int count)
{
    (void) cid;
    assert(CFArrayGetCount(windows) == count && CFArrayGetCount(popup_window_info) == count);
    return CFRetain(popup_window_info);
}
static CFTypeRef popup_test_query_windows(CFTypeRef query) { popup_test_cursor = -1; return CFRetain(query); }
static bool popup_test_advance(CFTypeRef iterator) { return ++popup_test_cursor < CFArrayGetCount(iterator); }
static CFDictionaryRef popup_test_current(void) { return CFArrayGetValueAtIndex(popup_window_info, popup_test_cursor); }
static int popup_test_int(CFStringRef key)
{
    int value = 0;
    CFNumberGetValue(CFDictionaryGetValue(popup_test_current(), key), kCFNumberIntType, &value);
    return value;
}
static uint32_t popup_test_wid(CFTypeRef iterator) { (void) iterator; return (uint32_t) popup_test_int(kCGWindowNumber); }
static pid_t popup_test_pid(CFTypeRef iterator) { (void) iterator; return popup_test_int(kCGWindowOwnerPID); }
static int popup_test_level(CFTypeRef iterator) { (void) iterator; return popup_test_int(kCGWindowLayer); }
static float popup_test_alpha(CFTypeRef iterator)
{
    (void) iterator; double alpha = 1;
    CFNumberRef value = CFDictionaryGetValue(popup_test_current(), kCGWindowAlpha);
    if (value) CFNumberGetValue(value, kCFNumberDoubleType, &alpha);
    return (float) alpha;
}
static CGRect popup_test_bounds(CFTypeRef iterator)
{
    (void) iterator; CGRect bounds = CGRectNull;
    CGRectMakeWithDictionaryRepresentation(CFDictionaryGetValue(popup_test_current(), kCGWindowBounds), &bounds);
    return bounds;
}

#define read_os_timer popup_test_timer
#define read_os_freq popup_test_freq
#define g_connection popup_test_connection
#define SLSGetOnScreenWindowList popup_test_window_ids
#define SLSWindowQueryWindows popup_test_query
#define SLSWindowQueryResultCopyWindows popup_test_query_windows
#define SLSWindowIteratorAdvance popup_test_advance
#define SLSWindowIteratorGetWindowID popup_test_wid
#define SLSWindowIteratorGetLevel popup_test_level
#define SLSWindowIteratorGetPID popup_test_pid
#define SLSWindowIteratorGetAlpha popup_test_alpha
#define SLSWindowIteratorGetBounds popup_test_bounds
#define debug(...) ((void) 0)
#include "../vendor/yabai/src/popup_focus_guard.c"
#undef debug
#undef SLSWindowIteratorGetBounds
#undef SLSWindowIteratorGetAlpha
#undef SLSWindowIteratorGetPID
#undef SLSWindowIteratorGetLevel
#undef SLSWindowIteratorGetWindowID
#undef SLSWindowIteratorAdvance
#undef SLSWindowQueryResultCopyWindows
#undef SLSWindowQueryWindows
#undef SLSGetOnScreenWindowList
#undef g_connection
#undef read_os_freq
#undef read_os_timer

static AXUIElementRef menu_probe_add(pid_t pid)
{
    assert(menu_probe_count < 4);
    int index = menu_probe_count++;
    AXUIElementRef element = (AXUIElementRef) CFStringCreateWithFormat(NULL, NULL, CFSTR("menu-%d"), index);
    menu_probes[index] = (struct menu_probe){
        .element = element, .pid = pid, .pid_error = kAXErrorSuccess,
        .menu_shown = true, .owner_alive = true
    };
    return element;
}

static void menu_reset(void)
{
    if (ffm_menus) { CFRelease(ffm_menus); ffm_menus = NULL; }
    for (int i = 0; i < menu_probe_count; ++i) CFRelease(menu_probes[i].element);
    menu_probe_count = 0;
    hwm_focus_queue_clear(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic);
    menu_test_time = 0;
    ffm_menu_check_time = 0;
}

static void test_menu_identity_and_automatic_cancellation(void)
{
    menu_reset();
    AXUIElementRef menu = menu_probe_add(101);
    hwm_focus_queue_enqueue(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, 41, true);
    menu_focus_open(menu);
    menu_focus_open(menu); /* duplicate AX opens cannot leave a phantom menu */
    assert(!queued_focus_pending && !queued_focus_automatic && queued_focus_window == 0);
    assert(CFArrayGetCount(ffm_menus) == 1 && menu_focus_suppressed());
    menu_focus_close(menu);
    assert(!menu_focus_suppressed() && !hwm_focus_queue_take(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, false));

    hwm_focus_queue_enqueue(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, 42, false);
    menu_focus_open(menu);
    assert(queued_focus_pending && !queued_focus_automatic && queued_focus_window == 42);
    assert(hwm_focus_queue_take(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, true));
    assert(queued_focus_window == 42); /* an explicit key/selection request remains valid */
    menu_focus_close(menu);
}

static void test_nested_unmatched_and_stale_menus(void)
{
    menu_reset();
    AXUIElementRef parent = menu_probe_add(102);
    AXUIElementRef child = menu_probe_add(102);
    menu_focus_open(parent); menu_focus_open(child);
    menu_focus_close(parent); /* a child submenu still protects its owner */
    assert(menu_focus_suppressed());
    menu_focus_close(parent); /* unmatched close has no effect */
    assert(menu_focus_suppressed());
    menu_focus_close(child);
    assert(!menu_focus_suppressed());

    menu_focus_open(parent);
    menu_test_time += 300;
    menu_window_list_calls = 0;
    assert(menu_focus_suppressed()); /* still shown: still open */
    assert(menu_window_list_calls == 1); /* one WindowServer list, no Accessibility */
    menu_test_time += 100;
    assert(menu_focus_suppressed() && menu_window_list_calls == 1); /* rechecked 4x a second at most */
    menu_test_time += 300;
    menu_probes[0].owner_alive = false;
    assert(!menu_focus_suppressed()); /* dead owner clears a missed close */

    /* A close that never arrived: its application no longer shows a menu. */
    menu_reset();
    AXUIElementRef missed = menu_probe_add(103);
    menu_focus_open(missed);
    menu_test_time += 300;
    assert(menu_focus_suppressed());
    menu_probes[0].menu_shown = false;
    menu_test_time += 300;
    assert(!menu_focus_suppressed());
}

static void popup_reset(void)
{
    if (popup_window_info) { CFRelease(popup_window_info); popup_window_info = NULL; }
    popup_window_info = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    popup_window_count = 0;
    popup_scan_count = 0;
    popup_test_time = 1000;
    popup_focus_check_time = 0;
    popup_focus_cached_pid = 0;
    popup_focus_cached = false;
    popup_window_list_available = true;
    g_process_manager.front_pid = 404;
    g_window_manager.focused_window_id = 1;
}

static void popup_add(pid_t pid, uint32_t wid, int layer, bool tracked, bool standard)
{
    CFNumberRef owner = CFNumberCreate(NULL, kCFNumberIntType, &pid);
    CFNumberRef id = CFNumberCreate(NULL, kCFNumberSInt32Type, &wid);
    CFNumberRef level = CFNumberCreate(NULL, kCFNumberIntType, &layer);
    CFDictionaryRef bounds = CGRectCreateDictionaryRepresentation(CGRectMake(50, 50, 960, 900));
    const void *keys[] = { kCGWindowOwnerPID, kCGWindowNumber, kCGWindowLayer, kCGWindowBounds };
    const void *values[] = { owner, id, level, bounds };
    CFDictionaryRef info = CFDictionaryCreate(NULL, keys, values, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayAppendValue(popup_window_info, info);
    CFRelease(info); CFRelease(bounds); CFRelease(level); CFRelease(id); CFRelease(owner);
    if (tracked) popup_windows[popup_window_count++] = (struct window){.id = wid, .standard = standard};
}

static void test_popup_classification_and_cache(void)
{
    popup_reset();
    popup_add(404, 1, 0, true, true);
    assert(!popup_focus_suppressed()); /* ordinary current document */
    popup_add(404, 2, 0, true, false);
    assert(!popup_focus_suppressed() && popup_scan_count == 1); /* hover reports within a frame share one scan */
    popup_test_time += 17;
    assert(popup_focus_suppressed() && popup_scan_count == 2); /* a new popup hides behind a negative for one frame at most */

    popup_reset();
    popup_add(404, 2, 0, true, false);
    assert(popup_focus_suppressed()); /* AX dialog/panel at normal level */

    popup_reset();
    popup_add(404, 3, 0, false, false);
    assert(!popup_focus_suppressed()); /* unknown normal-level window is not guessed */

    popup_reset();
    popup_add(404, 4, 1, false, false);
    assert(popup_focus_suppressed()); /* elevated, front-app custom popup */

    popup_reset();
    popup_add(404, 4, 1, false, false);
    CFMutableDictionaryRef invisible = CFDictionaryCreateMutableCopy(NULL, 0, CFArrayGetValueAtIndex(popup_window_info, 0));
    double zero = 0;
    CFNumberRef transparent = CFNumberCreate(NULL, kCFNumberDoubleType, &zero);
    CFDictionarySetValue(invisible, kCGWindowAlpha, transparent);
    CFArraySetValueAtIndex(popup_window_info, 0, invisible);
    assert(!popup_focus_suppressed()); /* an ordered-in transparent popup cannot pin focus */
    CFDictionaryRemoveValue(invisible, kCGWindowAlpha);
    CFDictionaryRef empty = CGRectCreateDictionaryRepresentation(CGRectZero);
    CFDictionarySetValue(invisible, kCGWindowBounds, empty);
    assert(!popup_focus_suppressed()); /* nor can a surface with no visible area */
    CFRelease(empty); CFRelease(transparent); CFRelease(invisible);

    popup_reset();
    popup_add(404, 5, 0, true, false);
    assert(popup_focus_suppressed() && popup_scan_count == 1);
    popup_window_list_available = false;
    popup_test_time += 100;
    assert(popup_focus_suppressed() && popup_scan_count == 2); /* transient enumeration failure retains a positive guard */
    popup_window_list_available = true;
    CFArrayRemoveAllValues(popup_window_info); popup_window_count = 0;
    popup_test_time += 100;
    assert(!popup_focus_suppressed() && popup_scan_count == 3); /* close has no stale handoff */

    popup_reset();
    popup_add(404, 55, 0, true, false);
    assert(popup_focus_suppressed());
    g_process_manager.front_pid = 405;
    popup_window_list_available = false;
    popup_test_time += 100;
    assert(!popup_focus_suppressed() && !popup_focus_suppressed()); /* a failed scan cannot carry a prior app's positive cache */

    popup_reset();
    popup_add(404, 6, 0, true, false);
    hwm_focus_queue_enqueue(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, 61, true);
    assert(popup_focus_suppressed());
    assert(!hwm_focus_queue_take(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, true));
    assert(!queued_focus_pending && queued_focus_window == 0); /* popup before flush drops only automatic focus */

    /* A previously automatic queue cannot leak its intent into an explicit plane selection. */
    hwm_focus_queue_enqueue(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, 62, true);
    hwm_focus_queue_enqueue(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, 63, false);
    assert(hwm_focus_queue_take(&queued_focus_window, &queued_focus_pending, &queued_focus_automatic, true));
    assert(queued_focus_window == 63);
}

static void test_late_popup_scan(void)
{
    popup_reset();
    popup_add(404, 2, 2, false, false);
    struct popup_snapshot old = { .pid = 404 };
    popup_focus_read(&old);
    assert(!popup_focus_cached_pid); // The reader did not touch the model.
    g_process_manager.front_pid = 405;
    popup_focus_publish(&old);
    assert(!popup_focus_cached_pid);
    g_process_manager.front_pid = 404;
    popup_test_time += 20;
    CFArrayRemoveAllValues(popup_window_info);
    assert(!popup_focus_suppressed());
    popup_focus_publish(&old);
    assert(!popup_focus_cached && popup_focus_fresh(404));
}
int main(void)
{
    /* Delayed hover must obey the current mode, while a camera-rest focus
     * remains valid in after-scroll mode. Disabled mode rejects both. */
    assert(hwm_focus_hover_allowed(true, true, false));
    assert(!hwm_focus_hover_allowed(true, false, false));
    assert(hwm_focus_hover_allowed(true, false, true));
    assert(!hwm_focus_hover_allowed(false, true, false));
    assert(!hwm_focus_hover_allowed(false, false, true));
    /* In-flight scans cannot publish across resets; new interest must get a
     * new scan, including camera motion in after-scroll mode. */
    HWMFocusScan scan={0}; HWMFocusScanResult result;
    assert(hwm_focus_scan_request(&scan,10,true));
    hwm_focus_scan_reset(&scan);
    result=hwm_focus_scan_complete(&scan,10,false);
    assert(!result.accept && !result.retry); /* pre-reset demand is gone */
    assert(hwm_focus_scan_request(&scan,10,true));
    hwm_focus_scan_reset(&scan);
    assert(!hwm_focus_scan_request(&scan,10,true)); /* old scan still running */
    result=hwm_focus_scan_complete(&scan,10,false);
    assert(!result.accept && result.retry && result.motion);
    assert(hwm_focus_scan_request(&scan,10,result.motion));
    result=hwm_focus_scan_complete(&scan,10,false);
    assert(result.accept && !result.retry && result.motion);
    /* Slow scans must be retried, however often they happen. */
    for(int i=0;i<3;i++) {
        assert(hwm_focus_scan_request(&scan,10,true));
        result=hwm_focus_scan_complete(&scan,10,true);
        assert(!result.accept && result.retry && result.motion);
    }
    assert(hwm_focus_scan_request(&scan,10,true));
    result=hwm_focus_scan_complete(&scan,11,false);
    assert(!result.accept && !result.retry); /* front app changed */
    assert(hwm_focus_scan_request(&scan,10,true));
    assert(!hwm_focus_scan_request(&scan,11,true));
    result=hwm_focus_scan_complete(&scan,11,false);
    assert(!result.accept && result.retry && result.motion); /* newer front app */
    assert(hwm_focus_scan_request(&scan,11,result.motion));
    hwm_focus_scan_reset(&scan); /* input/menu/display cancels the retry */
    result=hwm_focus_scan_complete(&scan,11,false);
    assert(!result.accept && !result.retry);
    assert(hwm_focus_pending_matches(42, 42, true, true));
    assert(!hwm_focus_pending_matches(42, 43, true, true));
    assert(!hwm_focus_pending_matches(42, 0, true, true));
    assert(!hwm_focus_pending_matches(42, 42, false, true));
    assert(!hwm_focus_pending_matches(42, 42, true, false));
    struct window custom_main={.id=99,.custom_role=true,.managed=true};
    assert(!popup_focus_is_transient(1,1,0,&custom_main));
    custom_main.managed=false;
    assert(popup_focus_is_transient(1,1,0,&custom_main));
    struct window managed_dialog={.id=100,.managed=true};
    assert(popup_focus_is_transient(1,1,0,&managed_dialog));

    @autoreleasepool {
        test_menu_identity_and_automatic_cancellation();
        test_nested_unmatched_and_stale_menus();
        test_popup_classification_and_cache();
        test_late_popup_scan();
        menu_reset();
        if (popup_window_info) CFRelease(popup_window_info);
    }
    puts("menu focus guard tests passed");
    return 0;
}
