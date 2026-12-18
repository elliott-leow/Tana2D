#include <assert.h>
#include "../src/plane_budget.h"
#include "../src/plane_order.h"
int main(void)
{
    double since=0;
    assert(hwm_budget_defer(10,&since,true,.25));
    assert(hwm_budget_defer(10.2,&since,true,.25));
    assert(!hwm_budget_defer(10.26,&since,true,.25));
    assert(since==0);
    assert(hwm_budget_defer(11,&since,true,.25));
    assert(!hwm_budget_defer(11.01,&since,false,.25));
    assert(since==0);
    assert(!hwm_budget_frame_over(.005,120));
    assert(hwm_budget_frame_over(.007,120));
    assert(!hwm_budget_frame_over(.007,60));
    assert(hwm_order_decide(1,1,true,true,false,true,false)==HWM_ORDER_APPLY);
    assert(hwm_order_decide(1,2,true,true,false,true,false)==HWM_ORDER_RETRY);
    assert(hwm_order_decide(1,2,false,true,false,true,false)==HWM_ORDER_DISCARD);
    assert(hwm_order_decide(1,1,true,false,false,true,false)==HWM_ORDER_DISCARD);
    assert(hwm_order_decide(1,1,true,true,true,true,false)==HWM_ORDER_DISCARD);
    assert(hwm_order_decide(1,1,true,true,false,false,false)==HWM_ORDER_DISCARD);
    assert(hwm_order_decide(1,2,true,true,false,true,true)==HWM_ORDER_DISCARD);
    return 0;
}
