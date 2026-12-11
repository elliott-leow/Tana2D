#ifndef HWM_PLANE_TILE_GEOMETRY_H
#define HWM_PLANE_TILE_GEOMETRY_H
#include <stddef.h>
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
        if(base<HWM_PLANE_SPLIT_MIN_WIDTH*.5) continue;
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
        double middle=members[i].x+members[i].width*.5,band=members[i].width*.08;
        double edge=held<0 ? middle : (long)i<held ? middle-band : middle+band;
        if(x>edge) ++index;
    }
    return index;
}
/* The block a new pair forms in around a lone target. At 100% it is the
 * screen being looked at. Zoomed out it keeps the target's place: centred on
 * it, its top level with the target's so a row stays a row. The two blend
 * across the last 10% of zoom so the proposal never jumps. `viewport` is the
 * camera's world rectangle; the block is the usable screen at 100%. */
static inline bool hwm_plane_split_block(HWMPlaneRect target,HWMPlaneRect viewport,double scale,HWMPlaneRect *out)
{
    if(!out || !hwm_plane_rect_valid(target) || !hwm_plane_rect_valid(viewport) ||
       !isfinite(scale) || scale<=0 || scale>1) return false;
    double width=viewport.width*scale,height=viewport.height*scale;
    double screen_x=viewport.x+(viewport.width-width)*.5,screen_y=viewport.y+(viewport.height-height)*.5;
    double own_x=target.x+target.width*.5-width*.5,own_y=target.y;
    double follow=fmax(0,fmin(1,(1-scale)/.1));
    *out=(HWMPlaneRect){round(screen_x+(own_x-screen_x)*follow),round(screen_y+(own_y-screen_y)*follow),width,height};
    return hwm_plane_rect_valid(*out);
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
#endif
