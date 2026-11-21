// Keep the user's FFM preference independent of temporary menu suppression.
// AX references identify menus, so duplicate opens/unmatched closes cannot corrupt
// a counter. Reconcile on pointer movement, at most four times per second.
#include <errno.h>
#include <signal.h>
static CFMutableArrayRef ffm_menus;
static uint64_t ffm_menu_check_time;

static void menu_focus_open(AXUIElementRef menu)
{
    // A menu can open between a strip movement and its delayed autofocus.
    // Never let that now-stale handoff dismiss the menu.
    horizontal_cancel_automatic_focus();
    if (!ffm_menus) ffm_menus = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFRange range = CFRangeMake(0, CFArrayGetCount(ffm_menus));
    if (!CFArrayContainsValue(ffm_menus, range, menu)) {
        CFArrayAppendValue(ffm_menus, menu);
        debug("menu-focus-recovery: suppressing (%ld menus)\n", CFArrayGetCount(ffm_menus));
    }
    ffm_menu_check_time = read_os_timer();
}

static void menu_focus_close(AXUIElementRef menu)
{
    if (!ffm_menus) return;
    CFIndex index = CFArrayGetFirstIndexOfValue(ffm_menus, CFRangeMake(0, CFArrayGetCount(ffm_menus)), menu);
    if (index != kCFNotFound) CFArrayRemoveValueAtIndex(ffm_menus, index);
    debug("menu-focus-recovery: close (%ld menus)\n", CFArrayGetCount(ffm_menus));
}

// Pids with a menu-level window on screen. AX hands out no window id for
// most menus, and an app keeps its closed menus' elements alive for reuse:
// without this, one opened menu suppressed hover focus for good.
static bool menu_focus_pid_has_menu(CFArrayRef windows, pid_t pid)
{
    if (!windows) return true;
    for (CFIndex i = 0; i < CFArrayGetCount(windows); ++i) {
        CFDictionaryRef info = CFArrayGetValueAtIndex(windows, i);
        CFNumberRef pid_ref = CFDictionaryGetValue(info, kCGWindowOwnerPID);
        CFNumberRef layer_ref = CFDictionaryGetValue(info, kCGWindowLayer);
        pid_t owner = 0;
        int layer = 0;
        if (pid_ref && layer_ref && CFNumberGetValue(pid_ref, kCFNumberIntType, &owner) && owner == pid &&
            CFNumberGetValue(layer_ref, kCFNumberIntType, &layer) && layer >= CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey)) return true;
    }
    return false;
}

static bool menu_focus_suppressed(void)
{
    if (!ffm_menus || !CFArrayGetCount(ffm_menus)) return false;
    uint64_t now = read_os_timer();
    if ((double)(now - ffm_menu_check_time) / read_os_freq() < 0.25) return true;
    ffm_menu_check_time = now;
    /* Whether each menu is still open is read from WindowServer alone: is
     * its application alive, and does it still show a menu-level window.
     * This runs on the event thread whenever the pointer moves, frames
     * included, and the Accessibility questions it used to ask as well (the
     * menu's role and window id, up to 0.1 s each, per menu, of a busy app)
     * added up to a measured half-second freeze in the middle of a pan.
     * AXUIElementGetPid reads the element itself and asks nothing. */
    uint64_t section = event_section_begin();
    CFArrayRef on_screen = NULL;
    for (CFIndex i = CFArrayGetCount(ffm_menus); i-- > 0;) {
        AXUIElementRef menu = (AXUIElementRef) CFArrayGetValueAtIndex(ffm_menus, i);
        pid_t owner = 0;
        AXError owner_error = AXUIElementGetPid(menu, &owner);
        bool gone = owner_error == kAXErrorInvalidUIElement;
        if (owner_error == kAXErrorSuccess && owner > 0 &&
            kill(owner, 0) == -1 && errno == ESRCH) {
            gone = true;
            debug("menu-focus-recovery: owner exited %d\n", owner);
        }
        if (!gone && owner_error == kAXErrorSuccess) {
            if (!on_screen) on_screen = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
            if (!menu_focus_pid_has_menu(on_screen, owner)) gone = true;
        }
        // Transient SkyLight failures are not evidence that a menu closed.
        if (gone) {
            CFArrayRemoveValueAtIndex(ffm_menus, i);
            debug("menu-focus-recovery: cleared stale menu (%ld remain)\n", CFArrayGetCount(ffm_menus));
        }
    }
    if (on_screen) CFRelease(on_screen);
    event_section_end("menu_focus_check", section);
    return CFArrayGetCount(ffm_menus) != 0;
}
