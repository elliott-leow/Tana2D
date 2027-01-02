#include <assert.h>
#include <stdio.h>
#include "../src/plane_geometry.h"
#include "../src/plane_history.h"
#include "../src/plane_input_guard.h"

int main(void) {
    HWMViewHistory log={0}; HWMPlaneCamera p;
    assert(hwm_history_camera_valid((HWMPlaneCamera){-200,50,.5}));
    assert(!hwm_history_camera_valid((HWMPlaneCamera){NAN,50,1}));
    assert(!hwm_history_camera_valid((HWMPlaneCamera){0,INFINITY,1}));
    assert(!hwm_history_camera_valid((HWMPlaneCamera){0,0,0}));
    assert(!hwm_history_camera_valid((HWMPlaneCamera){0,0,-1}));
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
    /* Back pressed before a newly requested camera move settles should
     * return to the previous view; immediate forward returns to the goal. */
    HWMViewHistory racing={0};
    hwm_history_visit(&racing,(HWMPlaneCamera){0,0,1});
    assert(hwm_history_step_from_target(&racing,false,true,(HWMPlaneCamera){300,0,1},&p) && p.x==0);
    assert(hwm_history_step_from_target(&racing,true,true,(HWMPlaneCamera){0,0,1},&p) && p.x==300);
    assert(!hwm_history_step_from_target(&racing,true,true,(HWMPlaneCamera){300,0,1},&p));
    /* Reordering displays changes their indices, but their spaces retain
     * independent back/forward history. */
    HWMHistorySlot slots[2]={0}; uint64_t used=0;
    HWMViewHistory *a=hwm_history_space(slots,2,&used,100);
    hwm_history_visit(a,(HWMPlaneCamera){0,0,1});
    hwm_history_visit(a,(HWMPlaneCamera){50,0,1});
    HWMViewHistory *b=hwm_history_space(slots,2,&used,200);
    hwm_history_visit(b,(HWMPlaneCamera){100,0,1});
    hwm_history_visit(b,(HWMPlaneCamera){200,0,1});
    /* Access in the opposite order, as after display indices swap. */
    b=hwm_history_space(slots,2,&used,200);
    a=hwm_history_space(slots,2,&used,100);
    assert(hwm_history_step(a,false,&p) && p.x==0);
    assert(hwm_history_step(b,false,&p) && p.x==100);
    /* An unused slot is replaced only when all capacity is occupied. */
    HWMViewHistory *c=hwm_history_space(slots,2,&used,300);
    assert(c->count==0);
    assert(hwm_history_space(slots,2,&used,100)==a && a->count==2);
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
