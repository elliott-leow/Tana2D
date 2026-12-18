// An app can implement a popup as its own window instead of an AX menu.
// Moving from the invoking control to that window may briefly cross another
// app's window. Hold focus until the popup closes, as we do for AX menus.
//
// This deliberately does not infer a popup from its geometry: a small normal
// document is still a document.  A tracked non-standard AX window is transient
// (dialog, panel, custom picker), while an untracked window must be elevated
// above the normal window level before it can hold focus.
static uint64_t popup_focus_check_time;
static pid_t popup_focus_cached_pid;
static bool popup_focus_cached;

static bool popup_focus_is_transient(pid_t front_pid, pid_t owner_pid,
                                     int layer, struct window *window)
{
    if (owner_pid != front_pid) return false;
    if (window) {
        // A custom-role application window admitted to the plane (Audition,
        // for example) is not a popup. Actual AX dialogs/panels retain the
        // focus hold even when their normal-level root joins the plane.
        if (!window_is_real(window) && window_manager_find_managed_window(&g_window_manager,window)) return false;
        return !window_is_standard(window);
    }

    // Unknown normal-level windows include ordinary documents that yabai has
    // not discovered yet.  Elevated, front-app surfaces are the conservative
    // fallback for custom popups that do not expose an AX window.
    return layer > CGWindowLevelForKey(kCGNormalWindowLevelKey);
}

extern CGError SLSGetOnScreenWindowList(int cid, int owner, int max, uint32_t *list, int *count);
extern pid_t SLSWindowIteratorGetPID(CFTypeRef iterator);
extern float SLSWindowIteratorGetAlpha(CFTypeRef iterator);
extern CGRect SLSWindowIteratorGetBounds(CFTypeRef iterator);

enum { POPUP_SCAN_MAX = 1024 };
struct popup_snapshot {
    pid_t pid;
    uint64_t started;
    bool valid;
    int count;
    struct { uint32_t id; int level; } surfaces[POPUP_SCAN_MAX];
};

static bool popup_focus_fresh(pid_t pid)
{
    double age = (double)(read_os_timer() - popup_focus_check_time) / read_os_freq();
    return popup_focus_cached_pid == pid && age < (popup_focus_cached ? .075 : .016);
}

// Never consult the window table on the worker. Only classify surfaces
// when the result comes back to the event loop.
static void popup_focus_read(struct popup_snapshot *snapshot)
{
    snapshot->started = read_os_timer();
    /* The on-screen windows, read in one WindowServer query. A description
     * dictionary per window (CGWindowListCopyWindowInfo) cost several ms on
     * every hover report that crossed into another window, and the public
     * list (CGWindowListCreate) looks up the server's port on every call.
     * This is the same list, in the same order, over our own connection. */
    uint32_t ids[POPUP_SCAN_MAX];
    int count = 0;
    bool listed = SLSGetOnScreenWindowList(g_connection, 0, POPUP_SCAN_MAX, ids, &count) == kCGErrorSuccess;
    if (count < 0) count = 0;
    if (count > POPUP_SCAN_MAX) count = POPUP_SCAN_MAX;
    CFNumberRef *numbers = listed ? malloc(sizeof(*numbers) * (count + 1)) : NULL;
    for (int i = 0; numbers && i < count; ++i) numbers[i] = CFNumberCreate(NULL, kCFNumberSInt32Type, &ids[i]);
    CFArrayRef windows = numbers ? CFArrayCreate(NULL, (const void **) numbers, count, &kCFTypeArrayCallBacks) : NULL;
    for (int i = 0; numbers && i < count; ++i) CFRelease(numbers[i]);
    free(numbers);
    if (windows && !count) {
        CFRelease(windows);
        snapshot->valid = true;
        return;
    }
    CFTypeRef query = windows ? SLSWindowQueryWindows(g_connection, windows, (int) count) : NULL;
    CFTypeRef iterator = query ? SLSWindowQueryResultCopyWindows(query) : NULL;
    if (!iterator) {
        if (query) CFRelease(query);
        if (windows) CFRelease(windows);
        return;
    }
    snapshot->valid = true;

    while (snapshot->count < POPUP_SCAN_MAX && SLSWindowIteratorAdvance(iterator)) {
        if (SLSWindowIteratorGetPID(iterator) != snapshot->pid) continue;
        CGRect bounds = SLSWindowIteratorGetBounds(iterator);
        if (CGRectIsEmpty(bounds) || CGRectIsInfinite(bounds)) continue;
        // Ordered-in surfaces can still be fully transparent. A hidden popup
        // must not leave focus pinned after it disappears.
        if (SLSWindowIteratorGetAlpha(iterator) <= 0) continue;

        snapshot->surfaces[snapshot->count].id = SLSWindowIteratorGetWindowID(iterator);
        snapshot->surfaces[snapshot->count++].level = SLSWindowIteratorGetLevel(iterator);
    }
    CFRelease(iterator);
    CFRelease(query);
    CFRelease(windows);
}

static void popup_focus_publish(const struct popup_snapshot *snapshot)
{
    pid_t pid = snapshot->pid;
    if (pid != g_process_manager.front_pid || snapshot->started < popup_focus_check_time) return;
    popup_focus_cached = !snapshot->valid && popup_focus_cached_pid == pid && popup_focus_cached;
    popup_focus_cached_pid = pid;
    popup_focus_check_time = read_os_timer();
    for (int i = 0; i < snapshot->count; ++i) {
        struct window *window = window_manager_find_window(&g_window_manager, snapshot->surfaces[i].id);
        if (popup_focus_is_transient(pid, pid, snapshot->surfaces[i].level, window)) {
            popup_focus_cached = true;
            break;
        }
    }
    if (popup_focus_cached) debug("popup-focus-guard: preserving front-app transient\n");
}

static bool popup_focus_scan(void)
{
    pid_t pid = g_process_manager.front_pid;
    if (!pid) return false;
    if (!popup_focus_fresh(pid)) {
        struct popup_snapshot snapshot = { .pid = pid };
        popup_focus_read(&snapshot);
        popup_focus_publish(&snapshot);
    }
    return popup_focus_cached;
}

static bool popup_focus_suppressed(void)
{
    uint64_t section = event_section_begin();
    bool suppressed = popup_focus_scan();
    event_section_end("popup_focus_check", section);
    return suppressed;
}
