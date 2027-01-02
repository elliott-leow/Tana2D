#ifndef TANA2D_PLANE_GESTURE_H
#define TANA2D_PLANE_GESTURE_H
#include "plane_geometry.h"
#include <stdint.h>
/* A phased scroll belongs to its first owner through the momentum tail.
 * A modifier change may stop motion, but can never hand half a stream to an
 * app or take an app's stream halfway through. Unphased wheels stand alone. */
typedef struct { bool tracking,owned,retired; } HWMPlaneScrollOwnership;
static inline bool hwm_plane_scroll_claim(HWMPlaneScrollOwnership *s,int phase,int momentum,bool eligible)
{
    if(!phase && !momentum) return eligible;
    if(phase&128) { *s=(HWMPlaneScrollOwnership){0}; return false; }
    if(phase&1) *s=(HWMPlaneScrollOwnership){.tracking=true,.owned=eligible};
    bool owned=s->tracking && s->owned;
    if((phase&8) || momentum==3) *s=(HWMPlaneScrollOwnership){0};
    return owned;
}
typedef enum { HWM_SCROLL_WHEEL,HWM_SCROLL_HELD,HWM_SCROLL_END,HWM_SCROLL_CANCEL } HWMScrollPanPhase;
static inline HWMScrollPanPhase hwm_scroll_pan_phase(int phase,int momentum)
{
    if(phase&8) return HWM_SCROLL_CANCEL;
    if(momentum) return momentum==3 ? HWM_SCROLL_END : HWM_SCROLL_HELD;
    if(phase&4) return HWM_SCROLL_END;
    return phase ? HWM_SCROLL_HELD : HWM_SCROLL_WHEEL;
}

/* After Fn is released, suppress movement but deliver the end of a
 * gesture we already own. No part of its tail belongs to an application. */
typedef enum { HWM_SCROLL_PASS,HWM_SCROLL_SUPPRESS,HWM_SCROLL_DELIVER,HWM_SCROLL_LIFT,HWM_SCROLL_ABORT } HWMScrollRoute;
/* Called before fullscreen, pause, pinch and application UI pass-through.
 * A claimed gesture interrupted by one of them must end in the model,
 * and no part of its tail should reach the newly active application. */
typedef struct { bool abort,consume; } HWMScrollRetirement;
static inline HWMScrollRetirement hwm_scroll_retire(HWMPlaneScrollOwnership *s,int phase,int momentum,bool interrupted)
{
    bool owned=s->tracking && s->owned;
    bool abort=owned && !s->retired && (interrupted || (phase&(1|128)));
    if(phase&(1|128)) *s=(HWMPlaneScrollOwnership){0};
    else if(owned && interrupted) s->retired=true;
    bool suppress=s->retired && (phase || momentum);
    if(suppress && ((phase&8) || momentum==3)) *s=(HWMPlaneScrollOwnership){0};
    return (HWMScrollRetirement){abort,suppress};
}
static inline HWMScrollRoute hwm_scroll_route(HWMPlaneScrollOwnership *s,int phase,int momentum,bool eligible)
{
    if(!hwm_plane_scroll_claim(s,phase,momentum,eligible)) return HWM_SCROLL_PASS;
    HWMScrollPanPhase state=hwm_scroll_pan_phase(phase,momentum);
    if(state==HWM_SCROLL_CANCEL) return HWM_SCROLL_ABORT;
    if(eligible) return HWM_SCROLL_DELIVER;
    return state==HWM_SCROLL_END ? HWM_SCROLL_LIFT : HWM_SCROLL_SUPPRESS;
}

typedef struct { int id; double x,y; } HWMPlaneContact;
typedef struct {
    bool active;
    uintptr_t device;
    HWMPlaneContact contacts[3];
    double time,pending_x,pending_y;
    bool committed;
} HWMPlaneGesture;
/* How a pan's speed follows the zoom: 1 at actual size, falling as the plane
 * zooms out (.76 at 50%, .57 at 25%), so that a pan is quick among
 * full-size windows and easy to aim across a zoomed-out plane, where every
 * point on screen is several in the world. */
static inline double hwm_plane_pan_zoom_response(double scale)
{
    return pow(fmin(1,fmax(.05,isfinite(scale) ? scale : 1)),.4);
}
/* Screen-space gain of a three-finger pan: 1.55 at actual size (finger
 * travel times one and a half, so crossing a window takes a short swipe),
 * 1.18 at 50%, .89 at 25%. World travel still divides by the camera scale
 * below. User swipeGain remains a multiplier. */
static inline double hwm_plane_pan_speed(double scale)
{
    return 1.55*hwm_plane_pan_zoom_response(scale);
}
/* Workspace two-finger scrolls follow the same curve. macOS has already
 * accelerated their deltas, so they start from less: 1.25 at actual size. */
static inline double hwm_plane_scroll_pan_speed(double scale)
{
    return 1.25*hwm_plane_pan_zoom_response(scale);
}
/* Track identities, not the centroid of a changing finger set. Coordinates
 * increase right/up on the sensor; screen coordinates increase right/down. */
static inline bool hwm_plane_gesture_sample(HWMPlaneGesture *g,uintptr_t device,const HWMPlaneContact *contacts,int count,
                                            double time,double width,double aspect,double gain,HWMPlaneCamera camera,
                                            HWMPlaneCamera *out)
{
    if(!g || !out || !isfinite(time) || camera.scale<=0 || !isfinite(camera.scale) ||
       !isfinite(camera.x) || !isfinite(camera.y) || !isfinite(width) || width<=0 ||
       !isfinite(aspect) || aspect<=0 || !isfinite(gain) || gain<=0) return false;
    gain*=hwm_plane_pan_speed(camera.scale);
    *out=camera;
    if(g->active && device!=g->device) return false;
    /* Fingers rarely land or lift together. A momentary one- or two-finger
     * frame holds the gesture without moving the camera; ending it there made
     * the renderer start native placement mid-swipe, then resume panning over
     * windows that were still being moved. Only a full lift (or a stale
     * pause) ends it. Matching identities on return avoids a centroid jump. */
    if(count!=3) {
        if(!g->active) return false;
        if(count>0 && count<3 && time>=g->time && time-g->time<.2) return false;
        g->active=false; return true;
    }
    for(int i=0;i<3;i++) if(!isfinite(contacts[i].x) || !isfinite(contacts[i].y)) return false;
    double dx=0,dy=0; bool continuous=g->active && time>=g->time && time-g->time<.2;
    if(continuous) for(int i=0;i<3;i++) {
        int found=-1;
        for(int j=0;j<3;j++) if(contacts[i].id==g->contacts[j].id) found=j;
        if(found<0) { continuous=false; break; }
        dx+=(contacts[i].x-g->contacts[found].x)/3;
        dy+=(contacts[i].y-g->contacts[found].y)/3;
    }
    if(!continuous) { g->pending_x=0; g->pending_y=0; g->committed=false; }
    if(continuous) {
        if(!g->committed) {
            g->pending_x+=dx; g->pending_y+=dy;
            // About half a millimetre: resting fingers do not drift the
            // desktop. Once intent is clear, retain the complete movement.
            if(hypot(g->pending_x,g->pending_y*aspect)>=.004) {
                g->committed=true; dx=g->pending_x; dy=g->pending_y;
            } else { dx=0; dy=0; }
        }
        out->x-=dx*width*gain/camera.scale;
        out->y+=dy*width*aspect*gain/camera.scale;
    }
    g->active=true; g->device=device; g->time=time;
    for(int i=0;i<3;i++) g->contacts[i]=contacts[i];
    return true;
}
/* Three fingers zoom the plane as well as pan it, wherever the pointer is.
 * A pan moves the fingers together; a pinch changes how far apart they are.
 * The gesture is one or the other, decided once: `spread` is the change in
 * the mean distance between the fingers since they landed, `travel` how far
 * their centre has moved.
 *
 * It becomes a zoom when the spread reaches HWM_TRI_ZOOM (3.5 mm) and is at
 * least HWM_TRI_SHARE of the travel, at least two fingers have moved (one
 * finger setting off ahead of the others is the start of a pan), and that
 * has held for HWM_TRI_CONFIRM. A thumb that rests while two fingers close
 * on it has a share of 1; a pan whose fingers splay, well under a half.
 * It is a pan for good once the travel reaches HWM_TRI_PAN without reading
 * as a zoom, so a long swipe never turns into one. With the plane at 100%
 * parting fingers have nothing to zoom and stay a pan.
 *
 * The pan runs meanwhile, as it always has; when the gesture turns out to
 * be a zoom the caller stops it. The zoom accrued before the decision is
 * paid out over HWM_TRI_CATCH_UP, as for two fingers. Units are sensor
 * widths, y scaled by the aspect. */
#define HWM_TRI_ZOOM .022
#define HWM_TRI_SHARE .8
#define HWM_TRI_MOVED .008
#define HWM_TRI_CONFIRM .05
#define HWM_TRI_PAN .035
#define HWM_TRI_CATCH_UP .06
enum { HWM_TRI_UNDECIDED, HWM_TRI_PANNING, HWM_TRI_ZOOMING };
enum { HWM_TRI_NONE, HWM_TRI_BEGIN, HWM_TRI_CHANGE, HWM_TRI_HOLD, HWM_TRI_END };
typedef struct {
    bool tracking; int mode;
    uintptr_t device;
    HWMPlaneContact origin[3];
    double time,origin_size,origin_x,origin_y,size,since,backlog,backlog_rate;
} HWMPlaneTriPinch;
static inline double hwm_plane_tri_size(const HWMPlaneContact *c,double aspect)
{
    double total=0;
    for(int i=0;i<3;i++) for(int j=i+1;j<3;j++) total+=hypot(c[i].x-c[j].x,(c[i].y-c[j].y)*aspect);
    return total/3;
}
/* Feed one contact frame. BEGIN and CHANGE carry the zoom in *delta, as the
 * natural log of the size ratio; HOLD is a zoom in hand that did not move
 * (or a finger lifting early); END means the fingers lifted, or a fourth
 * landed, after a zoom. */
static inline int hwm_plane_tri_pinch_sample(HWMPlaneTriPinch *t,uintptr_t device,const HWMPlaneContact *contacts,int count,
                                             double time,double aspect,bool at_full,double *delta)
{
    if(delta) *delta=0;
    if(!t || !isfinite(time)) return HWM_TRI_NONE;
    if(!(aspect>0) || !isfinite(aspect)) aspect=.625;
    bool zooming=t->tracking && t->mode==HWM_TRI_ZOOMING;
    if(count!=3 || (t->tracking && device!=t->device)) {
        if(zooming && count>0 && count<3 && device==t->device && time>=t->time && time-t->time<.2) return HWM_TRI_HOLD;
        // A partial lift keeps a pan's decision too, so two fingers returning to three cannot zoom.
        if(t->tracking && count>0 && count<3 && device==t->device && time>=t->time && time-t->time<.2) return HWM_TRI_NONE;
        *t=(HWMPlaneTriPinch){0};
        return zooming ? HWM_TRI_END : HWM_TRI_NONE;
    }
    for(int i=0;i<3;i++) if(!isfinite(contacts[i].x) || !isfinite(contacts[i].y)) return zooming ? HWM_TRI_HOLD : HWM_TRI_NONE;
    double size=hwm_plane_tri_size(contacts,aspect);
    double cx=(contacts[0].x+contacts[1].x+contacts[2].x)/3,cy=(contacts[0].y+contacts[1].y+contacts[2].y)/3;
    bool continuous=t->tracking && time>=t->time && time-t->time<.2;
    int moved=0;
    if(continuous) for(int i=0;i<3;i++) {
        int found=-1;
        for(int j=0;j<3;j++) if(contacts[i].id==t->origin[j].id) found=j;
        if(found<0) { continuous=false; break; }
        if(hypot(contacts[i].x-t->origin[found].x,(contacts[i].y-t->origin[found].y)*aspect)>=HWM_TRI_MOVED) ++moved;
    }
    if(!continuous) {
        *t=(HWMPlaneTriPinch){.tracking=true,.device=device,.time=time,.origin_size=size,.origin_x=cx,.origin_y=cy,.size=size,.since=-1};
        for(int i=0;i<3;i++) t->origin[i]=contacts[i];
        return zooming ? HWM_TRI_END : HWM_TRI_NONE;
    }
    double elapsed=time-t->time; t->time=time;
    if(t->mode==HWM_TRI_PANNING) return HWM_TRI_NONE;
    if(t->mode==HWM_TRI_ZOOMING) {
        double d=size>.005 && t->size>.005 ? log(size/t->size) : 0;
        if(!isfinite(d)) d=0;
        t->size=size;
        if(t->backlog!=0) {
            double give=t->backlog_rate*fmax(0,elapsed);
            if(fabs(give)>=fabs(t->backlog)) give=t->backlog;
            t->backlog-=give; d+=give;
        }
        if(d==0) return HWM_TRI_HOLD;
        if(delta) *delta=d;
        return HWM_TRI_CHANGE;
    }
    double signed_spread=size-t->origin_size,spread=fabs(signed_spread);
    double travel=hypot(cx-t->origin_x,(cy-t->origin_y)*aspect);
    bool zoom=spread>=HWM_TRI_ZOOM && spread>=HWM_TRI_SHARE*travel && moved>=2 &&
              !(at_full && signed_spread>0) && size>.005 && t->origin_size>.005;
    if(!zoom) {
        t->since=-1;
        if(travel>=HWM_TRI_PAN) t->mode=HWM_TRI_PANNING;
        return HWM_TRI_NONE;
    }
    if(t->since<0) t->since=time;
    if(time-t->since<HWM_TRI_CONFIRM) return HWM_TRI_NONE;
    double d=log(size/t->origin_size);
    if(!isfinite(d)) return HWM_TRI_NONE;
    t->mode=HWM_TRI_ZOOMING; t->size=size;
    t->backlog=d; t->backlog_rate=d/HWM_TRI_CATCH_UP;
    double give=t->backlog_rate*fmax(0,elapsed);
    if(fabs(give)>=fabs(t->backlog)) give=t->backlog;
    t->backlog-=give;
    if(delta) *delta=give;
    return HWM_TRI_BEGIN;
}
/* Camera velocity at release, from the last few pan samples. A pause before
 * lifting, or too short a history, reads as zero: only a moving release
 * carries on. Units are plane points per second. */
typedef struct { double time[8],x[8],y[8]; unsigned count; } HWMPlaneVelocity;
static inline void hwm_plane_velocity_add(HWMPlaneVelocity *v,double time,double x,double y)
{
    if(!v || !isfinite(time) || !isfinite(x) || !isfinite(y)) return;
    if(v->count && time<v->time[(v->count-1)%8]) v->count=0;
    unsigned i=v->count++%8; v->time[i]=time; v->x[i]=x; v->y[i]=y;
}
static inline HWMPlanePoint hwm_plane_velocity_release(const HWMPlaneVelocity *v,double now,double omega)
{
    HWMPlanePoint zero={0,0};
    if(!v || v->count<2 || !isfinite(now)) return zero;
    unsigned last=(v->count-1)%8;
    if(now<v->time[last] || now-v->time[last]>.06) return zero;
    unsigned available=v->count<8 ? v->count : 8, oldest=last;
    for(unsigned k=1;k<available;k++) {
        unsigned i=(v->count-1-k)%8;
        if(v->time[last]-v->time[i]>.1) break;
        oldest=i;
    }
    double dt=v->time[last]-v->time[oldest];
    if(oldest==last || dt<.012) return zero;
    /* Fingers rarely lift together, and a partial lift holds the camera.
     * Release with the velocity the glide would have reached by now had it
     * begun at the last sample, so motion resumes without a jolt. */
    double decay=isfinite(omega) && omega>0 ? exp(-omega*fmax(0,now-v->time[last])) : 1;
    HWMPlanePoint out={(v->x[last]-v->x[oldest])/dt*decay,(v->y[last]-v->y[oldest])/dt*decay};
    return isfinite(out.x) && isfinite(out.y) ? out : zero;
}
/* A four-finger vertical swipe selects once, then stays latched until all
 * contacts lift. Contact replacement and stale frames establish a new baseline. */
typedef struct {
    bool tracking,fired,engaged;
    uintptr_t device;
    HWMPlaneContact contacts[4];
    double time,dx,dy,motion_y[4];
} HWMPlaneSelectionGesture;
/* Returns +1 for up (overview), -1 for down (active window), or 0. */
static inline int hwm_plane_selection_gesture_sample(HWMPlaneSelectionGesture *g,uintptr_t device,
                                                       const HWMPlaneContact *contacts,int count,double time)
{
    if(!g || !isfinite(time)) return false;
    if(g->engaged && device!=g->device) return false;
    if(count==0) { *g=(HWMPlaneSelectionGesture){0}; return false; }
    if(count!=4) { g->tracking=false; return false; }
    for(int i=0;i<4;i++) if(!isfinite(contacts[i].x) || !isfinite(contacts[i].y)) return false;
    bool continuous=g->tracking && time>=g->time && time-g->time<.2;
    double dx=0,dy=0,motion_y[4]={0};
    if(continuous) for(int i=0;i<4;i++) {
        int found=-1;
        for(int j=0;j<4;j++) if(contacts[i].id==g->contacts[j].id) found=j;
        if(found<0) { continuous=false; break; }
        dx+=(contacts[i].x-g->contacts[found].x)/4;
        dy+=(contacts[i].y-g->contacts[found].y)/4;
        motion_y[i]=g->motion_y[found]+contacts[i].y-g->contacts[found].y;
    }
    if(!continuous) for(int i=0;i<4;i++) motion_y[i]=0;
    for(int i=0;i<4;i++) g->motion_y[i]=motion_y[i];
    if(continuous) { g->dx+=dx; g->dy+=dy; } else { g->dx=0; g->dy=0; }
    g->tracking=true; g->engaged=true; g->device=device; g->time=time;
    for(int i=0;i<4;i++) g->contacts[i]=contacts[i];
    bool together=true;
    for(int i=0;i<4;i++) if(motion_y[i]*(g->dy>=0 ? 1 : -1)<.025) together=false;
    if(!g->fired && together && fabs(g->dy)>=.045 && fabs(g->dy)>fabs(g->dx)*1.3) { g->fired=true; return g->dy>0 ? 1 : -1; }
    return false;
}
#endif
