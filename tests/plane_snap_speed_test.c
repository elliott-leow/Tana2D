#include <assert.h>
#include <stdio.h>
#include "../src/plane_snap_speed.h"
int main(void) {
    HWMSnapSpeed s={0};
    assert(hwm_snap_speed_sample(&s,0,0,1,.5)==0);
    assert(hwm_snap_speed_sample(&s,2,0,1.01,.5)<1400);
    assert(hwm_snap_speed_sample(&s,82,0,1.02,.5)>1400);
    assert(hwm_snap_speed_sample(&s,82,0,1.04,.5)==0);
    assert(hwm_snap_speed_sample(&s,10000,0,2,.5)==0);
    puts("plane_snap_speed_test: ok");
}
