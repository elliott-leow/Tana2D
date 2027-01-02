#ifndef HWM_PLANE_ORDER_H
#define HWM_PLANE_ORDER_H
#include <stdbool.h>
#include <stdint.h>
enum hwm_order_action { HWM_ORDER_DISCARD, HWM_ORDER_RETRY, HWM_ORDER_APPLY };
static inline enum hwm_order_action hwm_order_decide(uint64_t submitted, uint64_t generation,
                                                    bool identity, bool ready, bool fullscreen, bool success, bool superseded)
{
    if(!identity || !ready || superseded) return HWM_ORDER_DISCARD;
    if(submitted!=generation) return HWM_ORDER_RETRY;
    return !fullscreen && success ? HWM_ORDER_APPLY : HWM_ORDER_DISCARD;
}
#endif
