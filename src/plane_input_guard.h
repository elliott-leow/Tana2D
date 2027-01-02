#ifndef HWM_PLANE_INPUT_GUARD_H
#define HWM_PLANE_INPUT_GUARD_H
#include <stdbool.h>
#include <stdatomic.h>
/* A drag can begin on a transient surface such as Firefox's downloads popup,
 * which has no managed mouse owner. Observe the physical stream on the tap
 * before hit testing. Only the tap writes this record. */
typedef struct {
    _Atomic bool down,dragged;
    _Atomic double typed_until,drop_until;
} HWMInputGuard;
static inline void hwm_guard_down(HWMInputGuard *s)
{
    atomic_store(&s->down,true);
    atomic_store(&s->dragged,false);
    atomic_store(&s->typed_until,0);
}
static inline void hwm_guard_drag(HWMInputGuard *s)
{
    atomic_store(&s->down,true);
    atomic_store(&s->dragged,true);
}
static inline void hwm_guard_up(HWMInputGuard *s,double now)
{
    if(atomic_exchange(&s->dragged,false)) atomic_store(&s->drop_until,now+.18);
    atomic_store(&s->down,false);
}
static inline bool hwm_guard_active(HWMInputGuard *s,double now)
{
    return atomic_load(&s->down) || now<atomic_load(&s->typed_until) || now<atomic_load(&s->drop_until);
}
#endif
