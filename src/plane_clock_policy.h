#pragma once
#include <stdbool.h>

/* A live display link is allowed to have no callbacks while idle. Only
 * diagnose a stall when frames were continuously requested without a pulse. */
typedef struct {
    double target,unchanged_since,retry_at;
    bool watching;
} HWMClockWatch;
typedef struct {
    bool tick,retry,restart;
    int hz;
} HWMClockPlan;
static inline HWMClockPlan hwm_clock_plan(HWMClockWatch *watch,double now,double drawn,
                                         double target,bool linked,bool active,bool suspended,bool stopping)
{
    if(stopping) return (HWMClockPlan){.tick=true,.hz=120};
    bool watching=linked && active && !suspended;
    if(!watching || !watch->watching || target!=watch->target) watch->unchanged_since=now;
    watch->watching=watching;
    watch->target=target;
    double stalled=watching ? now-watch->unchanged_since : 0;
    bool fallback=active && (!linked || stalled>=.15);
    bool retry=!suspended && (!linked || stalled>=.5) && now>=watch->retry_at;
    if(retry) watch->retry_at=now+5;
    return (HWMClockPlan){.tick=fallback,.retry=retry,.restart=retry && linked,
                          .hz=fallback ? 120 : !active && now-drawn>1.2 ? 4 : 10};
}
