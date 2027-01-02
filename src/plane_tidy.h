#ifndef HWM_PLANE_TIDY_H
#define HWM_PLANE_TIDY_H
#include <stddef.h>
#include <stdlib.h>
#include "plane_geometry.h"
#include "plane_tile_geometry.h"
/* Tidying the plane. After long use windows end up scattered: far apart
 * across wide empty stretches, and some mostly hidden behind others. Tidying
 * removes those two things and nothing else, so the arrangement the user
 * remembers survives it: a window left of, right of, above or below another
 * stays so, and columns and rows stay as they were. (Reflowing everything
 * into rows from one left edge, the obvious alternative, carried a window
 * stacked above another across the plane, away from where it was known.)
 *
 * Blocks are what move as one: a window, or a split group's whole block.
 *
 * 1. Uncover. A block more than a quarter hidden behind another (by the
 *    smaller one's area) goes to the nearest free place, a gap clear of
 *    every other block (hwm_plane_nearest_free). The anchor never moves; of
 *    two others the smaller one does. Slight overlaps are left alone.
 * 2. Close up. On each axis separately, every stretch of the plane that no
 *    block spans and that is wider than the gap shrinks to the gap. Blocks
 *    move only by whole stretches, so blocks apart stay apart (by at least
 *    the gap, or as close as they already were), blocks that overlap keep
 *    their offset, and the order on each axis is kept.
 *
 * Finally everything shifts so that the anchor block (the focused window's)
 * does not move at all: the camera can stay where it is and the rest closes
 * in around what the user is looking at. Without an anchor the arrangement
 * keeps its top-left corner.
 *
 * Tidying a tidy arrangement changes nothing. */
#define HWM_PLANE_TIDY_COVERED .25

static inline double hwm_plane_tidy_area(HWMPlaneRect r) { return r.width*r.height; }
/* How much of the smaller of two blocks the other covers, 0 to 1. */
static inline double hwm_plane_tidy_covered(HWMPlaneRect a,HWMPlaneRect b)
{
    double w=fmin(a.x+a.width,b.x+b.width)-fmax(a.x,b.x),h=fmin(a.y+a.height,b.y+b.height)-fmax(a.y,b.y);
    double smaller=fmin(hwm_plane_tidy_area(a),hwm_plane_tidy_area(b));
    return w>0 && h>0 && smaller>0 ? w*h/smaller : 0;
}
/* A portable stable insertion sort of indices by a key: qsort_r's argument
 * order differs between platforms, and the counts here are a few dozen. */
static inline void hwm_plane_tidy_sort(size_t *items,size_t count,const double *key)
{
    for(size_t i=1;i<count;i++) {
        size_t item=items[i],j=i;
        while(j>0 && key[items[j-1]]>key[item]) { items[j]=items[j-1]; j--; }
        items[j]=item;
    }
}
/* Step 2 on one axis: `start` and `length` per block, `shift` filled with how
 * far each block moves back. `order` is scratch of `count` entries. */
static inline void hwm_plane_tidy_close_up(const double *start,const double *length,size_t count,double gap,size_t *order,double *shift)
{
    for(size_t i=0;i<count;i++) order[i]=i;
    hwm_plane_tidy_sort(order,count,start);
    double end=-INFINITY,total=0;
    for(size_t k=0;k<count;k++) {
        size_t i=order[k];
        if(k && start[i]-end>gap) total+=start[i]-end-gap;
        shift[i]=total;
        end=fmax(end,start[i]+length[i]);
    }
}
/* out[i] is where blocks[i]'s top-left corner goes. `anchor` is an index
 * into blocks, or count for none. Returns false (and leaves out alone) for
 * invalid input. */
static inline bool hwm_plane_tidy(const HWMPlaneRect *blocks,size_t count,double gap,size_t anchor,HWMPlanePoint *out)
{
    if(!blocks || !out || !isfinite(gap) || gap<0) return false;
    if(!count) return true;
    for(size_t i=0;i<count;i++) if(!hwm_plane_rect_valid(blocks[i])) return false;
    HWMPlaneRect *at=(HWMPlaneRect *)malloc(count*sizeof(*at)), *others=(HWMPlaneRect *)malloc(count*sizeof(*others));
    size_t *order=(size_t *)malloc(count*sizeof(*order));
    double *key=(double *)malloc(4*count*sizeof(*key));
    if(!at || !others || !order || !key) { free(at); free(others); free(order); free(key); return false; }
    for(size_t i=0;i<count;i++) at[i]=blocks[i];
    // 1. Uncover: the anchor first, then the larger blocks, each checked
    // against those before it; the one found covered is the one that moves.
    for(size_t i=0;i<count;i++) { order[i]=i; key[i]=i==anchor ? -INFINITY : -hwm_plane_tidy_area(blocks[i]); }
    hwm_plane_tidy_sort(order,count,key);
    for(size_t k=1;k<count;k++) {
        size_t i=order[k]; bool covered=false;
        for(size_t e=0;e<k && !covered;e++) covered=hwm_plane_tidy_covered(at[order[e]],at[i])>HWM_PLANE_TIDY_COVERED;
        if(!covered) continue;
        size_t n=0;
        for(size_t j=0;j<count;j++) if(j!=i) others[n++]=at[j];
        HWMPlanePoint free_at;
        if(hwm_plane_nearest_free(at[i],others,n,gap,&free_at)) { at[i].x=free_at.x; at[i].y=free_at.y; }
    }
    // 2. Close up, each axis on its own.
    double *start=key,*length=key+count,*shift_x=key+2*count,*shift_y=key+3*count;
    for(size_t i=0;i<count;i++) { start[i]=at[i].x; length[i]=at[i].width; }
    hwm_plane_tidy_close_up(start,length,count,gap,order,shift_x);
    for(size_t i=0;i<count;i++) { start[i]=at[i].y; length[i]=at[i].height; }
    hwm_plane_tidy_close_up(start,length,count,gap,order,shift_y);
    for(size_t i=0;i<count;i++) out[i]=(HWMPlanePoint){at[i].x-shift_x[i],at[i].y-shift_y[i]};
    // The anchor stays exactly where it is; without one, the top-left corner.
    double dx=0,dy=0;
    if(anchor<count) { dx=blocks[anchor].x-out[anchor].x; dy=blocks[anchor].y-out[anchor].y; }
    else {
        double left=INFINITY,top=INFINITY,new_left=INFINITY,new_top=INFINITY;
        for(size_t i=0;i<count;i++) {
            left=fmin(left,blocks[i].x); top=fmin(top,blocks[i].y);
            new_left=fmin(new_left,out[i].x); new_top=fmin(new_top,out[i].y);
        }
        dx=left-new_left; dy=top-new_top;
    }
    for(size_t i=0;i<count;i++) { out[i].x+=dx; out[i].y+=dy; }
    free(at); free(others); free(order); free(key);
    return true;
}
#endif
