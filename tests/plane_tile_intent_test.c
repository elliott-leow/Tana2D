#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "../src/plane_tile_intent.h"
static void near(double a,double b) { assert(fabs(a-b)<1e-9); }
#define FRAME (1.0/120)

/* Feed a still pointer for `seconds` of frames; returns the final armed state. */
static bool rest(HWMPlaneTileIntent *e,double *t,double x,double y,uint64_t target,double seconds)
{
    bool armed=false;
    for(int i=0;i<(int)lround(seconds*120);i++) { *t+=FRAME; armed=hwm_plane_tile_intent_update(e,*t,x,y,target,true); }
    return armed;
}
static void test_intent(void)
{
    HWMPlaneTileIntent e; double t=0;
    /* Arrives quickly, slows, and pauses: offered about a tenth of a second later. */
    hwm_plane_tile_intent_reset(&e);
    for(int i=0;i<20;i++) { t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,i*15.0,0,i<10?0:7,true)); }
    assert(!rest(&e,&t,285,0,7,.1));
    assert(rest(&e,&t,285,0,7,.1));
    /* Once offered, moving freely inside the target keeps it, however fast. */
    for(int i=0;i<10;i++) { t+=FRAME; assert(hwm_plane_tile_intent_update(&e,t,285+i*30,0,7,true)); }
    /* Leaving withdraws it; coming back needs a fresh pause. */
    t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,700,0,0,true));
    t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,560,0,7,true));
    assert(!rest(&e,&t,560,0,7,.05));
    assert(rest(&e,&t,560,0,7,.2));
    /* A different target is a different offer. */
    t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,560,0,9,true));

    /* A steady sweep across a target never stops long enough. */
    hwm_plane_tile_intent_reset(&e); t=0;
    for(int i=0;i<200;i++) { t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,i*6.0,0,7,true)); } // 720 pt/s
    /* A slow, careful glide over a target is a pause. */
    hwm_plane_tile_intent_reset(&e); t=0;
    bool armed=false;
    for(int i=0;i<60 && !armed;i++) { t+=FRAME; armed=hwm_plane_tile_intent_update(&e,t,i*2.0,0,7,true); } // 240 pt/s
    assert(armed);

    /* Even when samples arrive faster than frames, speed needs enough
     * elapsed time to distinguish a sweep from careful placement. */
    for(int hz=1000;hz<=8000;hz*=2) {
        hwm_plane_tile_intent_reset(&e);
        for(int i=0;i<hz/4;i++) {
            t=(double)i/hz;
            assert(!hwm_plane_tile_intent_update(&e,t,t*800,0,7,true));
        }
        for(int i=0;i<hz/4;i++) {
            t=.25+(double)i/hz;
            armed=hwm_plane_tile_intent_update(&e,t,200+(t-.25)*100,0,7,true);
        }
        assert(armed);
        near(hwm_plane_tile_intent_speed(&e,t),100);
    }

    /* The window under the pointer when the drag began needs travel or a leave. */
    hwm_plane_tile_intent_reset(&e); t=0;
    t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,100,100,7,true));
    assert(!rest(&e,&t,130,100,7,1));
    assert(!rest(&e,&t,148.5,100,7,.05));
    assert(rest(&e,&t,148.5,100,7,.2)); // 48.5 points from the start.
    hwm_plane_tile_intent_reset(&e); t=0;
    t+=FRAME; hwm_plane_tile_intent_update(&e,t,100,100,7,true);
    t+=FRAME; hwm_plane_tile_intent_update(&e,t,110,100,0,true);   // Left it...
    t+=FRAME; hwm_plane_tile_intent_update(&e,t,100,100,7,true);   // ...and came back.
    assert(rest(&e,&t,100,100,7,.25));

    /* Release latches; nothing arms afterwards. */
    hwm_plane_tile_intent_reset(&e); t=0;
    t+=FRAME; hwm_plane_tile_intent_update(&e,t,0,0,7,true);
    t+=FRAME; assert(!hwm_plane_tile_intent_update(&e,t,0,0,7,false));
    assert(!rest(&e,&t,0,0,7,1));
    hwm_plane_tile_intent_reset(&e); t=0;
    t+=FRAME; hwm_plane_tile_intent_update(&e,t,-100,0,0,true);
    assert(rest(&e,&t,0,0,7,.25));
    t+=FRAME; assert(hwm_plane_tile_intent_update(&e,t,900,0,0,false)); // What was offered at release stays.
    t+=FRAME; assert(hwm_plane_tile_intent_update(&e,t,900,0,0,true));

    /* Time running backwards or non-finite input resets rather than arming. */
    hwm_plane_tile_intent_reset(&e); t=1;
    assert(!rest(&e,&t,0,0,7,.05));
    assert(!hwm_plane_tile_intent_update(&e,.5,0,0,7,true));
    assert(!hwm_plane_tile_intent_update(&e,t,NAN,0,7,true));
}
static void test_groups(void)
{
    HWMPlaneRect slot;
    HWMPlaneRect block={100,50,1200,900};
    assert(hwm_plane_split_slot(block,2,0,12,&slot)); near(slot.x,100); near(slot.width,594);
    assert(hwm_plane_split_slot(block,2,1,12,&slot)); near(slot.x,706); near(slot.width,594); near(slot.height,900);
    assert(hwm_plane_split_slot((HWMPlaneRect){0,0,1686,1046},2,1,12,&slot)); near(slot.x,849); near(slot.width,837);
    assert(hwm_plane_split_slot((HWMPlaneRect){0,0,1201,900},3,2,12,&slot)); near(slot.x,808); near(slot.width,393); // Remainder last.
    assert(!hwm_plane_split_slot(block,2,2,12,&slot) && !hwm_plane_split_slot(block,0,0,12,&slot));

    /* Two halves, a stranger, and a third in a different row. */
    HWMPlaneRect rects[]={{706,50,594,900},{100,50,594,900},{2000,50,300,250},{100,1000,594,900}};
    HWMPlaneSplit split;
    assert(hwm_plane_split_find(rects,4,0,1200,900,12,&split));
    assert(split.count==2 && split.members[0]==1 && split.members[1]==0);
    near(split.block.x,100); near(split.block.y,50); near(split.block.width,1200);
    assert(hwm_plane_split_find(rects,4,1,1200,900,12,&split) && split.members[1]==0);
    assert(!hwm_plane_split_find(rects,4,2,1200,900,12,&split));
    assert(!hwm_plane_split_find(rects,4,3,1200,900,12,&split));
    /* A terminal that kept whole cells is still in its column; one that grew is not. */
    rects[0].width=588; rects[0].height=884;
    assert(hwm_plane_split_find(rects,4,1,1200,900,12,&split));
    rects[0].width=640;
    assert(!hwm_plane_split_find(rects,4,1,1200,900,12,&split));
    rects[0].width=594; rects[0].x+=5;
    assert(!hwm_plane_split_find(rects,4,1,1200,900,12,&split));
    /* Thirds are found as thirds, not as a pair of halves. */
    HWMPlaneRect thirds[]={{0,0,392,900},{404,0,392,900},{808,0,392,900}};
    for(size_t i=0;i<3;i++) {
        assert(hwm_plane_split_find(thirds,3,i,1200,900,12,&split) && split.count==3);
        assert(split.members[0]==0 && split.members[1]==1 && split.members[2]==2);
    }
    assert(!hwm_plane_split_find(thirds,2,0,1200,900,12,&split)); // A missing column breaks the group.
    /* A single full-screen window is not a group. */
    HWMPlaneRect whole={0,0,1200,900};
    assert(!hwm_plane_split_find(&whole,1,0,1200,900,12,&split));
}
static void test_index(void)
{
    HWMPlaneRect one={400,0,300,250};
    assert(hwm_plane_split_index(&one,1,500,-1)==0);
    assert(hwm_plane_split_index(&one,1,600,-1)==1);
    /* Hysteresis: 8% of the width either side of the middle (550 +/- 24). */
    assert(hwm_plane_split_index(&one,1,560,1)==1 && hwm_plane_split_index(&one,1,530,1)==1);
    assert(hwm_plane_split_index(&one,1,520,1)==0);
    assert(hwm_plane_split_index(&one,1,570,0)==0 && hwm_plane_split_index(&one,1,580,0)==1);
    HWMPlaneRect pair[]={{0,0,594,900},{606,0,594,900}};
    assert(hwm_plane_split_index(pair,2,100,-1)==0);
    assert(hwm_plane_split_index(pair,2,500,-1)==1);
    assert(hwm_plane_split_index(pair,2,600,-1)==1);  // The gap between them.
    assert(hwm_plane_split_index(pair,2,800,-1)==1);
    assert(hwm_plane_split_index(pair,2,1000,-1)==2);
}
static void test_blocks_and_plans(void)
{
    HWMPlaneRect target={400,200,300,250},block;
    /* At 100% the block is the screen in view. */
    assert(hwm_plane_split_block(target,(HWMPlaneRect){30,40,1200,900},1,&block));
    near(block.x,30); near(block.y,40); near(block.width,1200); near(block.height,900);
    /* Zoomed out it forms around the target, top level with it, still screen-sized. */
    for(int i=0;i<3;i++) {
        double scale=(double[]){.25,.5,.9}[i];
        assert(hwm_plane_split_block(target,(HWMPlaneRect){0,0,1200/scale,900/scale},scale,&block));
        near(block.x,-50); near(block.y,200); near(block.width,1200); near(block.height,900);
    }
    /* Between 90% and 100% the two blend. */
    assert(hwm_plane_split_block(target,(HWMPlaneRect){0,0,1200/.95,900/.95},.95,&block));
    assert(block.x<0 && block.x>-50 && block.width==1200);
    assert(!hwm_plane_split_block(target,(HWMPlaneRect){0,0,1200,900},1.5,&block));
    assert(!hwm_plane_split_block((HWMPlaneRect){0,0,NAN,1},(HWMPlaneRect){0,0,1200,900},1,&block));

    HWMPlaneTilePlan plan;
    assert(hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},2,1,12,&plan));
    assert(plan.count==2 && plan.moving==1); near(plan.slots[1].x,606); near(plan.slots[0].width,594);
    assert(hwm_plane_split_plan((HWMPlaneRect){0,0,1686,1046},3,0,12,&plan)); near(plan.slots[2].x,1132);
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},4,0,12,&plan));  // 291-point columns.
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},5,0,12,&plan));
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},2,2,12,&plan));
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,1200,100},2,0,12,&plan));
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},2,0,-1,&plan));
}
/* Zoomed out, a pair's block slides along the target's row toward what it
 * covers least, always holding the whole target. */
static void test_blocks_among_neighbours(void)
{
    HWMPlaneRect target={400,200,300,250},block,viewport={0,0,2400,1800};
    /* A neighbour docked on the left and open plane to the right: the block
     * starts at the target, so the neighbour stays where it is. */
    HWMPlaneRect left[]={{88,200,300,250}};
    assert(hwm_plane_split_block_among(target,viewport,.5,left,1,12,&block));
    near(block.x,400); near(block.y,200); near(block.width,1200);
    /* Mirror image: the block ends at the target's right edge. */
    HWMPlaneRect right[]={{712,200,300,250}};
    assert(hwm_plane_split_block_among(target,viewport,.5,right,1,12,&block));
    near(block.x,-500);
    /* Neighbours on both sides: the narrower one is covered, and the block
     * ends a gap clear of the wide one (x+1200 == 712-12). */
    HWMPlaneRect both[]={{88,200,300,250},{712,200,900,250}};
    assert(hwm_plane_split_block_among(target,viewport,.5,both,2,12,&block));
    near(block.x,-500); near(hwm_plane_overlap_area(block,both[1]),0);
    /* Nothing near the row, or nothing gained: centred as before. */
    HWMPlaneRect far[]={{400,5000,300,250}};
    assert(hwm_plane_split_block_among(target,viewport,.5,far,1,12,&block)); near(block.x,-50);
    HWMPlaneRect wide[]={{-2000,200,5000,900}};
    assert(hwm_plane_split_block_among(target,viewport,.5,wide,1,12,&block)); near(block.x,-50);
    /* At 100% the block is the screen in view whatever is around. */
    assert(hwm_plane_split_block_among(target,(HWMPlaneRect){30,40,1200,900},1,left,1,12,&block)); near(block.x,30);
}
static bool clear_of(HWMPlaneRect r,const HWMPlaneRect *o,size_t n,double gap)
{
    for(size_t i=0;i<n;i++)
        if(r.x<o[i].x+o[i].width+gap-.02 && r.x+r.width+gap-.02>o[i].x &&
           r.y<o[i].y+o[i].height+gap-.02 && r.y+r.height+gap-.02>o[i].y) return false;
    return true;
}
static double travel(HWMPlaneRect from,HWMPlanePoint to)
{
    return hypot(to.x-from.x,(to.y-from.y)*HWM_PLANE_FREE_VERTICAL);
}
/* A covered window moves to the free place nearest where it was. */
static void test_nearest_free(void)
{
    HWMPlaneRect block={0,0,1200,900};
    HWMPlanePoint at;
    /* Already free: it stays. */
    assert(hwm_plane_nearest_free((HWMPlaneRect){1300,0,300,250},&block,1,12,&at)); near(at.x,1300); near(at.y,0);
    /* Over the right edge: just clear of it, on its own row. */
    assert(hwm_plane_nearest_free((HWMPlaneRect){1000,100,300,250},&block,1,12,&at)); near(at.x,1212); near(at.y,100);
    /* Over the bottom edge, deep inside sideways: just below. */
    assert(hwm_plane_nearest_free((HWMPlaneRect){500,850,300,250},&block,1,12,&at)); near(at.x,500); near(at.y,912);
    /* Sideways wins a near tie (212 across against 192 down): a row stays a row. */
    assert(hwm_plane_nearest_free((HWMPlaneRect){1000,720,300,250},&block,1,12,&at)); near(at.x,1212); near(at.y,720);
    /* Clearly shorter down (162 against 212): down. */
    assert(hwm_plane_nearest_free((HWMPlaneRect){1000,750,300,250},&block,1,12,&at)); near(at.x,1000); near(at.y,912);
    /* The far side is packed with docked windows for screens on end. Beside
     * other windows nothing is free for thousands of points; just above the
     * block, where it was, is. */
    HWMPlaneRect row[12]; row[0]=block;
    for(int k=1;k<12;k++) row[k]=(HWMPlaneRect){1212+(k-1)*312.0,0,300,900};
    HWMPlaneRect covered={1000,100,300,250};
    assert(hwm_plane_nearest_free(covered,row,12,12,&at));
    near(at.x,1000); near(at.y,-262);
    assert(clear_of((HWMPlaneRect){at.x,at.y,300,250},row,12,12));
    /* Exactly the nearest: no coordinate pair nearer than the answer is
     * free, over random planes. */
    unsigned seed=7;
    for(int trial=0;trial<400;trial++) {
        HWMPlaneRect o[24]; size_t n=1+(seed=seed*1103515245+12345)%24;
        for(size_t i=0;i<n;i++) {
            double x=(double)((seed=seed*1103515245+12345)%3000)-1500,y=(double)((seed=seed*1103515245+12345)%2000)-1000;
            double w=160+(double)((seed=seed*1103515245+12345)%800),h=100+(double)((seed=seed*1103515245+12345)%600);
            o[i]=(HWMPlaneRect){x,y,w,h};
        }
        HWMPlaneRect r;
        r.x=(double)((seed=seed*1103515245+12345)%1000)-500; r.y=(double)((seed=seed*1103515245+12345)%800)-400;
        r.width=200+(double)((seed=seed*1103515245+12345)%600); r.height=150+(double)((seed=seed*1103515245+12345)%400);
        assert(hwm_plane_nearest_free(r,o,n,12,&at));
        assert(clear_of((HWMPlaneRect){at.x,at.y,r.width,r.height},o,n,12));
        double best=travel(r,at);
        double xs[1+2*24],ys[1+2*24]; size_t nx=0,ny=0;
        xs[nx++]=r.x; ys[ny++]=r.y;
        for(size_t i=0;i<n;i++) {
            xs[nx++]=o[i].x-r.width-12; xs[nx++]=o[i].x+o[i].width+12;
            ys[ny++]=o[i].y-r.height-12; ys[ny++]=o[i].y+o[i].height+12;
        }
        for(size_t i=0;i<nx;i++) for(size_t j=0;j<ny;j++) {
            HWMPlanePoint c={xs[i],ys[j]};
            if(travel(r,c)<best-1e-6) assert(!clear_of((HWMPlaneRect){c.x,c.y,r.width,r.height},o,n,12.02));
        }
    }
    /* A plane too crowded to search near still yields a free place. */
    HWMPlaneRect grid[400];
    for(int i=0;i<400;i++) grid[i]=(HWMPlaneRect){(i%20)*112.0,(i/20)*112.0,100,100};
    HWMPlaneRect big={500,500,900,700};
    assert(hwm_plane_nearest_free(big,grid,400,12,&at));
    assert(clear_of((HWMPlaneRect){at.x,at.y,900,700},grid,400,12));
    assert(!hwm_plane_nearest_free((HWMPlaneRect){0,0,NAN,1},grid,400,12,&at));
}
int main(void)
{
    test_intent();
    test_groups();
    test_index();
    test_blocks_and_plans();
    test_blocks_among_neighbours();
    test_nearest_free();
    puts("pointer tiling intent, split groups, column choice, plans, block placement and making room passed");
}
