#ifndef HWM_PLANE_BUDGET_H
#define HWM_PLANE_BUDGET_H
#include <stdbool.h>

/* Deferrals are bounded even under a continuous stream of input. A zero
 * timestamp means no work has yet been deferred. Times are monotonic seconds. */
static inline bool hwm_budget_defer(double now, double *since, bool pressured, double limit)
{
    if(!pressured) { *since=0; return false; }
    if(*since==0) *since=now > 0 ? now : 1e-9;
    if(now-*since >= limit) { *since=0; return false; }
    return true;
}
static inline bool hwm_budget_frame_over(double elapsed, double hz)
{
    double interval=hz>1 ? 1.0/hz : 1.0/60.0;
    return elapsed >= interval*.75;
}
#endif
