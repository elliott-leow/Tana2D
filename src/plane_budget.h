#ifndef HWM_PLANE_BUDGET_H
#define HWM_PLANE_BUDGET_H
#include <stdbool.h>
#include <stdint.h>
#include <math.h>

/* A fixed time threshold and one display interval answer different
 * questions. Evaluate both at presentation time, before any screen change. */
typedef struct {
    uint64_t count,over_8ms,over_budget;
    double max_ms,last_budget_ms;
} HWMFrameStats;
static inline double hwm_refresh_interval_ms(double hz)
{
    return hz>1 && isfinite(hz) ? 1000.0/hz : 1000.0/60.0;
}
static inline void hwm_frame_sample(HWMFrameStats *stats,double elapsed_ms,double hz)
{
    ++stats->count;
    stats->last_budget_ms=hwm_refresh_interval_ms(hz);
    if(elapsed_ms>8) ++stats->over_8ms;
    if(elapsed_ms>stats->last_budget_ms) ++stats->over_budget;
    if(elapsed_ms>stats->max_ms) stats->max_ms=elapsed_ms;
}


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
