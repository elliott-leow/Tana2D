#ifndef HWM_PLANE_HISTORY_H
#define HWM_PLANE_HISTORY_H
#include <stdint.h>
#include <math.h>
#include <string.h>
#include <stdbool.h>

/* Store places at rest. Hover, maintenance ticks and repeats at a destination
 * must not consume a slot or erase the forward branch. */
enum { HWM_HISTORY_CAPACITY=64 };
typedef struct {
    HWMPlaneCamera at[HWM_HISTORY_CAPACITY];
    unsigned count,cursor;
} HWMViewHistory;
static inline void hwm_history_visit(HWMViewHistory *log,HWMPlaneCamera place)
{
    if(!isfinite(place.x) || !isfinite(place.y) || !isfinite(place.scale) || place.scale<=0) return;
    if(log->count) {
        HWMPlaneCamera last=log->at[log->cursor];
        if(fabs(last.x-place.x)<1.1 && fabs(last.y-place.y)<1.1 && fabs(last.scale-place.scale)<.0001) return;
        log->count=log->cursor+1;
    }
    if(log->count==HWM_HISTORY_CAPACITY) {
        --log->count;
        memmove(log->at,log->at+1,log->count*sizeof(log->at[0]));
    }
    log->cursor=log->count++;
    log->at[log->cursor]=place;
}
static inline bool hwm_history_step(HWMViewHistory *log,bool forward,HWMPlaneCamera *out)
{
    if(!log->count || (forward ? log->cursor+1>=log->count : !log->cursor)) return false;
    if(forward) log->cursor++; else log->cursor--;
    *out=log->at[log->cursor];
    return true;
}
#endif
