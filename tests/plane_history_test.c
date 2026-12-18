#include <assert.h>
#include <stdio.h>
#include "../src/plane_geometry.h"
#include "../src/plane_history.h"
#include "../src/plane_input_guard.h"

int main(void) {
    HWMViewHistory log={0}; HWMPlaneCamera p;
    assert(!hwm_history_step(&log,false,&p));
    for(unsigned i=0;i<100;i++) hwm_history_visit(&log,(HWMPlaneCamera){i*20.,i*-5.,.75});
    assert(log.count==64 && log.at[0].x==720);
    assert(hwm_history_step(&log,false,&p) && p.x==1960 && p.y==-490 && p.scale==.75);
    hwm_history_visit(&log,p);
    assert(hwm_history_step(&log,true,&p) && p.x==1980);
    assert(hwm_history_step(&log,false,&p));
    hwm_history_visit(&log,(HWMPlaneCamera){-888,25,1});
    assert(!hwm_history_step(&log,true,&p));
    hwm_history_visit(&log,(HWMPlaneCamera){NAN,25,1});
    assert(hwm_history_step(&log,false,&p) && p.x==1960);
    HWMInputGuard guard={0};
    atomic_store(&guard.typed_until,12);
    assert(hwm_guard_active(&guard,11) && !hwm_guard_active(&guard,13));
    hwm_guard_down(&guard);
    assert(hwm_guard_active(&guard,15));
    hwm_guard_drag(&guard); assert(hwm_guard_active(&guard,60));
    hwm_guard_up(&guard,61);
    assert(hwm_guard_active(&guard,61.1) && !hwm_guard_active(&guard,61.2));
    hwm_guard_down(&guard); hwm_guard_up(&guard,62);
    assert(!hwm_guard_active(&guard,62));
    puts("camera history, popup drag and typing focus tests passed");
}
