#ifndef TANA_PLANE_PAN_RESAMPLE_H
#define TANA_PLANE_PAN_RESAMPLE_H
#include <stdbool.h>
#include <math.h>
#include <string.h>

/* World-space positions measured by the touch device. This predictor never
 * modifies those positions: its output is only for a display frame. */
enum { HWM_PAN_RESAMPLE_CAPACITY = 64 };
typedef struct { double time, x, y; } HWMPanSample;
typedef struct { HWMPanSample samples[HWM_PAN_RESAMPLE_CAPACITY]; int count; } HWMPanResampler;
typedef struct { double x, y; } HWMPanPosition;

static inline void hwm_pan_resample_reset(HWMPanResampler *r) { r->count=0; }
static inline bool hwm_pan_resample_add(HWMPanResampler *r,double time,double x,double y)
{
    if(!r || !isfinite(time) || !isfinite(x) || !isfinite(y)) return false;
    if(r->count) {
        HWMPanSample prev=r->samples[r->count-1];
        if(time<=prev.time) return false;
        /* A pause or a turn ends the old velocity estimate. The previous
         * point still anchors a new, direction-correct estimate. */
        bool restart=time-prev.time>.05;
        if(r->count>=2) {
            HWMPanSample before=r->samples[r->count-2];
            double dx=x-prev.x,dy=y-prev.y,ox=prev.x-before.x,oy=prev.y-before.y;
            double dot=dx*ox+dy*oy, magnitude=hypot(dx,dy)*hypot(ox,oy);
            if(magnitude>1e-12 && dot < -0.25*magnitude) restart=true;
        }
        if(restart) { r->samples[0]=prev; r->count=1; }
    }
    if(r->count==HWM_PAN_RESAMPLE_CAPACITY) {
        memmove(r->samples,r->samples+1,(HWM_PAN_RESAMPLE_CAPACITY-1)*sizeof(*r->samples));
        --r->count;
    }
    r->samples[r->count++]=(HWMPanSample){time,x,y};
    return true;
}
/* `time` is the intended display time, `refresh` its period in seconds.
 * A stale stream holds its last measurement. Prediction is capped at one
 * refresh plus two report intervals, and never exceeds 50 ms. `fit`, when
 * given, receives the fitted finger velocity (points per second) before the
 * direction gate, or zero when it rests on fewer than four reports over 20 ms. */
static inline HWMPanPosition hwm_pan_resample_fit_at(const HWMPanResampler *r,double time,double refresh,HWMPanPosition *fit)
{
    HWMPanPosition out={0,0};
    if(fit) *fit=(HWMPanPosition){0,0};
    if(!r || !r->count) return out;
    HWMPanSample last=r->samples[r->count-1]; out=(HWMPanPosition){last.x,last.y};
    if(r->count<2 || !isfinite(time) || time-last.time>.05) return out;
    HWMPanSample prev=r->samples[r->count-2];
    double dx=last.x-prev.x,dy=last.y-prev.y,dt=last.time-prev.time;
    if(dt<=0 || dt>.05) return out;
    double st=0,stt=0,sx=0,sy=0,stx=0,sty=0,oldest=0; int n=0;
    for(int i=r->count-1;i>=0 && last.time-r->samples[i].time<=.05;i--) {
        double t=r->samples[i].time-last.time;
        st+=t; stt+=t*t; sx+=r->samples[i].x; sy+=r->samples[i].y;
        stx+=t*r->samples[i].x; sty+=t*r->samples[i].y; oldest=t; ++n;
    }
    double denominator=n*stt-st*st;
    if(n<3 || -oldest<.012 || denominator<=1e-12) return out;
    double vx=(n*stx-st*sx)/denominator,vy=(n*sty-st*sy)/denominator;
    /* A speed from three reports a dozen milliseconds apart is good enough
     * to predict with, not to tell resting fingers from moving ones: sensor
     * noise alone read as 30 to 60 points a second there. */
    if(fit && n>=4 && -oldest>=.02) *fit=(HWMPanPosition){vx,vy};
    if(time<=last.time) return out;
    /* No axis may drift against its most recent motion, or after it stops. */
    if(vx*dx<=0) vx=0;
    if(vy*dy<=0) vy=0;
    if(!isfinite(refresh) || refresh<=0) refresh=1.0/60;
    double horizon=fmin(.05,refresh+2*dt), ahead=fmin(time-last.time,horizon);
    out.x+=vx*ahead; out.y+=vy*ahead;
    return out;
}
static inline HWMPanPosition hwm_pan_resample_at(const HWMPanResampler *r,double time,double refresh)
{
    return hwm_pan_resample_fit_at(r,time,refresh,NULL);
}

/* What each frame of a held pan shows. The resampler predicts where the
 * fingers will be at the frame's vsync, a refresh and a report interval past
 * the newest report. A prediction is wrong whenever the fingers change speed,
 * and correcting it outright moved the plane against the fingers: a pan that
 * stopped dead overshot by a frame's travel and snapped back 15 points in the
 * next frame, sensor noise near a stop switched the prediction on and off
 * (several back-steps of up to 16 points), and the first predicted frame of a
 * pan travelled twice as far as its neighbours. Per axis, the presenter
 *   - never moves the plane against the way the fingers are moving: a
 *     correction that would is absorbed instead, so the plane ends a few
 *     points further than the fingers took it, never bouncing back;
 *   - never moves it more than half as fast again as the fingers, so a
 *     prediction catches up over two or three frames rather than leaping;
 *   - moves by no more than sensor noise while the fingers are still.
 * Its direction and speed come from the resampler's fitted velocity, or,
 * for the frames after a turn before a new one can be fitted, from how far
 * the fingers moved since the last frame (more than a point: less is noise),
 * and then nothing is predicted. */
typedef struct { bool valid; double time, x, y, carry_x, carry_y, raw_x, raw_y; } HWMPanPresenter;
enum { HWM_PAN_STILL_SPEED = 30 }; /* points per second: below this the fingers rest */
static inline void hwm_pan_present_reset(HWMPanPresenter *p) { if(p) p->valid=false; }
static inline double hwm_pan_present_axis(double drawn,double raw,double raw_before,double *carry,double predicted,double speed,double dt)
{
    /* Without a speed to trust there is nothing to predict with either. */
    if(speed==0) {
        predicted=raw;
        if(dt>0 && fabs(raw-raw_before)>1) speed=(raw-raw_before)/dt;
    }
    double s=speed>HWM_PAN_STILL_SPEED ? 1 : speed<-HWM_PAN_STILL_SPEED ? -1 : 0;
    /* What was absorbed is paid back while the fingers move, a third of
     * their travel at a time: the plane drifts from them by no more than a
     * prediction's error, and never moves on its own to make up the rest. */
    if(s!=0 && *carry!=0) *carry-=copysign(fmin(fabs(*carry),fabs(speed)*dt/3),*carry);
    double target=predicted+*carry;
    if(!isfinite(target)) return raw+*carry;
    /* Still fingers move the plane by their own sensor noise at most. A
     * prediction they have stopped short of, read while a pause or a noisy
     * report restarts the speed estimate, is not undone in one frame. */
    if(s==0) {
        if(fabs(target-drawn)<=.6) return target;
        *carry+=drawn-target; return drawn;
    }
    double step=(target-drawn)*s;
    if(step<0) { *carry+=drawn-target; return drawn; }
    double limit=fabs(speed)*dt*1.5+.25;
    return step>limit ? drawn+s*limit : target;
}
static inline HWMPanPosition hwm_pan_present(HWMPanPresenter *p,const HWMPanResampler *r,double raw_x,double raw_y,double time,double refresh)
{
    HWMPanPosition fit;
    HWMPanPosition predicted=hwm_pan_resample_fit_at(r,time,refresh,&fit);
    if(!r || !r->count) predicted=(HWMPanPosition){raw_x,raw_y};
    if(!p) return predicted;
    if(!p->valid) {
        p->valid=true; p->carry_x=p->carry_y=0; p->time=time;
        p->x=predicted.x; p->y=predicted.y; p->raw_x=raw_x; p->raw_y=raw_y;
        return predicted;
    }
    double dt=isfinite(time) && isfinite(p->time) ? fmin(.1,fmax(0,time-p->time)) : 0;
    p->x=hwm_pan_present_axis(p->x,raw_x,p->raw_x,&p->carry_x,predicted.x,fit.x,dt);
    p->y=hwm_pan_present_axis(p->y,raw_y,p->raw_y,&p->carry_y,predicted.y,fit.y,dt);
    p->raw_x=raw_x; p->raw_y=raw_y;
    if(isfinite(time) && !(time<=p->time)) p->time=time;
    return (HWMPanPosition){p->x,p->y};
}
#endif
