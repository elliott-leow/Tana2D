#ifndef HWM_PLANE_TILE_GEOMETRY_H
#define HWM_PLANE_TILE_GEOMETRY_H
#include <stddef.h>
#include <stdlib.h>
#include "plane_geometry.h"
/* Split groups. Windows tiled together share one screen-sized block of the
 * plane, side by side in equal columns separated by the window gap, so the
 * group fills the screen exactly whenever the camera frames it at 100%.
 * A group is recognised from the windows' own geometry, not stored state:
 * it survives undo, relaunch and app restarts, and it dissolves the moment
 * a member is moved or resized away from its column. */
#define HWM_PLANE_SPLIT_MAX 4
#define HWM_PLANE_SPLIT_MIN_WIDTH 360.0
#define HWM_PLANE_SPLIT_MIN_HEIGHT 180.0

typedef struct { HWMPlaneRect block; size_t count; size_t members[HWM_PLANE_SPLIT_MAX]; } HWMPlaneSplit;

/* Column `index` of `count` equal columns across `block`. Whole points: the
 * last column takes any remainder so the group spans the block exactly. */
static inline bool hwm_plane_split_slot(HWMPlaneRect block,size_t count,size_t index,double gap,HWMPlaneRect *out)
{
    if(!out || count<1 || index>=count || !hwm_plane_rect_valid(block) || !isfinite(gap) || gap<0) return false;
    double base=floor((block.width-gap*(double)(count-1))/(double)count);
    if(!(base>0)) return false;
    double x=block.x+(double)index*(base+gap);
    double width=index+1==count ? block.x+block.width-x : base;
    *out=(HWMPlaneRect){x,block.y,width,block.height};
    return hwm_plane_rect_valid(*out);
}
/* A window occupies a column when it sits at the column's origin and is no
 * larger than it. Applications may accept a little less than they are asked
 * for (terminals keep whole character cells), never more. */
static inline bool hwm_plane_split_fills(HWMPlaneRect window,HWMPlaneRect slot)
{
    // Most peers fail the origin test. Validate dimensions only for nearby ones.
    return fabs(window.x-slot.x)<=2 && fabs(window.y-slot.y)<=2 &&
           hwm_plane_rect_valid(window) && hwm_plane_rect_valid(slot) &&
           window.width<=slot.width+2 && window.width>=slot.width*.5 &&
           window.height<=slot.height+2 && window.height>=slot.height*.5;
}
/* The group that rects[self] belongs to, if any: `width` x `height` is the
 * block (the usable screen at 100%). Members are listed left to right. */
static inline bool hwm_plane_split_find(const HWMPlaneRect *rects,size_t count,size_t self,
                                        double width,double height,double gap,HWMPlaneSplit *out)
{
    if(!rects || self>=count || !hwm_plane_rect_valid(rects[self]) || !isfinite(width) || !isfinite(height) ||
       width<=0 || height<=0 || !isfinite(gap) || gap<0) return false;
    HWMPlaneRect own=rects[self];
    // Every possible column has the same height.
    if(own.height<height*.5 || own.height>height+2) return false;
    for(size_t n=HWM_PLANE_SPLIT_MAX;n>=2;n--) {
        double base=floor((width-gap*(double)(n-1))/(double)n);
        // The final column alone gets the rounding remainder (< n).
        if(base<HWM_PLANE_SPLIT_MIN_WIDTH*.5 || own.width<base*.5 || own.width>base+n+2) continue;
        for(size_t k=0;k<n;k++) {
            HWMPlaneRect block={own.x-(double)k*(base+gap),own.y,width,height},slot;
            if(!hwm_plane_split_slot(block,n,k,gap,&slot) || !hwm_plane_split_fills(own,slot)) continue;
            HWMPlaneSplit found={block,n,{0}};
            found.members[k]=self;
            bool complete=true;
            for(size_t i=0;i<n && complete;i++) {
                if(i==k) continue;
                complete=false;
                if(!hwm_plane_split_slot(block,n,i,gap,&slot)) break;
                // Columns are far apart, so no window can fill two of them.
                for(size_t j=0;j<count && !complete;j++)
                    if(j!=self && hwm_plane_split_fills(rects[j],slot)) { found.members[i]=j; complete=true; }
            }
            if(complete) { if(out) *out=found; return true; }
        }
    }
    return false;
}
/* Where the held window joins `count` windows (a group's members or a lone
 * target, left to right): 0 before the first, count after the last. Each
 * member's middle is the boundary between landing before or after it, with
 * hysteresis around the one last shown (`held`, or -1) so a pointer resting
 * on a middle never flickers between the two. */
static inline size_t hwm_plane_split_index(const HWMPlaneRect *members,size_t count,double x,long held)
{
    if(!members || !isfinite(x)) return 0;
    size_t index=0;
    for(size_t i=0;i<count;i++) {
        double middle=members[i].x+members[i].width*.5,band=fmin(24,members[i].width*.08);
        double edge=held<0 ? middle : (long)i<held ? middle-band : middle+band;
        if(x>edge) ++index;
    }
    return index;
}
/* Where, zoomed out, a new pair's block sits along the target's row: its
 * left edge. The block always holds the whole target and its top stays
 * level with the target's, so a row stays a row; within that it slides
 * toward whatever covers the least of the windows around (`others`, every
 * window except the pair), since everything it covers has to move aside.
 * Centred on the target when nothing is to be gained, so an open plane looks
 * as before. Candidates are the centred place, the two extremes, and the
 * places a gap clear of each neighbour's side. */
static inline double hwm_plane_split_row_x(HWMPlaneRect target,double width,double height,
                                           const HWMPlaneRect *others,size_t count,double gap)
{
    double centred=target.x+target.width*.5-width*.5,lo=target.x+target.width-width,hi=target.x;
    if(!others || !count || !(lo<hi) || !isfinite(gap) || gap<0) return centred;
    double best=centred,best_area=INFINITY,best_away=INFINITY;
    for(size_t i=0;i<=2*count+2;i++) {
        double x;
        if(i==0) x=centred; else if(i==1) x=lo; else if(i==2) x=hi;
        else {
            HWMPlaneRect o=others[(i-3)/2];
            if(!hwm_plane_rect_valid(o) || o.y>=target.y+height || o.y+o.height<=target.y) continue;
            x=(i-3)%2 ? o.x-gap-width : o.x+o.width+gap;
        }
        if(!isfinite(x) || x<lo || x>hi) continue;
        HWMPlaneRect block={x,target.y,width,height};
        double area=0;
        for(size_t k=0;k<count;k++) if(hwm_plane_rect_valid(others[k])) area+=hwm_plane_overlap_area(block,others[k]);
        double away=fabs(x-centred);
        // A hair's difference in covered area is no reason to leave the middle.
        if(area<best_area-1 || (area<=best_area+1 && away<best_away)) { best=x; best_area=fmin(area,best_area); best_away=away; }
    }
    return best;
}
/* The block a new pair forms in around a lone target. At 100% it is the
 * screen being looked at. Zoomed out it keeps the target's place along its
 * row (hwm_plane_split_row_x), its top level with the target's. The two
 * blend across the last 10% of zoom so the proposal never jumps. `viewport`
 * is the camera's world rectangle; the block is the usable screen at 100%. */
static inline bool hwm_plane_split_block_among(HWMPlaneRect target,HWMPlaneRect viewport,double scale,
                                               const HWMPlaneRect *others,size_t count,double gap,HWMPlaneRect *out)
{
    if(!out || !hwm_plane_rect_valid(target) || !hwm_plane_rect_valid(viewport) ||
       !isfinite(scale) || scale<=0 || scale>1) return false;
    double width=viewport.width*scale,height=viewport.height*scale;
    double screen_x=viewport.x+(viewport.width-width)*.5,screen_y=viewport.y+(viewport.height-height)*.5;
    double follow=fmax(0,fmin(1,(1-scale)/.1));
    double own_x=follow>0 ? hwm_plane_split_row_x(target,width,height,others,count,gap) : 0,own_y=target.y;
    *out=(HWMPlaneRect){round(screen_x+(own_x-screen_x)*follow),round(screen_y+(own_y-screen_y)*follow),width,height};
    return hwm_plane_rect_valid(*out);
}
static inline bool hwm_plane_split_block(HWMPlaneRect target,HWMPlaneRect viewport,double scale,HWMPlaneRect *out)
{
    return hwm_plane_split_block_among(target,viewport,scale,NULL,0,0,out);
}

/* One proposed arrangement: `count` windows left to right across `block`;
 * the held window takes column `moving`. */
typedef struct {
    size_t count,moving;
    uint32_t ids[HWM_PLANE_SPLIT_MAX];
    HWMPlaneRect block,slots[HWM_PLANE_SPLIT_MAX];
} HWMPlaneTilePlan;
static inline bool hwm_plane_split_plan(HWMPlaneRect block,size_t count,size_t moving,double gap,HWMPlaneTilePlan *out)
{
    if(!out || count<2 || count>HWM_PLANE_SPLIT_MAX || moving>=count || !hwm_plane_rect_valid(block) ||
       !isfinite(gap) || gap<0 || block.height<HWM_PLANE_SPLIT_MIN_HEIGHT) return false;
    HWMPlaneTilePlan plan={count,moving,{0},block,{{0}}};
    for(size_t i=0;i<count;i++) {
        if(!hwm_plane_split_slot(block,count,i,gap,&plan.slots[i]) || plan.slots[i].width<HWM_PLANE_SPLIT_MIN_WIDTH) return false;
    }
    *out=plan;
    return true;
}

/* Making room. A window the new block covers moves to the free place nearest
 * where it was: every obstacle `gap` away (touching at exactly the gap is
 * clear), the travel as short as possible. Moving up or down counts a
 * quarter more than moving sideways, so a window keeps its row when the two
 * are close. Searching only beside other windows, as new windows are
 * placed, sent a covered window past whole rows of neighbours whenever the
 * spots beside them were taken.
 *
 * The nearest place lies where x is the window's own or a gap clear of an
 * obstacle's side, and likewise for y, so only those coordinates are tried,
 * nearest first. Past HWM_PLANE_FREE_TRIES of each the window goes a gap
 * clear of every obstacle to the right, which is always free. */
#define HWM_PLANE_FREE_TRIES 96
#define HWM_PLANE_FREE_VERTICAL 1.25
static inline bool hwm_plane_free_at(HWMPlaneRect rect,const HWMPlaneRect *obstacles,size_t count,double gap)
{
    double reach=gap-.01; // Placements sit exactly a gap away; never refuse one for rounding.
    for(size_t i=0;i<count;i++) {
        HWMPlaneRect o=obstacles[i];
        if(!hwm_plane_rect_valid(o)) continue;
        if(rect.x<o.x+o.width+reach && rect.x+rect.width+reach>o.x &&
           rect.y<o.y+o.height+reach && rect.y+rect.height+reach>o.y) return false;
    }
    return true;
}
typedef struct { double value,away; } HWMPlaneFreeCoordinate;
static inline int hwm_plane_free_order(const void *a,const void *b)
{
    const HWMPlaneFreeCoordinate *x=(const HWMPlaneFreeCoordinate *)a,*y=(const HWMPlaneFreeCoordinate *)b;
    if(x->away!=y->away) return x->away<y->away ? -1 : 1;
    return x->value<y->value ? -1 : x->value>y->value;
}
static inline bool hwm_plane_nearest_free(HWMPlaneRect rect,const HWMPlaneRect *obstacles,size_t count,double gap,HWMPlanePoint *out)
{
    if(!out || !hwm_plane_rect_valid(rect) || (!obstacles && count) || !isfinite(gap) || gap<0) return false;
    if(hwm_plane_free_at(rect,obstacles,count,gap)) { *out=(HWMPlanePoint){rect.x,rect.y}; return true; }
    HWMPlaneFreeCoordinate *xs=(HWMPlaneFreeCoordinate *)malloc((1+2*count)*sizeof(HWMPlaneFreeCoordinate));
    HWMPlaneFreeCoordinate *ys=(HWMPlaneFreeCoordinate *)malloc((1+2*count)*sizeof(HWMPlaneFreeCoordinate));
    if(!xs || !ys) { free(xs); free(ys); return false; }
    size_t nx=0,ny=0;
    double right=-INFINITY;
    xs[nx++]=(HWMPlaneFreeCoordinate){rect.x,0}; ys[ny++]=(HWMPlaneFreeCoordinate){rect.y,0};
    for(size_t i=0;i<count;i++) {
        HWMPlaneRect o=obstacles[i];
        if(!hwm_plane_rect_valid(o)) continue;
        right=fmax(right,o.x+o.width);
        double x[2]={o.x-rect.width-gap,o.x+o.width+gap},y[2]={o.y-rect.height-gap,o.y+o.height+gap};
        for(int k=0;k<2;k++) {
            if(isfinite(x[k])) xs[nx++]=(HWMPlaneFreeCoordinate){x[k],fabs(x[k]-rect.x)};
            if(isfinite(y[k])) ys[ny++]=(HWMPlaneFreeCoordinate){y[k],fabs(y[k]-rect.y)*HWM_PLANE_FREE_VERTICAL};
        }
    }
    qsort(xs,nx,sizeof(*xs),hwm_plane_free_order);
    qsort(ys,ny,sizeof(*ys),hwm_plane_free_order);
    if(nx>HWM_PLANE_FREE_TRIES) nx=HWM_PLANE_FREE_TRIES;
    if(ny>HWM_PLANE_FREE_TRIES) ny=HWM_PLANE_FREE_TRIES;
    double best=INFINITY; HWMPlanePoint found={rect.x,rect.y};
    for(size_t i=0;i<nx && xs[i].away<best;i++) {
        if(i && xs[i].value==xs[i-1].value) continue;
        for(size_t j=0;j<ny;j++) {
            if(j && ys[j].value==ys[j-1].value) continue;
            double cost=hypot(xs[i].away,ys[j].away);
            if(cost>=best) break; // Later y only travel further.
            HWMPlaneRect candidate={xs[i].value,ys[j].value,rect.width,rect.height};
            if(hwm_plane_free_at(candidate,obstacles,count,gap)) { best=cost; found=(HWMPlanePoint){candidate.x,candidate.y}; break; }
        }
    }
    free(xs); free(ys);
    if(!isfinite(best)) found=(HWMPlanePoint){right+gap,rect.y};
    *out=found;
    return isfinite(found.x) && isfinite(found.y);
}
#endif
