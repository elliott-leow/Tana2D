#include <assert.h>
#include <stdio.h>
#include "../src/plane_tidy.h"

static bool near(double a,double b) { return fabs(a-b)<1e-9; }
static bool apart(HWMPlaneRect a,HWMPlaneRect b)
{
    return a.x+a.width<=b.x || b.x+b.width<=a.x || a.y+a.height<=b.y || b.y+b.height<=a.y;
}
static HWMPlaneRect moved(HWMPlaneRect r,HWMPlanePoint p) { return (HWMPlaneRect){p.x,p.y,r.width,r.height}; }

/* Three windows in one row with wide gaps close up around the anchor; each
 * keeps its own height on the plane. */
static void test_row_closes_up_around_anchor(void)
{
    HWMPlaneRect blocks[]={{0,0,800,600},{3000,20,700,500},{-2500,-10,600,640}};
    HWMPlanePoint out[3];
    assert(hwm_plane_tidy(blocks,3,12,0,out));
    assert(near(out[0].x,0) && near(out[0].y,0)); // The anchor has not moved.
    assert(near(out[2].x,-612) && near(out[2].y,-10));
    assert(near(out[1].x,812) && near(out[1].y,20));
}

/* Empty stretches on both axes shrink to the gap; nothing else changes. */
static void test_gaps_close(void)
{
    HWMPlaneRect blocks[]={
        {500,0,800,600},
        {-900,40,700,500},
        {4000,2000,600,400}, // Far right and below.
        {200,1900,900,800},
        {0,9000,640,480},    // Far below.
    };
    HWMPlanePoint out[5];
    assert(hwm_plane_tidy(blocks,5,10,5,out)); // No anchor: top-left kept.
    assert(near(out[1].x,-900) && near(out[1].y,40));
    assert(near(out[0].x,310) && near(out[0].y,0));
    assert(near(out[3].x,10) && near(out[3].y,610));
    assert(near(out[2].x,1120) && near(out[2].y,710));
    assert(near(out[4].x,-190) && near(out[4].y,1420));
    for(int i=0;i<5;i++) for(int j=i+1;j<5;j++) assert(apart(moved(blocks[i],out[i]),moved(blocks[j],out[j])));
}

/* A window stacked above another stays above it: columns are kept. */
static void test_column_kept(void)
{
    HWMPlaneRect blocks[]={{204.5,7,1271,1047},{1487.5,5,978,1049},{1487.5,-697,830,690}};
    HWMPlanePoint out[3];
    // Already tidy: nothing moves.
    assert(hwm_plane_tidy(blocks,3,12,1,out));
    for(int i=0;i<3;i++) assert(near(out[i].x,blocks[i].x) && near(out[i].y,blocks[i].y));
    // Far above: it comes down to a gap above, still over the same window.
    blocks[2].y=-5000;
    assert(hwm_plane_tidy(blocks,3,12,1,out));
    assert(near(out[1].x,1487.5) && near(out[1].y,5));
    assert(near(out[2].x,1487.5) && near(out[2].y,-697));
    assert(near(out[0].x,204.5) && near(out[0].y,7));
}

/* A tidy arrangement is left exactly as it is, and nothing overlaps. */
static void test_idempotent(void)
{
    HWMPlaneRect blocks[]={{0,0,800,1000},{50,100,300,200},{4000,300,700,250},{100,5000,500,500},{-700,4800,400,900}};
    HWMPlanePoint once[5],twice[5];
    assert(hwm_plane_tidy(blocks,5,12,1,once));
    assert(near(once[1].x,50) && near(once[1].y,100));
    HWMPlaneRect tidy[5];
    for(int i=0;i<5;i++) tidy[i]=moved(blocks[i],once[i]);
    assert(hwm_plane_tidy(tidy,5,12,1,twice));
    for(int i=0;i<5;i++) assert(near(once[i].x,twice[i].x) && near(once[i].y,twice[i].y));
    for(int i=0;i<5;i++) for(int j=i+1;j<5;j++) assert(apart(tidy[i],tidy[j]));
}

/* A window hidden behind another goes to the nearest free place; the anchor
 * stays, and between two others the smaller one moves. */
static void test_covered_uncovered(void)
{
    HWMPlaneRect blocks[]={{0,0,800,600},{20,10,780,590}};
    HWMPlanePoint out[2];
    assert(hwm_plane_tidy(blocks,2,12,0,out));
    assert(near(out[0].x,0) && near(out[0].y,0));
    assert(apart(moved(blocks[0],out[0]),moved(blocks[1],out[1])));
    // Nearest: straight below (602 down, weighted 1.25) beats 792 right.
    assert(near(out[1].x,20) && near(out[1].y,612));
    // No anchor: the smaller window (block 1) moves, the larger stays.
    assert(hwm_plane_tidy(blocks,2,12,2,out));
    assert(near(out[0].x,0) && near(out[0].y,0));
    assert(apart(moved(blocks[0],out[0]),moved(blocks[1],out[1])));
    // The anchor is the small one: the large one makes way.
    assert(hwm_plane_tidy(blocks,2,12,1,out));
    assert(near(out[1].x,20) && near(out[1].y,10));
    assert(apart(moved(blocks[0],out[0]),moved(blocks[1],out[1])));
}

/* A slight overlap (a quarter of the smaller window or less) is kept. */
static void test_slight_overlap_kept(void)
{
    HWMPlaneRect blocks[]={{0,0,400,400},{380,30,400,400}};
    HWMPlanePoint out[2];
    assert(hwm_plane_tidy(blocks,2,10,0,out));
    assert(near(out[1].x,380) && near(out[1].y,30));
}

static void test_invalid(void)
{
    HWMPlaneRect blocks[]={{0,0,400,400},{0,0,NAN,10}};
    HWMPlanePoint out[2]={{7,7},{7,7}};
    assert(!hwm_plane_tidy(blocks,2,10,0,out));
    assert(near(out[0].x,7));
    assert(!hwm_plane_tidy(blocks,1,-1,0,out));
    assert(hwm_plane_tidy(blocks,0,10,0,out));
    // One block, anchored or not, stays.
    assert(hwm_plane_tidy(blocks,1,10,1,out) && near(out[0].x,0) && near(out[0].y,0));
}

int main(void)
{
    test_row_closes_up_around_anchor();
    test_gaps_close();
    test_column_kept();
    test_idempotent();
    test_covered_uncovered();
    test_slight_overlap_kept();
    test_invalid();
    puts("plane tidy tests passed");
    return 0;
}
