#include <os/lock.h>

extern struct event_loop g_event_loop;
extern volatile bool __pending_window_focus;

/*
 * Moves, resizes and title changes name an element, not its window, and
 * asking the application which window that is is a synchronous round trip
 * into it. These notifications arrive on the main thread, which also runs
 * the event tap that every key, click and scroll on the system passes
 * through: an application slow to answer held up all input, and at 100%
 * every window the plane carries reports a move on every frame of a pan.
 *
 * So the answer for an element is kept for a second, or until the element is
 * destroyed, and an element not known yet is asked about off the main thread:
 * on one of a few serial queues, chosen by process so that one application's
 * answers stay in order and a slow application holds up only its own. Its
 * notification is posted once the answer comes. The handlers of these three
 * read the window's current state, not the notification's, so they do not
 * depend on arriving in step with other events. Focus changes always go
 * through the queue (ax_window_focus_changed), so that they stay in order.
 */
enum { AX_WINDOW_ID_CACHE = 128, AX_WINDOW_ID_QUEUES = 8 };
static struct { AXUIElementRef element; CFHashCode hash; uint32_t wid; uint64_t expires; } ax_window_id_cache[AX_WINDOW_ID_CACHE];
static os_unfair_lock ax_window_id_lock = OS_UNFAIR_LOCK_INIT;

static bool ax_window_id_known(AXUIElementRef element, CFHashCode hash, uint32_t *wid)
{
    bool known = false;
    uint64_t now = read_os_timer();
    os_unfair_lock_lock(&ax_window_id_lock);
    unsigned slot = (unsigned) (hash % AX_WINDOW_ID_CACHE);
    if (ax_window_id_cache[slot].element && ax_window_id_cache[slot].hash == hash && now < ax_window_id_cache[slot].expires &&
        CFEqual(ax_window_id_cache[slot].element, element)) {
        *wid = ax_window_id_cache[slot].wid;
        known = true;
    }
    os_unfair_lock_unlock(&ax_window_id_lock);
    return known;
}

static void ax_window_id_remember(AXUIElementRef element, CFHashCode hash, uint32_t wid)
{
    if (!wid) return;
    CFRetain(element);
    os_unfair_lock_lock(&ax_window_id_lock);
    unsigned slot = (unsigned) (hash % AX_WINDOW_ID_CACHE);
    AXUIElementRef previous = ax_window_id_cache[slot].element;
    ax_window_id_cache[slot].element = element;
    ax_window_id_cache[slot].hash = hash;
    ax_window_id_cache[slot].wid = wid;
    ax_window_id_cache[slot].expires = read_os_timer() + read_os_freq();
    os_unfair_lock_unlock(&ax_window_id_lock);
    if (previous) CFRelease(previous);
}

static void ax_window_id_forget(AXUIElementRef element)
{
    CFHashCode hash = CFHash(element);
    AXUIElementRef previous = NULL;
    os_unfair_lock_lock(&ax_window_id_lock);
    unsigned slot = (unsigned) (hash % AX_WINDOW_ID_CACHE);
    if (ax_window_id_cache[slot].element && ax_window_id_cache[slot].hash == hash && CFEqual(ax_window_id_cache[slot].element, element)) {
        previous = ax_window_id_cache[slot].element;
        ax_window_id_cache[slot].element = NULL;
    }
    os_unfair_lock_unlock(&ax_window_id_lock);
    if (previous) CFRelease(previous);
}

static void ax_window_event_post(enum event_type type, uint32_t wid)
{
    if (type == WINDOW_MOVED && !horizontal_moved_claim(wid)) return;
    event_loop_post(&g_event_loop, type, (void *)(intptr_t) wid, 0);
}

/* The serial queue that asks the element's application. Any thread. */
static dispatch_queue_t ax_window_id_queue(AXUIElementRef element)
{
    static dispatch_queue_t queues[AX_WINDOW_ID_QUEUES];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        for (int i = 0; i < AX_WINDOW_ID_QUEUES; ++i) queues[i] = dispatch_queue_create("dev.tana2d.window-ids", attributes);
    });
    pid_t pid = 0;
    AXUIElementGetPid(element, &pid);
    return queues[(unsigned) pid % AX_WINDOW_ID_QUEUES];
}

/*
 * Applications finish setting up a window after Accessibility announces it.
 * A grey help tag was announced at the normal level and raised to its own
 * 5 ms later, and an attached child window gets its parent late too: decided
 * at the announcement, either became a tile that the camera then centred.
 * So a new window becomes a tile only once it has settled (WINDOW_ADMIT),
 * when admission is decided again.
 *
 * Settled means the application has answered a question promptly at least
 * WINDOW_ADMISSION_SETTLE_MS after the announcement. A fixed wait alone is
 * not enough: an application whose main thread is still busy with the new
 * window (drawing it for the first time, say) runs the rest of its setup
 * only afterwards. A probe that raised its window "5 ms" after showing it
 * was still at the normal level 64 ms after the announcement. An idle main
 * thread has run what it had queued, so a prompt answer means the setup
 * that was due has been done. A slow answer waits another while, up to
 * WINDOW_ADMISSION_ATTEMPTS times. The question is whether the window is
 * modal, which admission needs anyway, asked on the application's own queue
 * so that a busy application never holds the frames up.
 */
#define WINDOW_ADMISSION_SETTLE_MS 20
#define WINDOW_ADMISSION_PROMPT_MS 4
#define WINDOW_ADMISSION_ATTEMPTS 10

void ax_window_admit_after(AXUIElementRef element, uint32_t wid, int attempt)
{
    CFRetain(element);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, WINDOW_ADMISSION_SETTLE_MS * NSEC_PER_MSEC), ax_window_id_queue(element), ^{
        uint64_t began = read_os_timer();
        bool modal = ax_element_is_modal(element);
        double ms = (double) (read_os_timer() - began) * 1000.0 / (double) read_os_freq();
        bool busy = ms > WINDOW_ADMISSION_PROMPT_MS && attempt + 1 < WINDOW_ADMISSION_ATTEMPTS;
        event_loop_post(&g_event_loop, WINDOW_ADMIT, (void *)(intptr_t) wid, WINDOW_ADMIT_PARAM(modal, busy, attempt));
        CFRelease(element);
    });
}

/* What window_create could not read as the window appeared
 * (window->admit_unread): its roles, its frame, and whether it can be moved
 * and resized,
 * asked again on the application's own queue, so a busy application holds
 * no frames up. WINDOW_REREAD brings the answers. After the first question
 * the application lets time out, the rest are not asked. */
void ax_window_reread(AXUIElementRef element, uint32_t wid)
{
    CFRetain(element);
    dispatch_async(ax_window_id_queue(element), ^{
        struct window_reread *reread = calloc(1, sizeof(struct window_reread));
        reread->wid = wid;

        enum { ROLE, SUBROLE, POSITION, SIZE, MINIMIZED, FULLSCREEN, MODAL, COUNT };
        const void *names[COUNT] = {
            [ROLE] = kAXRoleAttribute, [SUBROLE] = kAXSubroleAttribute,
            [POSITION] = kAXPositionAttribute, [SIZE] = kAXSizeAttribute,
            [MINIMIZED] = kAXMinimizedAttribute, [FULLSCREEN] = kAXFullscreenAttribute, [MODAL] = kAXModalAttribute,
        };
        CFArrayRef attributes = CFArrayCreate(NULL, names, COUNT, &kCFTypeArrayCallBacks);
        CFArrayRef values = NULL;
        AXError read = attributes ? AXUIElementCopyMultipleAttributeValues(element, attributes, 0, &values) : kAXErrorFailure;
        if (attributes) CFRelease(attributes);
        bool timed_out = read == kAXErrorCannotComplete;
        bool position = false, size = false;
        for (CFIndex i = 0; read == kAXErrorSuccess && values && i < CFArrayGetCount(values) && i < COUNT; ++i) {
            CFTypeRef value = CFArrayGetValueAtIndex(values, i);
            if (!value) continue;
            if (CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value) == kAXValueTypeAXError) {
                AXError error = kAXErrorSuccess;
                AXValueGetValue(value, kAXValueTypeAXError, &error);
                if (error == kAXErrorCannotComplete) timed_out = true;
            } else if ((i == ROLE || i == SUBROLE) && CFGetTypeID(value) == CFStringGetTypeID()) {
                CFStringRef *slot = i == ROLE ? &reread->role : &reread->subrole;
                *slot = CFRetain(value);
            } else if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
                if (i == MINIMIZED) reread->minimized = CFBooleanGetValue(value);
                if (i == FULLSCREEN) reread->fullscreen = CFBooleanGetValue(value);
                if (i == MODAL) reread->modal = CFBooleanGetValue(value);
            } else if (i == POSITION && CFGetTypeID(value) == AXValueGetTypeID()) {
                position = AXValueGetValue(value, kAXValueTypeCGPoint, &reread->frame.origin);
            } else if (i == SIZE && CFGetTypeID(value) == AXValueGetTypeID()) {
                size = AXValueGetValue(value, kAXValueTypeCGSize, &reread->frame.size);
            }
        }
        if (values) CFRelease(values);
        reread->has_frame = position && size;

        Boolean movable = false, resizable = false;
        if (!timed_out) timed_out = AXUIElementIsAttributeSettable(element, kAXPositionAttribute, &movable) == kAXErrorCannotComplete;
        if (!timed_out) timed_out = AXUIElementIsAttributeSettable(element, kAXSizeAttribute, &resizable) == kAXErrorCannotComplete;
        reread->movable = movable;
        reread->resizable = resizable;
        reread->answered = !timed_out && read == kAXErrorSuccess && reread->role;

        event_loop_post(&g_event_loop, WINDOW_REREAD, reread, 0);
        CFRelease(element);
    });
}

/* A new element: its window is asked about on the application's queue, and
 * WINDOW_CREATED carries the answer. An application still busy setting the
 * window up answered on the event loop, and every frame waited (measured:
 * 427 ms for one that worked 400 ms after showing its window). On the same
 * queue as its moves, so a move cannot overtake the window being created.
 * Main thread only. */
static void ax_window_created(AXUIElementRef element)
{
    CFRetain(element);
    dispatch_async(ax_window_id_queue(element), ^{
        uint32_t id = ax_window_id(element);
        /* A hover tooltip is a window of its own (AXHelpTag) and is never a
         * tile, satellite or focus target. Tracked, each one cost the frame
         * thread about seven Accessibility round trips to open and up to
         * three to close, every time the pointer rested on a control. */
        bool tooltip = false;
        if (id) {
            CFTypeRef role = NULL;
            if (AXUIElementCopyAttributeValue(element, kAXRoleAttribute, &role) == kAXErrorSuccess && role) {
                tooltip = CFGetTypeID(role) == CFStringGetTypeID() && CFEqual(role, kAXHelpTagRole);
            }
            if (role) CFRelease(role);
        }
        // Without an id there is nothing to track: the adoption sweep asks
        // again for a real window that its busy application missed. The
        // event owns a reference of its own: the handler may release it first.
        if (id && !tooltip) {
            event_loop_post(&g_event_loop, WINDOW_CREATED, (void *) CFRetain(element), (int) id);
            ax_window_id_remember(element, CFHash(element), id);
        }
        CFRelease(element);
    });
}

/* Main thread only. */
static void ax_window_event(enum event_type type, AXUIElementRef element)
{
    CFHashCode hash = CFHash(element);
    uint32_t wid = 0;
    if (ax_window_id_known(element, hash, &wid)) { ax_window_event_post(type, wid); return; }
    CFRetain(element);
    dispatch_async(ax_window_id_queue(element), ^{
        uint32_t id = 0;
        // An earlier notification for this element may have asked already.
        bool known = ax_window_id_known(element, hash, &id);
        if (!known) id = ax_window_id(element);
        ax_window_event_post(type, id);
        // Remembered only after posting, so a later notification answered
        // from memory on the main thread cannot overtake this one.
        if (!known) ax_window_id_remember(element, hash, id);
        CFRelease(element);
    });
}

/* Focus changes are asked on the application's queue too, always, even when
 * the id is remembered: answered from memory here, a later focus could
 * overtake an earlier one still being asked, and the wrong window would end
 * up focused. Asked on this thread, a busy application held up the event tap
 * and every input event for as long as it took to answer (up to a second).
 * One serial queue per application keeps its focus changes in order; across
 * applications WINDOW_FOCUSED ignores all but the frontmost. Main thread only. */
static void ax_window_focus_changed(AXUIElementRef element)
{
    CFHashCode hash = CFHash(element);
    CFRetain(element);
    dispatch_async(ax_window_id_queue(element), ^{
        uint32_t id = 0;
        bool known = ax_window_id_known(element, hash, &id);
        if (!known) id = ax_window_id(element);
        event_loop_post(&g_event_loop, WINDOW_FOCUSED, (void *)(intptr_t) id, 0);
        if (!known) ax_window_id_remember(element, hash, id);
        CFRelease(element);
    });
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-parameter"
static OBSERVER_CALLBACK(application_notification_handler)
{
    if (CFEqual(notification, kAXCreatedNotification)) {
        ax_window_created(element);
    } else if (CFEqual(notification, kAXFocusedWindowChangedNotification)) {
        __atomic_store_n(&__pending_window_focus, true, __ATOMIC_RELEASE);
        ax_window_focus_changed(element);
    } else if (CFEqual(notification, kAXWindowMovedNotification)) {
        ax_window_event(WINDOW_MOVED, element);
    } else if (CFEqual(notification, kAXWindowResizedNotification)) {
        ax_window_event(WINDOW_RESIZED, element);
    } else if (CFEqual(notification, kAXTitleChangedNotification)) {
        ax_window_event(WINDOW_TITLE_CHANGED, element);
    } else if (CFEqual(notification, kAXMenuOpenedNotification)) {
        event_loop_post(&g_event_loop, MENU_OPENED, (void *) CFRetain(element), 0);
    } else if (CFEqual(notification, kAXMenuClosedNotification)) {
        event_loop_post(&g_event_loop, MENU_CLOSED, (void *) CFRetain(element), 0);
    } else if (CFEqual(notification, kAXWindowMiniaturizedNotification)) {
        event_loop_post(&g_event_loop, WINDOW_MINIMIZED, context, 0);
    } else if (CFEqual(notification, kAXWindowDeminiaturizedNotification)) {
        event_loop_post(&g_event_loop, WINDOW_DEMINIMIZED, context, 0);
    } else if (CFEqual(notification, kAXUIElementDestroyedNotification)) {
        ax_window_id_forget(element);
        struct window *window = context;

        //
        // NOTE(asmvik): Flag events that are already queued, but not yet processed,
        // so that they will be ignored; the memory we allocated is still valid and will
        // be freed when this event is handled.
        //

        if (!__sync_bool_compare_and_swap(&window->id_ptr, &window->id, NULL)) return;

        event_loop_post(&g_event_loop, WINDOW_DESTROYED, window, 0);
    }
}
#pragma clang diagnostic pop

static bool application_prepare_observer(struct application *application)
{
    if (AXObserverCreate(application->pid, application_notification_handler, &application->observer_ref) == kAXErrorSuccess) {
        for (int i = 0; i < array_count(ax_application_notification); ++i) {
            AXError result = AXObserverAddNotification(application->observer_ref, application->ref, ax_application_notification[i], application);
            // A running Firefox can lose its AX endpoint while its ordinary
            // windows remain visible. Keep its real process identity alive.
            if (result == kAXErrorAPIDisabled && !strcasecmp(application->name,"Firefox")) {
                application->firefox_ax_unavailable=true;
                break;
            }
            if (result == kAXErrorSuccess || result == kAXErrorNotificationAlreadyRegistered) {
                application->notification |= 1 << i;
            } else {
                if (result == kAXErrorCannotComplete) {
                    application->ax_retry = true;
                    // A missing required notification forces a retry anyway.
                    if (AX_APPLICATION_ALL & (1 << i)) break;
                }
                debug("%s: error '%s' for application '%s' and notification '%s'\n", __FUNCTION__, ax_error_str[-result], application->name, ax_application_notification_str[i]);
            }
        }

        application->is_observing = true;
    }

    return application->firefox_ax_unavailable ||
           (application->notification & AX_APPLICATION_ALL) == AX_APPLICATION_ALL;
}

static void application_attach_observer(struct application *application)
{
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(application->observer_ref), kCFRunLoopDefaultMode);
}

bool application_observe(struct application *application)
{
    if (!application_prepare_observer(application)) return false;
    application_attach_observer(application);
    return true;
}

void application_unobserve(struct application *application)
{
    if (application->is_observing) {
        for (int i = 0; i < array_count(ax_application_notification); ++i) {
            if (!(application->notification & (1 << i))) continue;

            AXObserverRemoveNotification(application->observer_ref, application->ref, ax_application_notification[i]);
            application->notification &= ~(1 << i);
        }

        application->is_observing = false;
        CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(application->observer_ref));
        CFRelease(application->observer_ref);
    }
}

uint32_t application_main_window(struct application *application)
{
    CFTypeRef window_ref = NULL;
    AXUIElementCopyAttributeValue(application->ref, kAXMainWindowAttribute, &window_ref);
    if (!window_ref) return 0;

    uint32_t window_id = ax_window_id(window_ref);
    CFRelease(window_ref);

    return window_id;
}

/* Asks on the application's own queue which window it has focused, and posts
 * WINDOW_FOCUSED with the answer; nothing is posted when it has none, or
 * when `only` is set and the answer is another window. Two Accessibility
 * round trips to an application that has just come forward or opened a
 * window, perhaps busy: asked on the event loop, every frame waited. */
void application_focused_window_async(struct application *application, uint32_t only)
{
    AXUIElementRef element = application->ref;
    CFRetain(element);
    dispatch_async(ax_window_id_queue(element), ^{
        CFTypeRef window_ref = NULL;
        AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute, &window_ref);
        uint32_t window_id = window_ref ? ax_window_id(window_ref) : 0;
        if (window_ref) CFRelease(window_ref);
        if (window_id && (!only || window_id == only)) event_loop_post(&g_event_loop, WINDOW_FOCUSED, (void *)(intptr_t) window_id, 0);
        CFRelease(element);
    });
}

uint32_t application_focused_window(struct application *application)
{
    CFTypeRef window_ref = NULL;
    AXUIElementCopyAttributeValue(application->ref, kAXFocusedWindowAttribute, &window_ref);
    if (!window_ref) return 0;

    uint32_t window_id = ax_window_id(window_ref);
    CFRelease(window_ref);

    return window_id;
}

bool application_is_frontmost(struct application *application)
{
    ProcessSerialNumber psn = {0};
    _SLPSGetFrontProcess(&psn);
    return psn_equals(&psn, &application->psn);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
bool application_is_hidden(struct application *application)
{
    return IsProcessVisible(&application->psn) == 0;
}
#pragma clang diagnostic pop

CFArrayRef application_window_list(struct application *application)
{
    CFTypeRef window_list_ref = NULL;
    AXUIElementCopyAttributeValue(application->ref, kAXWindowsAttribute, &window_list_ref);
    return window_list_ref;
}

struct application *application_create(struct process *process)
{
    struct application *application = malloc(sizeof(struct application));
    memset(application, 0, sizeof(struct application));

    application->ref = AXUIElementCreateApplication(process->pid);
    application->psn = process->psn;
    application->pid = process->pid;
    application->name = strdup(process->name); // Registration may outlive the launching process.
    application->is_hidden = application_is_hidden(application);
    SLSGetConnectionIDForPSN(g_connection, &application->psn, &application->connection);

    return application;
}

void application_destroy(struct application *application)
{
    CFRelease(application->ref);
    free(application->name);
    free(application);
}
