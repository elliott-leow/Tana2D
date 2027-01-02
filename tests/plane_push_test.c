#include <assert.h>
#include <stdio.h>
#include "../src/plane_push.h"

static bool near(double a,double b) { return fabs(a-b)<1e-9; }
static HWMPlaneRect moved(HWMPlaneRect r,HWMPlanePoint p) { return (HWMPlaneRect){p.x,p.y,r.width,r.height}; }
static bool overlap(HWMPlaneRect a,HWMPlaneRect b)
{
    return fmin(a.x+a.width,b.x+b.width)-fmax(a.x,b.x)>1e-6 && fmin(a.y+a.height,b.y+b.height)-fmax(a.y,b.y)>1e-6;
}

/* A window growing to the right shoves its row along. Each neighbour stops a
 * gap from what pushed it; open space absorbs the push, so the far window,
 * with room to spare, never moves. */
static void test_a_row_is_shoved_along(void)
{
    HWMPlaneRect from={0,0,600,900},to={0,0,1200,900};
    HWMPlaneRect row[]={{612,0,600,900},{1224,0,600,900},{3000,0,600,900}};
    HWMPlanePoint out[3];
    assert(hwm_plane_push(from,to,row,3,12,out));
    assert(near(out[0].x,1212) && near(out[0].y,0));
    assert(near(out[1].x,1824) && near(out[1].y,0));
    assert(near(out[2].x,3000) && near(out[2].y,0));
}

/* What the pusher's bottom edge meets goes down; what its right edge meets
 * goes right, even when going down would be shorter. A window below and to
 * the right is met by whichever face reaches it last on its way out. */
static void test_each_window_leaves_by_the_face_that_meets_it(void)
{
    HWMPlaneRect from={0,0,600,400},to={0,0,1200,900};
    HWMPlaneRect around[]={
        {0,412,600,400},    // Below.
        {612,350,300,500},  // Beside it and reaching far below: still pushed right, though down is shorter.
        {700,500,300,300},  // Below and right: its bottom edge meets this one last.
    };
    HWMPlanePoint out[3];
    assert(hwm_plane_push(from,to,around,3,12,out));
    assert(near(out[0].x,0) && near(out[0].y,912));
    assert(near(out[1].x,1212) && near(out[1].y,350));
    assert(near(out[2].x,700) && near(out[2].y,912));
    // Growing to the left pushes left.
    HWMPlaneRect left={200,0,300,900};
    assert(hwm_plane_push((HWMPlaneRect){600,0,600,900},to,&left,1,12,out));
    assert(near(out[0].x,-312) && near(out[0].y,0));
}

/* A block that simply appears pushes what is under it out the shortest way,
 * preferring sideways: rows stay rows. */
static void test_a_block_that_appears_pushes_the_shortest_way_out(void)
{
    HWMPlaneRect to={0,0,1200,900};
    HWMPlaneRect under[]={
        {1000,300,400,300},  // Mostly beyond the right edge.
        {-300,-200,400,300}, // Over the top-left corner: 112 left or 112 up; left wins.
        {300,800,400,300},   // Over the bottom edge.
    };
    HWMPlanePoint out[3];
    assert(hwm_plane_push(to,to,under,3,12,out));
    assert(near(out[0].x,1212) && near(out[0].y,300));
    assert(near(out[1].x,-412) && near(out[1].y,-200));
    assert(near(out[2].x,300) && near(out[2].y,912));
}

/* Overlapping windows ahead move as one, keeping their offset; a window in
 * the next row, a gap below, is not in the way and stays. */
static void test_stacks_move_together_and_other_rows_stay(void)
{
    HWMPlaneRect from={0,0,600,900},to={0,0,1200,900};
    HWMPlaneRect scene[]={{612,0,400,400},{700,50,400,400},{1300,912,400,400}};
    HWMPlanePoint out[3];
    assert(hwm_plane_push(from,to,scene,3,12,out));
    assert(near(out[0].x,1212) && near(out[0].y,0));
    assert(near(out[1].x,1300) && near(out[1].y,50)); // Still 88 to the right of the first.
    assert(near(out[2].x,1300) && near(out[2].y,912));
}

/* Nothing is pushed toward the pusher or over it, and windows already clear
 * by a gap are never touched. */
static void test_nothing_clear_moves(void)
{
    HWMPlaneRect from={0,0,600,900},to={0,0,1200,900};
    HWMPlaneRect clear[]={{-612,0,600,900},{1212,0,600,900},{0,912,1200,300}};
    HWMPlanePoint out[3];
    assert(hwm_plane_push(from,to,clear,3,12,out));
    for(int i=0;i<3;i++) assert(near(out[i].x,clear[i].x) && near(out[i].y,clear[i].y));
    assert(hwm_plane_push(from,to,NULL,0,12,NULL));
    assert(!hwm_plane_push(from,(HWMPlaneRect){0,0,NAN,1},clear,3,12,out));
    assert(!hwm_plane_push(from,to,clear,3,-1,out));
}

/* Scattered scenes: afterwards nothing is in the pusher's way, and no two
 * windows that were apart now overlap. */
static void test_random_scenes(void)
{
    srand(7);
    enum { N=24 };
    for(int scene=0;scene<400;scene++) {
        HWMPlaneRect from={(double)(rand()%800),(double)(rand()%600),300+(double)(rand()%600),200+(double)(rand()%500)};
        HWMPlaneRect to={from.x-(double)(rand()%400),from.y-(double)(rand()%300),1200,900};
        if(to.x+to.width<from.x+from.width) to.x=from.x+from.width-to.width;
        if(to.y+to.height<from.y+from.height) to.y=from.y+from.height-to.height;
        HWMPlaneRect bodies[N]; HWMPlanePoint out[N];
        // A rough grid with jitter, as windows end up after use.
        for(int i=0;i<N;i++) bodies[i]=(HWMPlaneRect){(double)(i%6)*700-1200+(double)(rand()%120),(double)(i/6*650)-600+(double)(rand()%100),
                                                    300+(double)(rand()%300),250+(double)(rand()%300)};
        assert(hwm_plane_push(from,to,bodies,N,12,out));
        for(int i=0;i<N;i++) {
            HWMPlaneRect r=moved(bodies[i],out[i]);
            assert(!hwm_plane_push_touching(r,to,12));
            for(int j=0;j<i;j++)
                if(!overlap(bodies[i],bodies[j])) assert(!overlap(r,moved(bodies[j],out[j])));
        }
    }
}

/* Filling the screen: at 100% the window fills the screen in view, moved
 * only enough to hold the whole window; zoomed out it keeps its row and
 * grows toward open space. */
static void test_fill_block(void)
{
    HWMPlaneRect block;
    HWMPlaneRect view={1000,500,1200,900};
    assert(hwm_plane_fill_block((HWMPlaneRect){1300,600,500,400},view,1,NULL,0,12,&block));
    assert(near(block.x,1000) && near(block.y,500) && near(block.width,1200) && near(block.height,900));
    // Partly off the right of the screen: the screen slides just far enough.
    assert(hwm_plane_fill_block((HWMPlaneRect){1900,600,500,400},view,1,NULL,0,12,&block));
    assert(near(block.x,1200) && near(block.y,500));
    // Off screen entirely: the nearest screen that holds it.
    assert(hwm_plane_fill_block((HWMPlaneRect){-2000,-1000,500,400},view,1,NULL,0,12,&block));
    assert(near(block.x,-2000) && near(block.y,-1000));
    // Larger than the screen: the screen within it nearest the view.
    assert(hwm_plane_fill_block((HWMPlaneRect){0,0,3000,2000},view,1,NULL,0,12,&block));
    assert(near(block.x,1000) && near(block.y,500));
    // Zoomed out, alone: centred along its row, top kept.
    HWMPlaneRect wide={0,0,4800,3600};
    assert(hwm_plane_fill_block((HWMPlaneRect){1000,300,600,400},wide,.25,NULL,0,12,&block));
    assert(near(block.x,700) && near(block.y,300) && near(block.width,1200) && near(block.height,900));
    // With a neighbour docked on its right, it grows left instead.
    HWMPlaneRect right={1612,300,600,400};
    assert(hwm_plane_fill_block((HWMPlaneRect){1000,300,600,400},wide,.25,&right,1,12,&block));
    assert(near(block.x,400) && near(block.y,300));
    assert(!hwm_plane_fill_block((HWMPlaneRect){0,0,0,0},view,1,NULL,0,12,&block));
    assert(!hwm_plane_fill_block((HWMPlaneRect){0,0,10,10},view,0,NULL,0,12,&block));
}

int main(void)
{
    test_a_row_is_shoved_along();
    test_each_window_leaves_by_the_face_that_meets_it();
    test_a_block_that_appears_pushes_the_shortest_way_out();
    test_stacks_move_together_and_other_rows_stay();
    test_nothing_clear_moves();
    test_random_scenes();
    test_fill_block();
    puts("plane_push_test: OK");
    return 0;
}
