#ifndef HWM_PLANE_SNAP_SPEED_H
#define HWM_PLANE_SNAP_SPEED_H
#include <stdbool.h>
#include <math.h>
typedef struct { double x,y,at,speed; bool initialized; } HWMSnapSpeed;
static double hwm_snap_speed_sample(HWMSnapSpeed *s,double x,double y,double now,double scale)
{
    if(!s->initialized || now<s->at) { *s=(HWMSnapSpeed){x,y,now,0,true}; return 0; }
    double dt=now-s->at;
    if(dt>=.008) {
        s->speed=dt>.15 ? 0 : hypot(x-s->x,y-s->y)*scale/dt;
        s->x=x; s->y=y; s->at=now;
    }
    return s->speed;
}
#endif
