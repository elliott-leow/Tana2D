#ifndef HWM_FOCUS_POLICY_H
#define HWM_FOCUS_POLICY_H

#include <stdbool.h>
#include <stdint.h>

/* Hover can focus only in pointer-follow mode. A camera-rest target is
 * separately permitted by after-scroll mode, and is still subject to guards. */
static inline bool hwm_focus_hover_allowed(bool autofocus, bool pointer_follow, bool camera_rest)
{
    return autofocus && (pointer_follow || camera_rest);
}

/* Track interest separately from the in-flight scan. A reset invalidates the
 * scan and old interest, while later requests can wait for that scan to end. */
typedef struct {
    uint64_t generation, scan_generation;
    int64_t scan_pid, interest_pid;
    bool pending, interested, motion;
} HWMFocusScan;
typedef struct { bool accept, retry, motion; } HWMFocusScanResult;
static inline void hwm_focus_scan_reset(HWMFocusScan *s)
{
    ++s->generation; s->interested=false; s->motion=false; s->interest_pid=0;
}
/* Returns true only when the caller must start a scan. */
static inline bool hwm_focus_scan_request(HWMFocusScan *s, int64_t pid, bool motion)
{
    if(!s->interested || s->interest_pid!=pid) {
        s->interest_pid=pid; s->motion=motion; s->interested=true;
    } else s->motion |= motion;
    if(s->pending) return false;
    s->pending=true; s->scan_generation=s->generation; s->scan_pid=pid;
    return true;
}
static inline HWMFocusScanResult hwm_focus_scan_complete(HWMFocusScan *s, int64_t front_pid, bool slow)
{
    HWMFocusScanResult result={0};
    bool interest=s->interested && s->interest_pid==front_pid && front_pid!=0;
    if(s->pending && interest) {
        result.motion=s->motion;
        result.accept=s->scan_generation==s->generation && s->scan_pid==front_pid && !slow;
        result.retry=!result.accept;
    }
    s->pending=s->interested=s->motion=false; s->interest_pid=0;
    return result;
}

/* Recheck the actual pointer before delivering a delayed focus. */
static inline bool hwm_focus_pending_matches(uint32_t target, uint32_t under_pointer,
                                             bool cursor_valid, bool inside_workspace)
{
    return cursor_valid && inside_workspace && target && target == under_pointer;
}

/* A delayed focus target is either automatic (camera/gesture follow) or an
 * explicit request (keyboard/selection).  Suppression may discard only the
 * former.  Keep this small state transition shared by Tana and its tests. */
static inline void hwm_focus_queue_enqueue(uint32_t *window, bool *pending,
                                           bool *automatic, uint32_t target,
                                           bool is_automatic)
{
    *window = target;
    *pending = true;
    *automatic = is_automatic;
}

static inline void hwm_focus_queue_clear(uint32_t *window, bool *pending,
                                         bool *automatic)
{
    *window = 0;
    *pending = false;
    *automatic = false;
}

static inline bool hwm_focus_queue_cancel_automatic(uint32_t *window,
                                                     bool *pending,
                                                     bool *automatic)
{
    if (!*pending || !*automatic) return false;
    hwm_focus_queue_clear(window, pending, automatic);
    return true;
}

/* Returns true when the caller should deliver the saved target.  An explicit
 * request remains deliverable even while a menu or popup is open. */
static inline bool hwm_focus_queue_take(uint32_t *window, bool *pending,
                                        bool *automatic, bool suppressed)
{
    if (!*pending) return false;
    bool is_automatic = *automatic;
    *pending = false;
    *automatic = false;
    if (is_automatic && suppressed) {
        *window = 0;
        return false;
    }
    return true;
}

#endif
