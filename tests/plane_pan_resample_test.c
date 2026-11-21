#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "../src/plane_pan_resample.h"

static void constant_velocity(double reports,double frames)
{
    HWMPanResampler r={0}; double next=0,old_held=0,old_out=0,held_error=0,out_error=0; int measured=0;
    for(int frame=0;frame<240;frame++) {
        double t=(frame+.37)/frames;
        while(next<=t) { assert(hwm_pan_resample_add(&r,next,300*next,-80*next)); next+=1/reports; }
        HWMPanPosition p=hwm_pan_resample_at(&r,t,1/frames);
        double held=r.samples[r.count-1].x;
        if(frame>10) {
            double ideal=300/frames;
            held_error+=pow((held-old_held)-ideal,2);
            out_error+=pow((p.x-old_out)-ideal,2); measured++;
            assert(fabs(p.x-300*t)<1e-6 && fabs(p.y+80*t)<1e-6);
        }
        old_held=held; old_out=p.x;
    }
    assert(measured>0 && out_error<held_error*0.01+1e-12);
}
/* A held pan as the frame clock sees it: finger reports at `reports` Hz
 * with uneven spacing, a 2 ms delivery delay and sensor noise, drawn at
 * 60 Hz vsyncs by the presenter. Fills drawn[] and truth[] per frame. */
static unsigned seed;
static double noise(void) { seed=seed*1103515245u+12345u; double u=((seed>>8)&0xffff)/65536.0+1e-9; seed=seed*1103515245u+12345u; double v=((seed>>8)&0xffff)/65536.0; return sqrt(-2*log(u))*cos(6.283185307*v); }
static double jitter(void) { seed=seed*1103515245u+12345u; return ((seed>>8)&0xffff)/65536.0; }
static int present(double (*finger)(double),double duration,double reports,double sensor,double *drawn,double *truth)
{
    HWMPanResampler r={0}; HWMPanPresenter p={0}; double period=1.0/60,next=.003,raw=0; int frames=0;
    seed=7;
    for(double vsync=period;vsync<duration;vsync+=period) {
        double tick=vsync-period+.0008;
        while(next+.002<=tick) {
            raw=finger(next)+sensor*noise();
            if(!hwm_pan_resample_add(&r,next,raw,0)) { hwm_pan_resample_reset(&r); hwm_pan_resample_add(&r,next,raw,0); }
            next+=(.85+.3*jitter())/reports;
        }
        if(!r.count) continue; // The frame clock presents a pan once it has a report.
        drawn[frames]=hwm_pan_present(&p,&r,raw,0,vsync,period).x; truth[frames++]=finger(vsync);
    }
    return frames;
}
static double stop_dead(double t) { return t<.6 ? 900*t : 540; }
static double turn_back(double t) { return t<.3 ? 1200*t : 360-1200*fmin(t-.3,.25); }
static double resting(double t) { (void)t; return 200; }
static double uneven(double t) { return 600*t+25*sin(t*2*M_PI*6); }
static double cruise(double t) { return 700*t; }
static void presenter_cases(void)
{
    double drawn[128],truth[128];
    for(int rate=90;rate<=120;rate+=30) {
        /* Fingers stop dead: the prediction overshoots for a frame or two
         * (it cannot know), then the plane holds. It never steps back. */
        int n=present(stop_dead,.9,rate,.15,drawn,truth);
        for(int i=1;i<n;i++) {
            double step=drawn[i]-drawn[i-1];
            if(truth[i]-truth[i-1]>1) assert(step>-.3);
            if(i>=3 && truth[i-3]==540 && truth[i]==540) assert(fabs(step)<=.6);
        }
        /* The first predicted frames catch up gradually: no frame travels
         * more than 1.5 times the fingers' own step (plus a quarter point). */
        n=present(cruise,.5,rate,0,drawn,truth);
        for(int i=1;i<n;i++) assert(drawn[i]-drawn[i-1]<=1.5*(truth[i]-truth[i-1])+.3);
        /* A steady pan is drawn exactly where the fingers are at each vsync. */
        for(int i=12;i<n;i++) assert(fabs(drawn[i]-truth[i])<1e-6);
        /* A resting hand moves the plane by its sensor noise at most. */
        n=present(resting,.6,rate,.15,drawn,truth);
        for(int i=1;i<n;i++) assert(fabs(drawn[i]-drawn[i-1])<=.6);
        /* An abrupt turn: the plane turns with the fingers and catches up
         * over a few frames, never leaping more than 1.5 times their speed. */
        n=present(turn_back,.8,rate,.15,drawn,truth);
        for(int i=1;i<n;i++) assert(fabs(drawn[i]-drawn[i-1])<=1.5*1.05*1200/60.0+.3); // 5%: a fit through noisy reports
        /* An uneven hand: absorbed corrections are paid back as it moves,
         * so the plane stays within a prediction's error of the fingers. */
        n=present(uneven,1.5,rate,.15,drawn,truth);
        for(int i=0;i<n;i++) assert(fabs(drawn[i]-truth[i])<40);
    }
}
int main(void)
{
    presenter_cases();
    const double rates[]={80,125,240,300,500};
    for(unsigned i=0;i<sizeof(rates)/sizeof(*rates);i++) { constant_velocity(rates[i],60); constant_velocity(rates[i],120); }
    HWMPanResampler r={0};
    assert(hwm_pan_resample_add(&r,1,0,0)); assert(hwm_pan_resample_add(&r,1.005,5,0));
    assert(hwm_pan_resample_add(&r,1.01,10,0));
    assert(hwm_pan_resample_at(&r,1.02,1.0/60).x==10); /* bunched startup */
    assert(hwm_pan_resample_add(&r,1.015,15,0));
    assert(!hwm_pan_resample_add(&r,1.005,100,100));
    assert(hwm_pan_resample_at(&r,1.02,1.0/60).x>15);
    assert(hwm_pan_resample_add(&r,1.02,14,0));
    HWMPanPosition reversed=hwm_pan_resample_at(&r,1.03,1.0/60);
    assert(reversed.x==14 && reversed.y==0);
    assert(hwm_pan_resample_add(&r,1.03,14,0));
    assert(hwm_pan_resample_at(&r,1.04,1.0/60).x==14);
    assert(hwm_pan_resample_at(&r,1.2,1.0/60).x==14);
    hwm_pan_resample_reset(&r); assert(r.count==0);
    /* Future vsync: 8 ms old report plus one 60 Hz refresh is >20 ms. */
    for(int i=0;i<6;i++) assert(hwm_pan_resample_add(&r,2+i*.008,1000000+100*i*.008,-1000000-25*i*.008));
    double target=2+.040+.008+1.0/60;
    HWMPanPosition future=hwm_pan_resample_at(&r,target,1.0/60);
    assert(fabs(future.x-(1000000+100*(target-2)))<1e-6);
    assert(fabs(future.y-(-1000000-25*(target-2)))<1e-6);
    /* A tiny sideways sign change must not discard history on a straight pan. */
    hwm_pan_resample_reset(&r);
    assert(hwm_pan_resample_add(&r,3,0,0));
    assert(hwm_pan_resample_add(&r,3.01,10,.001));
    assert(hwm_pan_resample_add(&r,3.02,20,0));
    assert(r.count==3 && hwm_pan_resample_at(&r,3.03,1.0/60).x>20);
    puts("plane_pan_resample_test: OK");
}
