#ifndef HWM_PLANE_TILE_INTENT_H
#define HWM_PLANE_TILE_INTENT_H
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "plane_tile_geometry.h"

/* When a held window means "tile with this one". The pointer, not the
 * window's outline, says where the user is aiming: the target is whatever the
 * pointer is over, and the offer appears once the pointer has slowed over it
 * for a moment. A pointer sweeping across windows on its way somewhere else
 * never stops long enough. Once offered, the pointer may move freely within
 * the target (choosing a side never needs another pause); leaving it
 * withdraws the offer. A window the pointer was already over when the drag
 * began only counts after the pointer has left it or travelled a little, so a
 * small adjustment of overlapping windows never tiles them.
 *
 * Samples are display points (world * zoom, so a camera carried along by an
 * edge pan counts as motion) and monotonic seconds. Frames resample a still
 * pointer, so speed is measured over a short time window rather than between
 * consecutive samples. After the button is released nothing new can arm:
 * what was offered at release is what lands. */
#define HWM_PLANE_TILE_DWELL .12
#define HWM_PLANE_TILE_FAST 650.0
#define HWM_PLANE_TILE_START_TRAVEL 48.0
#define HWM_PLANE_TILE_SAMPLES 16

typedef struct {
    uint64_t target,start_target;
    bool started,start_pending,armed,released;
    double start_x,start_y,quiet_since;
    double time[HWM_PLANE_TILE_SAMPLES],x[HWM_PLANE_TILE_SAMPLES],y[HWM_PLANE_TILE_SAMPLES];
    unsigned count;
} HWMPlaneTileIntent;

static inline void hwm_plane_tile_intent_reset(HWMPlaneTileIntent *state)
{
    if(state) *state=(HWMPlaneTileIntent){0};
}
/* Display points per second over roughly the last 25 ms, or -1 while there
 * is not yet enough history to tell. */
static inline double hwm_plane_tile_intent_speed(const HWMPlaneTileIntent *state,double now)
{
    if(!state || !state->count) return -1;
    unsigned last=state->count-1;
    for(unsigned i=0;i<state->count;i++) {
        double elapsed=now-state->time[i];
        if(elapsed>.025 && i<last) continue;
        // The newest sample at least 16 ms old, so equal frame samples are not mistaken for rest.
        unsigned from=i;
        while(from>0 && now-state->time[from]<.016) --from;
        elapsed=now-state->time[from];
        if(elapsed<.016) return -1;
        return hypot(state->x[last]-state->x[from],state->y[last]-state->y[from])/elapsed;
    }
    return -1;
}
static inline bool hwm_plane_tile_intent_update(HWMPlaneTileIntent *state,double now,double x,double y,
                                                uint64_t target,bool button_down)
{
    if(!state) return false;
    if(state->released || !button_down) { state->released=true; return state->armed; }
    if(!isfinite(now) || !isfinite(x) || !isfinite(y) ||
       (state->count && now<state->time[state->count-1])) {
        hwm_plane_tile_intent_reset(state); return false;
    }
    if(!state->started) {
        state->started=true; state->start_pending=target!=0; state->start_target=target;
        state->start_x=x; state->start_y=y; state->target=target; state->quiet_since=now;
    }
    // Keep about a tenth of a second of history.
    unsigned keep=0;
    for(unsigned i=0;i<state->count;i++) if(now-state->time[i]<=.1) {
        state->time[keep]=state->time[i]; state->x[keep]=state->x[i]; state->y[keep]=state->y[i]; ++keep;
    }
    // A 1 kHz mouse fills 16 slots in 15 ms, too short to measure speed.
    // Keep the latest position live, spacing historical samples by ~4 ms.
    if(keep>=2 && state->time[keep-1]-state->time[keep-2]<.004 && now-state->time[keep-1]<.004) --keep;
    if(keep==HWM_PLANE_TILE_SAMPLES) {
        memmove(state->time,state->time+1,(HWM_PLANE_TILE_SAMPLES-1)*sizeof(double));
        memmove(state->x,state->x+1,(HWM_PLANE_TILE_SAMPLES-1)*sizeof(double));
        memmove(state->y,state->y+1,(HWM_PLANE_TILE_SAMPLES-1)*sizeof(double));
        --keep;
    }
    state->time[keep]=now; state->x[keep]=x; state->y[keep]=y; state->count=keep+1;
    if(state->start_pending && (target!=state->start_target ||
       hypot(x-state->start_x,y-state->start_y)>=HWM_PLANE_TILE_START_TRAVEL)) state->start_pending=false;
    if(target!=state->target) { state->target=target; state->armed=false; state->quiet_since=now; }
    if(!target || (state->start_pending && target==state->start_target)) {
        state->armed=false; state->quiet_since=now; return false;
    }
    if(state->armed) return true;
    double speed=hwm_plane_tile_intent_speed(state,now);
    if(speed<0 || speed>HWM_PLANE_TILE_FAST) state->quiet_since=now;
    state->armed=now-state->quiet_since>=HWM_PLANE_TILE_DWELL;
    return state->armed;
}
#endif
