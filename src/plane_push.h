#ifndef HWM_PLANE_PUSH_H
#define HWM_PLANE_PUSH_H
#include <stddef.h>
#include <stdlib.h>
#include "plane_geometry.h"
#include "plane_tile_geometry.h"
/* Pushing windows out of the way. When a window grows to fill the screen, or
 * a split group forms, whatever it would cover is shoved aside the way solid
 * blocks on a table are shoved, rather than lifted off and set down in some
 * free hole elsewhere:
 *
 * - The pusher goes from `from` to `to` (the same rectangle when it simply
 *   appears). A window it reaches is pushed straight away from the face that
 *   reaches it, and only until it sits a gap clear of the pusher. The face is
 *   found by sweeping `from` into `to`: of the two axes, the one that comes
 *   into contact last is the one the faces meet on. So a window beside a
 *   growing window goes sideways and one below it goes down, never over the
 *   top of it. A window that was already under `from` has no face that
 *   reached it, and leaves by the shortest way out of `to`; going up or down
 *   counts a quarter more than going sideways so rows stay rows.
 * - A pushed window pushes in turn whatever is ahead of it in the direction
 *   it travels and in its path, and only on contact: empty space between the
 *   two takes up the push first, so the window ahead moves only once the gap
 *   between them would close. Windows that sat closer than a gap, or
 *   overlapped, keep exactly that offset: a stack moves as one.
 * - Nothing is pushed backwards or across another window, so the order of
 *   windows along every row and column survives.
 *
 * Each window moves in a straight line. Animated on the same curve as the
 * pusher (as the layout does), the space between any two never shrinks below
 * where it ends, so nothing passes through anything on the way. */
#define HWM_PLANE_PUSH_VERTICAL 1.25
#define HWM_PLANE_PUSH_SLACK .01 // Sitting exactly a gap away is clear; never push for rounding.
enum { HWM_PUSH_LEFT=1, HWM_PUSH_RIGHT=2, HWM_PUSH_UP=4, HWM_PUSH_DOWN=8 };

/* Signed distance between intervals [a0,a1] and [b0,b1]: negative when they overlap. */
static inline double hwm_plane_push_apart(double a0,double a1,double b0,double b1) { return fmax(b0-a1,a0-b1); }
/* Closer than `gap` on both axes: in each other's way. */
static inline bool hwm_plane_push_touching(HWMPlaneRect a,HWMPlaneRect b,double gap)
{
    double reach=gap-HWM_PLANE_PUSH_SLACK;
    return hwm_plane_push_apart(a.x,a.x+a.width,b.x,b.x+b.width)<reach &&
           hwm_plane_push_apart(a.y,a.y+a.height,b.y,b.y+b.height)<reach;
}
/* One axis of the sweep: the pusher spans [lo0,hi0] at the start and
 * [lo1,hi1] at the end; the window [b0,b1]. Returns when (0 to 1) the two
 * come within `reach` of each other on this axis for good, and sets *side to
 * the side of the pusher the window is met on: +1 its high edge, -1 its low
 * edge, 0 when they were already that close at the start. */
static inline double hwm_plane_push_meet(double lo0,double hi0,double lo1,double hi1,double b0,double b1,double reach,int *side)
{
    double low=0,high=0; // When the pusher's low edge passes b1, and its high edge b0.
    if(!(lo0<b1+reach)) low=lo1<lo0 ? (b1+reach-lo0)/(lo1-lo0) : INFINITY;
    if(!(hi0>b0-reach)) high=hi1>hi0 ? (b0-reach-hi0)/(hi1-hi0) : INFINITY;
    *side=high>low ? 1 : low>high ? -1 : 0;
    return fmax(low,high);
}
/* How far `body` must go in `direction` to sit `gap` clear of `to`. */
static inline double hwm_plane_push_clearance(HWMPlaneRect to,HWMPlaneRect body,int direction,double gap)
{
    switch(direction) {
    case HWM_PUSH_RIGHT: return to.x+to.width+gap-body.x;
    case HWM_PUSH_LEFT: return body.x+body.width-(to.x-gap);
    case HWM_PUSH_DOWN: return to.y+to.height+gap-body.y;
    case HWM_PUSH_UP: return body.y+body.height-(to.y-gap);
    }
    return 0;
}
/* The way the pusher shoves `body`: one of the HWM_PUSH_ directions. */
static inline int hwm_plane_push_direction(HWMPlaneRect from,HWMPlaneRect to,HWMPlaneRect body,double gap)
{
    double reach=gap-HWM_PLANE_PUSH_SLACK;
    int side_x=0,side_y=0;
    double tx=hwm_plane_push_meet(from.x,from.x+from.width,to.x,to.x+to.width,body.x,body.x+body.width,reach,&side_x);
    double ty=hwm_plane_push_meet(from.y,from.y+from.height,to.y,to.y+to.height,body.y,body.y+body.height,reach,&side_y);
    if(tx>ty && side_x) return side_x>0 ? HWM_PUSH_RIGHT : HWM_PUSH_LEFT;
    if(ty>tx && side_y) return side_y>0 ? HWM_PUSH_DOWN : HWM_PUSH_UP;
    // Already under the pusher, or met exactly at a corner: the shortest way out.
    static const int order[4]={HWM_PUSH_RIGHT,HWM_PUSH_LEFT,HWM_PUSH_DOWN,HWM_PUSH_UP};
    int best=HWM_PUSH_RIGHT; double best_cost=INFINITY;
    for(int i=0;i<4;i++) {
        double cost=fmax(0,hwm_plane_push_clearance(to,body,order[i],gap));
        if(order[i]==HWM_PUSH_DOWN || order[i]==HWM_PUSH_UP) cost*=HWM_PLANE_PUSH_VERTICAL;
        if(cost<best_cost) { best_cost=cost; best=order[i]; }
    }
    return best;
}
static inline void hwm_plane_push_move(HWMPlaneRect *r,int direction,double distance)
{
    if(direction==HWM_PUSH_RIGHT) r->x+=distance;
    else if(direction==HWM_PUSH_LEFT) r->x-=distance;
    else if(direction==HWM_PUSH_DOWN) r->y+=distance;
    else if(direction==HWM_PUSH_UP) r->y-=distance;
}
/* Whether `ahead`'s middle is further along `direction` than `body`'s. */
static inline bool hwm_plane_push_ahead(HWMPlaneRect body,HWMPlaneRect ahead,int direction)
{
    bool horizontal=direction==HWM_PUSH_LEFT || direction==HWM_PUSH_RIGHT;
    double mid=horizontal ? body.x+body.width*.5 : body.y+body.height*.5;
    double ahead_mid=horizontal ? ahead.x+ahead.width*.5 : ahead.y+ahead.height*.5;
    return direction==HWM_PUSH_RIGHT || direction==HWM_PUSH_DOWN ? ahead_mid>mid : ahead_mid<mid;
}
/* Whether `ahead` lies across the path of `body` travelling in `direction`
 * (closer than a gap across it), and if so the space between them along it
 * (negative when they overlap). */
static inline bool hwm_plane_push_in_path(HWMPlaneRect body,HWMPlaneRect ahead,int direction,double gap,double *space)
{
    double reach=gap-HWM_PLANE_PUSH_SLACK;
    bool horizontal=direction==HWM_PUSH_LEFT || direction==HWM_PUSH_RIGHT;
    double across=horizontal ? hwm_plane_push_apart(body.y,body.y+body.height,ahead.y,ahead.y+ahead.height)
                             : hwm_plane_push_apart(body.x,body.x+body.width,ahead.x,ahead.x+ahead.width);
    if(!(across<reach)) return false;
    switch(direction) {
    case HWM_PUSH_RIGHT: *space=ahead.x-(body.x+body.width); break;
    case HWM_PUSH_LEFT: *space=body.x-(ahead.x+ahead.width); break;
    case HWM_PUSH_DOWN: *space=ahead.y-(body.y+body.height); break;
    default: *space=body.y-(ahead.y+ahead.height); break;
    }
    return true;
}
/* out[i] is where bodies[i]'s top-left corner goes: unchanged for those
 * nothing reaches. Returns false (leaving out alone) for invalid input. */
static inline bool hwm_plane_push(HWMPlaneRect from,HWMPlaneRect to,const HWMPlaneRect *bodies,size_t count,double gap,HWMPlanePoint *out)
{
    if(!hwm_plane_rect_valid(to) || (!bodies && count) || (!out && count) || !isfinite(gap) || gap<0) return false;
    if(!count) return true;
    if(!hwm_plane_rect_valid(from)) from=to;
    HWMPlaneRect *at=(HWMPlaneRect *)malloc(count*sizeof(*at));
    int *pushed=(int *)calloc(count,sizeof(*pushed)),*hit=(int *)calloc(count,sizeof(*hit));
    if(!at || !pushed || !hit) { free(at); free(pushed); free(hit); return false; }
    for(size_t i=0;i<count;i++) at[i]=bodies[i];
    static const int directions[4]={HWM_PUSH_RIGHT,HWM_PUSH_LEFT,HWM_PUSH_DOWN,HWM_PUSH_UP};
    /* Relax until nothing is in anything's way. Every push only carries a
     * window further from the pusher, so this settles; the cap is a guard. */
    bool changed=true;
    for(size_t pass=0;changed && pass<4*count+16;pass++) {
        changed=false;
        for(size_t i=0;i<count;i++) {
            if(!hwm_plane_rect_valid(at[i]) || !hwm_plane_push_touching(at[i],to,gap)) continue;
            if(!hit[i]) hit[i]=hwm_plane_push_direction(from,to,bodies[i],gap);
            double distance=hwm_plane_push_clearance(to,at[i],hit[i],gap);
            if(distance>0) { hwm_plane_push_move(&at[i],hit[i],distance); pushed[i]|=hit[i]; changed=true; }
        }
        for(size_t i=0;i<count;i++) for(int d=0;d<4;d++) {
            int direction=directions[d];
            if(!(pushed[i]&direction)) continue;
            for(size_t j=0;j<count;j++) {
                double space,was;
                /* Which of two is ahead is settled by where they started:
                 * the pusher can carry two stacked windows to one place. */
                if(j==i || !hwm_plane_rect_valid(at[j]) || !hwm_plane_push_ahead(bodies[i],bodies[j],direction) ||
                   !hwm_plane_push_in_path(at[i],at[j],direction,gap,&space)) continue;
                // Keep the gap, or the offset they already had if closer.
                if(!hwm_plane_push_in_path(bodies[i],bodies[j],direction,gap,&was)) was=gap;
                double need=fmin(gap,was);
                if(space<need-HWM_PLANE_PUSH_SLACK) { hwm_plane_push_move(&at[j],direction,need-space); pushed[j]|=direction; changed=true; }
            }
        }
    }
    for(size_t i=0;i<count;i++) out[i]=(HWMPlanePoint){at[i].x,at[i].y};
    free(at); free(pushed); free(hit);
    return true;
}

/* Where a window filling the screen goes: a screen-sized block. At 100% it
 * is the screen in view, moved only as far as needed to hold the whole
 * window (or, for a window larger than the screen, to lie within it), so a
 * window on screen fills exactly what is being looked at and the camera
 * stays put. Zoomed out it keeps the window's place along its row
 * (hwm_plane_split_row_x): its top level with the window's, sliding toward
 * whatever covers least of the windows around, since all of that has to be
 * pushed aside. The two blend across the last 10% of zoom. `viewport` is the
 * camera's world rectangle. */
static inline double hwm_plane_fill_clamp(double value,double a,double b)
{
    return fmin(fmax(value,fmin(a,b)),fmax(a,b));
}
static inline bool hwm_plane_fill_block(HWMPlaneRect window,HWMPlaneRect viewport,double scale,
                                        const HWMPlaneRect *others,size_t count,double gap,HWMPlaneRect *out)
{
    if(!out || !hwm_plane_rect_valid(window) || !hwm_plane_rect_valid(viewport) || !isfinite(scale) || scale<=0) return false;
    double width=viewport.width*scale,height=viewport.height*scale;
    double screen_x=hwm_plane_fill_clamp(viewport.x+(viewport.width-width)*.5,window.x,window.x+window.width-width);
    double screen_y=hwm_plane_fill_clamp(viewport.y+(viewport.height-height)*.5,window.y,window.y+window.height-height);
    double follow=fmax(0,fmin(1,(1-scale)/.1));
    double own_x=follow>0 ? hwm_plane_split_row_x(window,width,height,others,count,gap) : screen_x,own_y=window.y;
    *out=(HWMPlaneRect){round(screen_x+(own_x-screen_x)*follow),round(screen_y+(own_y-screen_y)*follow),width,height};
    return hwm_plane_rect_valid(*out);
}
#endif
