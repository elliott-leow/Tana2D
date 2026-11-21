#define main strip_runtime_harness_main
#include "strip_runtime_test.m"
#undef main

/* The fixture's usable screen is 1200 x 900 at (12, 51) with a 12-point gap:
 * halves are 594 wide at x and x+606, thirds 392 wide at x, x+404, x+808. */
static const CGPoint grab={150,10}; // Where the title bar is held.
static struct window *begin_drag(struct window *w)
{
    hwm_drag_committed=true; hwm_drag_window=w->id;
    hwm_drag_world_origin=hwm_drag_world_start=CGPointMake(w->strip_world_x,w->strip_world_y);
    hwm_drag_camera_x=view.strip_offset; hwm_drag_camera_y=test_camera_y; hwm_drag_scale=hwm_plane_scale;
    hwm_drag_pointer_origin=CGPointMake(12+(w->strip_world_x+grab.x-view.strip_offset)*hwm_plane_scale,
                                        51+(w->strip_world_y+grab.y-test_camera_y)*hwm_plane_scale);
    hwm_tile_reset();
    return w;
}
static void place(struct window *w,double x,double y,double width,double height)
{
    w->strip_initialized=true; w->strip_world_x=x; w->strip_world_y=y; w->strip_width=width; w->strip_height=height;
}
/* windows[0] (300 x 250 at 0,200) is held; windows[1] is a lone target at 400,200. */
static struct window *tile_scene(double scale)
{
    reset(); hwm_plane_scale=scale; application.name="App";
    for(int i=0;i<4;i++) place(&windows[i],10000+i*1000,10000,300,250);
    place(&windows[0],0,200,300,250);
    place(&windows[1],400,200,300,250);
    return begin_drag(&windows[0]);
}
/* windows[0] and windows[1] already share the screen at (0, 0). */
static void pair_scene(void)
{
    reset(); application.name="App";
    for(int i=0;i<4;i++) place(&windows[i],10000+i*1000,10000,300,250);
    place(&windows[0],0,0,594,900);
    place(&windows[1],606,0,594,900);
}
static CGPoint held_at; // The raw origin the pointer last asked for.
/* The pointer at world point (x, y), one frame later. */
static void point_at(struct window *w,double x,double y)
{
    clock_now+=1.0/120; held_at=CGPointMake(x-grab.x,y-grab.y);
    assert(hwm_drag_submit_plane(&view,w,held_at));
}
/* A still pointer: every frame resamples it, as hwm_drag_autoscroll does. */
static void hold(struct window *w,double seconds)
{
    for(int i=0;i<(int)lround(seconds*120);i++) {
        clock_now+=1.0/120;
        hwm_drag_preview_update_at(&view,w,held_at);
        if(hwm_snap_easing) hwm_drag_submit_plane(&view,w,held_at);
    }
}
/* A quick approach that stops at (x, y). */
static void arrive(struct window *w,double from_x,double from_y,double x,double y)
{
    for(int i=1;i<=8;i++) point_at(w,from_x+(x-from_x)*i/8,from_y+(y-from_y)*i/8);
}
static bool near_rect(struct window *w,double x,double y,double width,double height)
{
    return fabs(w->strip_world_x-x)<.01 && fabs(w->strip_world_y-y)<.01 &&
           fabs(w->strip_width-width)<.01 && fabs(w->strip_height-height)<.01;
}

static void test_pause_over_a_half_offers_and_release_tiles(void)
{
    for(int i=0;i<3;i++) {
        double scale=(double[]){.25,.5,1}[i];
        struct window *w=tile_scene(scale);
        arrive(w,150,210,625,300); // The right half of windows[1].
        assert(!hwm_tile_offer.armed);
        hold(w,.08); assert(!hwm_tile_offer.armed && !test_preview_visible);
        int ticks=test_haptic_engages;
        hold(w,.14); assert(hwm_tile_offer.armed && test_preview_visible);
        assert(test_haptic_engages==ticks+1);
        HWMPlaneTilePlan plan=hwm_tile_offer.plan;
        assert(plan.count==2 && plan.moving==1 && plan.ids[0]==2 && plan.ids[1]==1);
        // At 100% the pair fills the screen in view; zoomed out it forms around the target.
        HWMPlaneRect block=scale==1 ? (HWMPlaneRect){0,0,1200,900} : (HWMPlaneRect){-50,200,1200,900};
        assert(plan.block.x==block.x && plan.block.y==block.y && plan.block.width==1200 && plan.block.height==900);
        assert(test_preview_slot_count==2 && test_preview_moving==1 && !strcmp(test_preview_labels[1],"App"));
        assert(fabs(test_preview_slots[1].size.width-round(594*scale))<1);
        for(int j=0;j<30;j++) hold(w,1.0/120);
        assert(test_haptic_engages==ticks+1); // Holding stays silent.
        // An offer moves nothing, and no docking magnet pulls the held window off the pointer.
        assert(w->strip_world_x==475 && w->strip_world_y==290 && windows[1].strip_world_x==400);
        hwm_drag_release(&view,w);
        assert(near_rect(w,block.x+606,block.y,594,900));
        assert(near_rect(&windows[1],block.x,block.y,594,900));
        assert(tile_raise_count==2 && hwm_tile_split.active);
        assert(!hwm_tile_offer.armed && !hwm_drag_window);
        assert(hwm_plane_scale==scale); // Zoom never changes.
    }
}
static void test_left_half_puts_the_held_window_on_the_left(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,470,300); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==0 && hwm_tile_offer.plan.ids[1]==2);
    hwm_drag_release(&view,w);
    assert(near_rect(w,0,0,594,900) && near_rect(&windows[1],606,0,594,900));
}
static void test_side_follows_the_pointer_with_hysteresis_and_no_second_pause(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1);
    int ticks=test_haptic_engages;
    point_at(w,560,300); assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1); // Just past the middle: held.
    point_at(w,520,300); assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==0); // Clearly left: at once.
    assert(test_haptic_engages==ticks+1);
    point_at(w,560,300); assert(hwm_tile_offer.plan.moving==0);
    // Crossing quickly back to the far side keeps the offer; only the side changes.
    for(int i=1;i<=4;i++) point_at(w,560+i*30,300);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1);
    hwm_drag_release(&view,w);
    assert(near_rect(w,606,0,594,900));
}
static void test_passing_over_a_window_never_offers(void)
{
    struct window *w=tile_scene(1);
    test_preview_slot_count=0;
    // Docking seams may show as it slides past an edge; a split never does.
    for(int i=0;i<60;i++) { point_at(w,300+i*12.5,300); assert(!hwm_tile_offer.armed && !test_preview_slot_count); }
    hwm_drag_release(&view,w);
    assert(w->strip_width==300 && w->strip_height==250 && near_rect(&windows[1],400,200,300,250) && !hwm_tile_split.active);
}
static void test_leaving_the_target_withdraws_and_drops_freely(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); assert(hwm_tile_offer.armed);
    point_at(w,705,300); assert(hwm_tile_offer.armed); // Within the edge's grace.
    point_at(w,760,300); assert(!hwm_tile_offer.armed && !test_preview_visible);
    hwm_drag_release(&view,w);
    assert(near_rect(w,610,290,300,250) && near_rect(&windows[1],400,200,300,250));
    assert(!hwm_tile_split.active);
}
static void test_command_and_escape_decline(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); assert(hwm_tile_offer.armed);
    hwm_snap_free=true; hold(w,1.0/120); assert(!hwm_tile_offer.armed && !test_preview_visible);
    hold(w,.5); assert(!hwm_tile_offer.armed);
    // Letting go of Command offers again after a fresh pause.
    hwm_snap_free=false; hold(w,.05); assert(!hwm_tile_offer.armed);
    hold(w,.2); assert(hwm_tile_offer.armed);
    hwm_drag_decline_docking(); hold(w,.5); assert(!hwm_tile_offer.armed);
    hwm_drag_release(&view,w);
    assert(near_rect(w,475,290,300,250) && !hwm_tile_split.active);
}
static void test_a_window_already_under_the_pointer_needs_travel(void)
{
    struct window *w=tile_scene(1);
    place(w,300,200,300,250); begin_drag(w); // Its title bar starts over windows[1].
    point_at(w,470,212); hold(w,1); assert(!hwm_tile_offer.armed);
    arrive(w,470,212,520,215); hold(w,.25); assert(hwm_tile_offer.armed);
    hwm_drag_force_finalize(&view,false);
    assert(!hwm_tile_offer.armed && !hwm_tile_split.active);
}
static void test_release_freezes_what_was_offered(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300);
    atomic_store(&hwm_drag_release_pending,true); hold(w,1);
    assert(!hwm_tile_offer.armed); // Release cannot complete an unmade offer.
    hwm_drag_release(&view,w);
    assert(near_rect(w,475,290,300,250) && near_rect(&windows[1],400,200,300,250));
    w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); assert(hwm_tile_offer.armed);
    HWMPlaneTilePlan plan=hwm_tile_offer.plan;
    atomic_store(&hwm_drag_release_pending,true);
    point_at(w,470,300); point_at(w,900,300); // Late frames after the button went up.
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==plan.moving);
    hwm_drag_release(&view,w);
    assert(near_rect(w,606,0,594,900) && near_rect(&windows[1],0,0,594,900));
}
static void test_a_target_that_closes_is_never_tiled(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); assert(hwm_tile_offer.armed);
    windows[1].strip_close_pending=true;
    hwm_drag_release(&view,w);
    assert(near_rect(w,475,290,300,250) && !hwm_tile_split.active && tile_raise_count==0);
}
static void test_refused_size_puts_everything_back(void)
{
    struct window *w=tile_scene(1);
    place(&windows[2],1000,100,300,250); // Under the new block: moves aside.
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    assert(hwm_tile_split.active && near_rect(w,606,0,594,900));
    assert(!(windows[2].strip_world_x<1200 && windows[2].strip_world_x+300>0 && windows[2].strip_world_y<900 && windows[2].strip_world_y+250>0));
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); // The held app refuses half width.
    resize_busy=true; clock_now+=1;
    assert(hwm_tile_split_tick(&view,clock_now) && hwm_tile_split.active); // Never race an unfinished resize.
    resize_busy=false;
    assert(hwm_tile_split_tick(&view,clock_now) && !hwm_tile_split.active);
    assert(near_rect(w,0,200,300,250)); // Back where the drag began.
    assert(near_rect(&windows[1],400,200,300,250) && near_rect(&windows[2],1000,100,300,250));
    // Accepted sizes (a terminal may keep whole cells) keep the split.
    w=tile_scene(1); arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    actual[0].size=CGSizeMake(590,896); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now) && near_rect(w,606,0,594,900));
    // A new placement owns the geometry.
    w=tile_scene(1); arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    w->strip_world_x+=50; clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now) && w->strip_world_x==656);
}
static void test_split_groups_are_recognised_from_geometry(void)
{
    pair_scene();
    HWMPlaneSplit split;
    assert(hwm_plane_split_of(&view,&windows[1],&split) && split.count==2);
    HWMPlaneRect r=hwm_plane_frame_rect(&view,&windows[0]);
    assert(r.x==0 && r.y==0 && r.width==1200 && r.height==900);
    r=hwm_plane_frame_rect(&view,&windows[2]);
    assert(r.x==12000 && r.width==300); // A lone window frames itself.
    windows[1].strip_width=588; windows[1].strip_height=884; // Whole terminal cells.
    assert(hwm_plane_split_of(&view,&windows[0],&split));
    windows[1].strip_world_x=640; // Moved away: no longer a group.
    assert(!hwm_plane_split_of(&view,&windows[0],&split));
    windows[1].strip_world_x=606; application.is_hidden=true;
    assert(!hwm_plane_split_of(&view,&windows[0],&split));
    application.is_hidden=false;
}
static void test_showing_a_member_at_100_percent_frames_its_group(void)
{
    pair_scene();
    hwm_plane_scale=.5; view.strip_offset=-300; test_camera_y=-100;
    hwm_plane_choose_window(&view,&windows[1]);
    assert(hwm_plane_scale==1 && view.strip_offset==0 && test_camera_y==0);
    place(&windows[2],2000,200,300,250); hwm_plane_scale=.5;
    hwm_plane_choose_window(&view,&windows[2]);
    assert(view.strip_offset==1550 && test_camera_y==-125);
    // A pan that ends near a group's framing finishes on it, not on a column.
    pair_scene(); view.strip_offset=-60; test_camera_y=0;
    assert(hwm_plane_pan_release(&view,(HWMPlaneCamera){-400,0,1},(HWMPlanePoint){0,0}));
    assert(view.strip_offset==0 && test_camera_y==0);
}
static void test_a_third_window_joins_as_a_column(void)
{
    pair_scene();
    place(&windows[2],2000,200,300,250);
    struct window *w=begin_drag(&windows[2]);
    arrive(w,2150,210,706,400); hold(w,.25); // The left half of windows[1].
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.count==3 && hwm_tile_offer.plan.moving==1);
    assert(hwm_tile_offer.plan.ids[0]==1 && hwm_tile_offer.plan.ids[2]==2);
    point_at(w,200,400); // Over windows[0]'s left half: first column, at once.
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==0);
    point_at(w,706,400); assert(hwm_tile_offer.plan.moving==1);
    hwm_drag_release(&view,w);
    assert(near_rect(&windows[0],0,0,392,900) && near_rect(w,404,0,392,900) && near_rect(&windows[1],808,0,392,900));
    HWMPlaneSplit split;
    assert(hwm_plane_split_of(&view,&windows[1],&split) && split.count==3);
    assert(tile_raise_count==3);
    // A fourth column would be narrower than any app can be useful at.
    place(&windows[3],3000,200,300,250);
    w=begin_drag(&windows[3]);
    arrive(w,3150,210,600,400); hold(w,.5);
    assert(!hwm_tile_offer.armed && !strcmp(hwm_tile_reason,"columns-too-narrow"));
    hwm_drag_force_finalize(&view,false);
}
static void test_dragging_a_member_over_its_partner_swaps_them(void)
{
    pair_scene();
    struct window *w=begin_drag(&windows[0]);
    arrive(w,150,10,1000,400); hold(w,.25); // windows[1]'s right half.
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.count==2 && hwm_tile_offer.plan.moving==1);
    assert(hwm_tile_offer.plan.ids[0]==2);
    hwm_drag_release(&view,w);
    assert(near_rect(&windows[1],0,0,594,900) && near_rect(w,606,0,594,900));
    // Brought back close to its place in its own column it returns there.
    pair_scene();
    w=begin_drag(&windows[0]);
    arrive(w,150,10,600,300); arrive(w,600,300,180,40); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==0);
    hwm_drag_release(&view,w);
    assert(near_rect(w,0,0,594,900) && near_rect(&windows[1],606,0,594,900));
    /* Put down anywhere else over its own column it is placed freely: the
     * pair fills the screen at 100%, so otherwise it could never be put
     * down elsewhere on screen. */
    pair_scene();
    w=begin_drag(&windows[0]);
    arrive(w,150,10,600,300); arrive(w,600,300,200,300); hold(w,.25);
    assert(!hwm_tile_offer.armed && !strcmp(hwm_tile_reason,"free"));
    hwm_drag_release(&view,w);
    assert(fabs(w->strip_world_x-50)<1 && fabs(w->strip_world_y-290)<1 && near_rect(&windows[1],606,0,594,900));
}
static void test_fixed_size_windows_are_not_offered(void)
{
    // window_check_flag in this fixture reports every window resizable;
    // the planner itself refuses columns narrower than the minimum.
    HWMPlaneTilePlan plan;
    assert(!hwm_plane_split_plan((HWMPlaneRect){0,0,700,900},2,0,12,&plan));
    assert(hwm_plane_split_plan((HWMPlaneRect){0,0,1200,900},2,1,12,&plan) && plan.slots[1].x==606);
}
int main(void)
{
    test_pause_over_a_half_offers_and_release_tiles();
    test_left_half_puts_the_held_window_on_the_left();
    test_side_follows_the_pointer_with_hysteresis_and_no_second_pause();
    test_passing_over_a_window_never_offers();
    test_leaving_the_target_withdraws_and_drops_freely();
    test_command_and_escape_decline();
    test_a_window_already_under_the_pointer_needs_travel();
    test_release_freezes_what_was_offered();
    test_a_target_that_closes_is_never_tiled();
    test_refused_size_puts_everything_back();
    test_split_groups_are_recognised_from_geometry();
    test_showing_a_member_at_100_percent_frames_its_group();
    test_a_third_window_joins_as_a_column();
    test_dragging_a_member_over_its_partner_swaps_them();
    test_fixed_size_windows_are_not_offered();
    puts("pointer-aimed tiling, split groups, framing, make-room and rollback tests passed");
    return 0;
}
