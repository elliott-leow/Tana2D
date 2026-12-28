#ifndef HWM_PLANE_HISTORY_H
#define HWM_PLANE_HISTORY_H
#include <stdint.h>
#include <stddef.h>
#include <math.h>
#include <string.h>
#include <stdbool.h>
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#endif

/* Store places at rest. Hover, maintenance ticks and repeats at a destination
 * must not consume a slot or erase the forward branch. */
enum { HWM_HISTORY_CAPACITY=64 };
typedef struct {
    HWMPlaneCamera at[HWM_HISTORY_CAPACITY];
    unsigned count,cursor;
} HWMViewHistory;
/* A display's position in the active-display array can change during a
 * reconnect. Keep camera histories by space identity, not that array index. */
typedef struct { uint64_t sid,used; HWMViewHistory log; } HWMHistorySlot;
static inline HWMViewHistory *hwm_history_space(HWMHistorySlot *slots,size_t count,uint64_t *clock,uint64_t sid)
{
    if(!slots || !count || !clock) return NULL;
    HWMHistorySlot *slot=&slots[0];
    for(size_t i=0;i<count;i++) {
        if(slots[i].used && slots[i].sid==sid) { slot=&slots[i]; break; }
        if(slots[i].used<slot->used) slot=&slots[i];
    }
    if(!slot->used || slot->sid!=sid) { *slot=(HWMHistorySlot){.sid=sid}; }
    slot->used=++*clock;
    return &slot->log;
}
static inline bool hwm_history_camera_valid(HWMPlaneCamera place)
{
    return isfinite(place.x) && isfinite(place.y) && isfinite(place.scale) && place.scale>0;
}
#ifdef __OBJC__
static inline bool hwm_bookmark_camera(id value,HWMPlaneCamera *out)
{
    if(![value isKindOfClass:NSArray.class] || [value count]!=3) return false;
    for(id item in value) if(![item isKindOfClass:NSNumber.class]) return false;
    HWMPlaneCamera camera={[value[0] doubleValue],[value[1] doubleValue],[value[2] doubleValue]};
    if(!hwm_history_camera_valid(camera)) return false;
    if(out) *out=camera;
    return true;
}
#endif
static inline void hwm_history_visit(HWMViewHistory *log,HWMPlaneCamera place)
{
    if(!hwm_history_camera_valid(place)) return;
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
/* A requested destination has not reached rest yet. Include it before
 * stepping, without creating a duplicate when it is already the cursor. */
static inline bool hwm_history_step_from_target(HWMViewHistory *log,bool forward,bool animating,HWMPlaneCamera target,HWMPlaneCamera *out)
{
    if(animating) hwm_history_visit(log,target);
    return hwm_history_step(log,forward,out);
}
#endif
