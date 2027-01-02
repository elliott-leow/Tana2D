#include <stdlib.h>
#include <stdbool.h>
static bool test_fail_next_calloc;
static void *tile_test_calloc(size_t count,size_t size)
{
    if(test_fail_next_calloc) { test_fail_next_calloc=false; return NULL; }
    return calloc(count,size);
}
#define calloc tile_test_calloc
#define main strip_runtime_harness_main
#include "strip_runtime_test.m"
#undef main
#undef calloc
#include "../src/plane_tile_screen.m"
#include <time.h>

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
    windows[1].strip_full_width=true;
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
    assert(windows[1].strip_full_width);
    // Accepted sizes (a terminal may keep whole cells) keep the split.
    w=tile_scene(1); arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    actual[0].size=CGSizeMake(590,896); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now) && near_rect(w,606,0,594,900));
    // A new placement owns the geometry.
    w=tile_scene(1); arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    w->strip_world_x+=50; clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now) && w->strip_world_x==656);
}
static void test_renderer_adoption_precedes_split_tick(void)
{
    struct window *w=tile_scene(.5);
    place(&windows[2],1000,100,300,250);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    assert(hwm_tile_split.active);
    clock_now+=1;
    w->strip_start=clock_now-1;
    w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height;
    w->strip_last_frame.size=CGSizeMake(594,900);
    w->strip_size_pending=true; w->strip_size_confirmed=true; w->strip_size_sent_at=clock_now-1;
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900);
    hwm_render(&view,clock_now); /* Production frame order: render before split tick. */
    assert(hwm_tile_split_tick(&view,clock_now));
    assert(!hwm_tile_split.active && near_rect(w,0,200,300,250));
    assert(near_rect(&windows[1],400,200,300,250) && near_rect(&windows[2],1000,100,300,250));

    w=tile_scene(.5);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    clock_now+=1;
    w->strip_start=clock_now-1;
    w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height;
    w->strip_last_frame.size=CGSizeMake(594,900);
    w->strip_size_pending=true; w->strip_size_confirmed=true; w->strip_size_sent_at=clock_now-1;
    actual[0].size=CGSizeMake(590,896); actual[1].size=CGSizeMake(594,900);
    hwm_render(&view,clock_now);
    assert(!hwm_tile_split_tick(&view,clock_now));
    assert(!hwm_tile_split.active && w->strip_width==590 && w->strip_height==896);
}

static void test_refusal_respects_new_neighbor_placement(void)
{
    struct window *w=tile_scene(1);
    place(&windows[2],1000,100,300,250);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    assert(hwm_tile_split.active && windows[2].strip_world_x!=1000);
    place(&windows[2],2500,-400,450,350); /* User moved and resized the pushed neighbor. */
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(hwm_tile_split_tick(&view,clock_now));
    assert(near_rect(&windows[2],2500,-400,450,350));
    assert(near_rect(w,0,200,300,250));

    w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    w->strip_width=650; /* A new resize owns the split member. */
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now));
    assert(w->strip_width==650 && windows[1].strip_width==594);

    w=tile_scene(1);
    place(&windows[2],1000,100,300,250);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    HWMPlaneRect assigned=hwm_tile_world_rect(&windows[2]);
    struct application replacement=application; replacement.pid=application.pid+1;
    windows[2].application=&replacement; /* Window ID reused by another app. */
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(hwm_tile_split_tick(&view,clock_now));
    assert(hwm_tile_rect_matches(hwm_tile_world_rect(&windows[2]),assigned));

    w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    replacement=application; replacement.pid=application.pid+1;
    windows[1].application=&replacement; /* Reused split member ID. */
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(!hwm_tile_split_tick(&view,clock_now));
    assert(w->strip_width==594 && windows[1].strip_width==594);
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
    struct application middle=application,right=application;
    middle.name="Notes"; right.name="Café";
    windows[2].application=&middle; windows[1].application=&right;
    struct window *w=begin_drag(&windows[2]);
    arrive(w,2150,210,706,400); hold(w,.25); // The left half of windows[1].
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.count==3 && hwm_tile_offer.plan.moving==1);
    assert(hwm_tile_offer.plan.ids[0]==1 && hwm_tile_offer.plan.ids[2]==2);
    assert(!strcmp(test_preview_labels[1],"Notes") && !strcmp(test_preview_labels[2],"Café"));
    assert(test_preview_ahead_moving==2 && !strcmp(test_preview_ahead_labels[2],"Notes") &&
           !strcmp(test_preview_ahead_labels[1],"Café"));
    point_at(w,500,400);
    assert(test_preview_ahead_moving==0 && !strcmp(test_preview_ahead_labels[0],"Notes") &&
           !strcmp(test_preview_ahead_labels[1],"App") && !strcmp(test_preview_ahead_labels[2],"Café"));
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
/* The other side is handed to the preview ahead of time, so choosing it
 * swaps surfaces instead of painting a screen-sized one. */
static void test_the_other_side_is_painted_ahead(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1);
    assert(test_preview_ahead_count==2 && test_preview_ahead_moving==0);
    for(int k=0;k<2;k++) assert(CGRectEqualToRect(test_preview_ahead_slots[k],test_preview_slots[k]));
    point_at(w,520,300);
    assert(hwm_tile_offer.plan.moving==0 && test_preview_ahead_count==2 && test_preview_ahead_moving==1);
    hwm_drag_force_finalize(&view,false);
}
/* Zoomed out, a camera resting between points (an edge pan) moves the
 * proposal but never changes what is drawn: columns and gaps keep their
 * sizes, so the screen-sized preview is not painted again. */
static void test_preview_columns_hold_still_while_the_camera_drifts(void)
{
    struct window *w=tile_scene(.25);
    arrive(w,150,210,625,300); hold(w,.25); assert(hwm_tile_offer.armed);
    CGRect first[2]={test_preview_slots[0],test_preview_slots[1]};
    for(int i=1;i<=24;i++) {
        view.strip_offset+=.37; test_camera_y+=.23;
        hold(w,1.0/120); assert(hwm_tile_offer.armed);
        for(int k=0;k<2;k++) {
            assert(CGSizeEqualToSize(test_preview_slots[k].size,first[k].size));
            assert(test_preview_slots[k].origin.x-test_preview_slots[0].origin.x==first[k].origin.x-first[0].origin.x);
            assert(test_preview_slots[k].origin.y-test_preview_slots[0].origin.y==first[k].origin.y-first[0].origin.y);
        }
    }
    hwm_drag_force_finalize(&view,false);
}
/* A covered window is pushed, not lifted: the group grows out of the target,
 * whose right edge meets it, so it goes right until a gap clear, and shoves
 * the tall neighbour beside it along by just as much, keeping their gap. */
static void test_covered_windows_are_pushed_aside(void)
{
    struct window *w=tile_scene(1);
    place(&windows[2],1000,100,300,250);
    place(&windows[3],1312,0,300,900);
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.effect_count==2 && test_preview_slot_count==4);
    for(size_t i=0;i<2;i++) {
        HWMPlaneRect r=hwm_tile_offer.effects[i].after;
        assert(fabs(test_preview_slots[i+2].origin.x-(12+r.x))<1);
        assert(fabs(test_preview_slots[i+2].origin.y-(51+r.y))<1);
    }
    hwm_drag_release(&view,w);
    assert(near_rect(w,606,0,594,900) && near_rect(&windows[1],0,0,594,900));
    assert(near_rect(&windows[2],1212,100,300,250));
    assert(near_rect(&windows[3],1524,0,300,900));
    // Undone by a refusal like everything else.
    actual[0].size=CGSizeMake(800,900); actual[1].size=CGSizeMake(594,900); clock_now+=1;
    assert(hwm_tile_split_tick(&view,clock_now));
    assert(near_rect(&windows[2],1000,100,300,250) && near_rect(&windows[3],1312,0,300,900));
}
static void test_changed_neighbor_rejects_stale_preview(void)
{
    struct window *w=tile_scene(1);
    place(&windows[2],1000,100,300,250);
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.effect_count==1);
    windows[2].strip_world_x+=30;
    assert(!hwm_tile_commit(&view,w));
    assert(!strcmp(hwm_tile_reason,"preview-changed"));
    assert(windows[2].strip_world_x==1030);
}
static void test_changed_target_rejects_stale_preview(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.armed);
    windows[1].strip_world_x=2000; /* Moved after the last preview frame. */
    assert(!hwm_tile_commit(&view,w));
    assert(windows[1].strip_world_x==2000 && !hwm_tile_split.active);
    w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    windows[1].strip_width+=40;
    assert(!hwm_tile_commit(&view,w));
    w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    struct application replacement=application; replacement.pid=application.pid+1;
    windows[1].application=&replacement;
    assert(!hwm_tile_commit(&view,w));
}

/* Fit to screen beside a split group pushes the group as one block: both
 * columns move together and it is still a group, filling a screen. */
static void test_fit_to_screen_pushes_a_group_as_one(void)
{
    reset(); application.name="App";
    place(&windows[0],-900,0,500,900);
    place(&windows[1],0,0,594,900);
    place(&windows[2],606,0,594,900);
    place(&windows[3],10000,10000,300,250);
    view.strip_offset=-900; test_camera_y=0;
    hwm_plane_maximize(&view);
    assert(near_rect(&windows[0],-900,0,1200,900) && view.strip_offset==-900);
    assert(near_rect(&windows[1],312,0,594,900) && near_rect(&windows[2],918,0,594,900));
    HWMPlaneSplit split;
    assert(hwm_plane_split_of(&view,&windows[1],&split) && split.count==2 && split.block.x==312);
    assert(near_rect(&windows[3],10000,10000,300,250));
}
/* Zoomed out, a pair beside an open stretch of plane forms over that stretch
 * rather than over the neighbour on the other side. */
static void test_a_zoomed_out_pair_forms_where_it_covers_least(void)
{
    struct window *w=tile_scene(.5);
    place(&windows[2],88,200,300,250); // Docked on the target's left.
    arrive(w,150,210,625,300); hold(w,.25);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.block.x==400 && hwm_tile_offer.plan.block.y==200);
    hwm_drag_release(&view,w);
    assert(near_rect(&windows[1],400,200,594,900) && near_rect(w,1006,200,594,900));
    assert(near_rect(&windows[2],88,200,300,250)); // Never had to move.
}
static void test_drag_frame_samples_intent_once(void)
{
    struct window *w=tile_scene(1);
    hwm_drag_pointer_generation=0;
    hwm_drag_point=CGPointMake(12+625,51+300);
    hwm_drag_move=hwm_drag_world_at(&view,hwm_drag_point);
    hwm_drag_move_pending=true;
    clock_now+=1.0/120;
    hwm_drag_autoscroll(&view,clock_now);
    assert(hwm_tile_offer.intent.count==1 && hwm_tile_offer.intent.target==2);
    assert(w->strip_world_x==475 && w->strip_world_y==290);
}

static void test_projected_native_pause_offers_without_more_motion(void)
{
    struct window *w=tile_scene(1);
    hwm_drag_native=hwm_drag_native_moved=hwm_drag_native_projected=true;
    hwm_drag_pointer_generation=0;
    w->frame=actual[0];
    w->strip_last_frame.size=actual[0].size=CGSizeMake(300,250);
    projected[0]=CGRectMake(12,251,300,250);
    arrive(w,150,210,625,300);
    int calls=plane_transform_calls[0];
    for(int i=0;i<30;i++) {
        clock_now+=1.0/120;
        hwm_drag_autoscroll(&view,clock_now);
    }
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1);
    assert(plane_transform_calls[0]==calls);
    hwm_drag_native=hwm_drag_native_moved=hwm_drag_native_projected=false;
}
static void test_tile_screen_collects_visible_members_once(void)
{
    reset();
    place(&windows[0],700,0,300,250);
    place(&windows[1],-260,0,300,250); // Focused, only a sliver visible.
    place(&windows[2],100,0,300,250);
    place(&windows[3],300,0,300,250);
    hidden_tab=windows[3].id;
    g_window_manager.focused_window_id=windows[1].id;
    hwm_plane_tile_screen(&view);
    assert(hwm_tile_split.active && hwm_tile_split.plan.count==3);
    assert(hwm_tile_split.plan.moving==0 && tile_raise_count==3);
    assert(near_rect(&windows[1],0,0,392,900) && near_rect(&windows[2],404,0,392,900));
    assert(near_rect(&windows[0],808,0,392,900) && near_rect(&windows[3],300,0,300,250));
    g_window_manager.focused_window_id=0;
}
/* CPU only, using the same deterministic window and input boundaries as
 * the regressions. The drag point oscillates within the magnet's reach. */
static void benchmark_interactions(void)
{
    const int frames=50000;
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25);
    clock_t start=clock();
    for(int i=0;i<frames;i++) @autoreleasepool {
        clock_now+=1.0/120;
        hwm_drag_preview_update_at(&view,w,CGPointMake(475+i%10,290));
        assert(hwm_tile_offer.armed && test_preview_moving==1 && test_preview_ahead_moving==0);
    }
    printf("tile preview: %d frames in %.3f ms\n",frames,1000.*(clock()-start)/CLOCKS_PER_SEC);
    w=tile_scene(1);
    hwm_drag_pointer_generation=0;
    start=clock();
    for(int i=0;i<frames;i++) {
        clock_now+=1.0/120;
        hwm_drag_move=CGPointMake(84+i%3,200);
        hwm_drag_point=CGPointMake(12+grab.x+hwm_drag_move.x,51+grab.y+200);
        hwm_drag_move_pending=true;
        hwm_drag_autoscroll(&view,clock_now);
        assert(hwm_snap_neighbor==2 && hwm_snap_point.x==88);
    }
    printf("held snap: %d frames in %.3f ms\n",frames,1000.*(clock()-start)/CLOCKS_PER_SEC);
}
static void test_verified_split_skips_recheck(void)
{
    struct window *w=tile_scene(1);
    arrive(w,150,210,625,300); hold(w,.25); hwm_drag_release(&view,w);
    assert(hwm_tile_split.active);
    int reads=bounds_reads;
    clock_now+=.1;
    for(int i=0;i<2;i++) {
        windows[i].frame.size=CGSizeMake(594,900);
        windows[i].strip_native_verified_at=clock_now;
        windows[i].strip_native_verified_epoch=atomic_load(&hwm_zoom_epoch);
        windows[i].strip_transform_dirty=windows[i].strip_plane_scaled=windows[i].strip_size_pending=false;
    }
    windows[1].strip_native_verified_epoch--;
    assert(hwm_tile_split_tick(&view,clock_now) && hwm_tile_split.active);
    windows[1].strip_native_verified_epoch++;
    windows[1].frame.size.width=800;
    assert(hwm_tile_split_tick(&view,clock_now) && hwm_tile_split.active);
    windows[1].frame.size.width=594;
    assert(!hwm_tile_split_tick(&view,clock_now) && !hwm_tile_split.active && bounds_reads==reads);
}
static void test_coalesced_drag_and_native_tile(void)
{
    struct window *w=tile_scene(1);
    int prepared=test_prepared,shown=test_shown;
    point_at(w,625,300); hold(w,.1);
    assert(test_prepared==prepared+1 && !test_preview_visible && !hwm_tile_offer.armed);
    hold(w,.13);
    assert(test_shown==shown+1);
    assert(hwm_tile_offer.armed && hwm_tile_offer.plan.moving==1);
    hwm_drag_native=hwm_drag_native_moved=true;
    hwm_drag_native_unscaled=false;
    atomic_store(&hwm_drag_release_pending,true);
    hwm_drag_release(&view,w);
    assert(!hwm_drag_native_finishing && !hwm_drag_window && hwm_tile_split.active);
    assert(near_rect(w,606,0,594,900));
    w=tile_scene(.5);
    point_at(w,625,300); hold(w,.23); assert(hwm_tile_offer.armed);
    double first=hwm_tile_offer.plan.block.x;
    place(&windows[2],88,200,300,250); hold(w,.02);
    assert(first!=hwm_tile_offer.plan.block.x && hwm_tile_offer.plan.block.x==400);
    hwm_drag_force_finalize(&view,false);
    pair_scene(); nodes[1].window_list[0]=1;
    hwm_plane_tile_screen(&view);
    assert(!hwm_tile_split.active && !tile_raise_count);
}

/* A window pushed beyond the laptop edge can still have its grab point
 * over another window. The shorter split dwell must not steal the pan. */
static void test_edge_hold_over_target(void)
{
    struct window *w=tile_scene(1);
    place(&windows[1],800,200,400,400);
    arrive(w,150,210,1120,300);
    hwm_drag_point=CGPointMake(12+1120,51+300);
    hwm_drag_move=held_at;
    for(int i=0;i<48;i++) {
        clock_now+=1.0/120;
        hwm_drag_autoscroll(&view,clock_now);
        assert(!hwm_tile_offer.armed);
    }
    assert(view.strip_offset>10);
    // Backing off inside the target restores normal tiling after a fresh pause.
    hwm_drag_point.x-=25; hwm_drag_move_pending=true;
    g_mouse_state.window=w; g_mouse_state.current_action=MOUSE_MODE_MOVE;
    double stopped=view.strip_offset;
    for(int i=0;i<36;i++) {
        clock_now+=1.0/120;
        hwm_drag_autoscroll(&view,clock_now);
        if(i<10) assert(!hwm_tile_offer.armed);
    }
    assert(view.strip_offset==stopped && hwm_tile_offer.armed);
}

static void test_tile_screen_capacity_is_atomic(void)
{
    assert(HWM_TILE_RESTORE_MAX==3);
    reset();
    place(&windows[0],0,0,300,250);
    place(&windows[1],400,0,300,250);
    place(&windows[2],1190,0,300,250);
    place(&windows[3],1502,0,300,250);
    uint32_t skip[2]={windows[0].id,windows[1].id};
    HWMTileEffect effects[HWM_TILE_EFFECT_MAX];
    assert(hwm_plane_push_calculate(&view,(HWMPlaneRect){0,0,700,250},(HWMPlaneRect){0,0,1200,900},
                                    skip,2,NULL,effects,true)==2);
    hwm_plane_tile_screen(&view);
    assert(!hwm_tile_split.active && tile_raise_count==0);
    assert(near_rect(&windows[0],0,0,300,250));
    assert(near_rect(&windows[1],400,0,300,250));
    assert(near_rect(&windows[2],1190,0,300,250));
    assert(near_rect(&windows[3],1502,0,300,250));
    reset();
    place(&windows[0],0,0,300,250);
    place(&windows[1],400,0,300,250);
    place(&windows[2],10000,10000,300,250);
    place(&windows[3],12000,10000,300,250);
    test_fail_next_calloc=true;
    hwm_plane_tile_screen(&view);
    assert(!test_fail_next_calloc && !hwm_tile_split.active && tile_raise_count==0);
    assert(near_rect(&windows[0],0,0,300,250) && near_rect(&windows[1],400,0,300,250));
}
int main(int argc,char **argv)
{
    if(argc==2 && !strcmp(argv[1],"--capacity")) { test_tile_screen_capacity_is_atomic(); return 0; }
    if(argc==2 && !strcmp(argv[1],"--bench")) { benchmark_interactions(); return 0; }
    test_edge_hold_over_target();
    test_verified_split_skips_recheck();
    test_coalesced_drag_and_native_tile();
    test_tile_screen_collects_visible_members_once();
    test_drag_frame_samples_intent_once();
    test_projected_native_pause_offers_without_more_motion();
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
    test_refusal_respects_new_neighbor_placement();
    test_renderer_adoption_precedes_split_tick();
    test_split_groups_are_recognised_from_geometry();
    test_showing_a_member_at_100_percent_frames_its_group();
    test_a_third_window_joins_as_a_column();
    test_dragging_a_member_over_its_partner_swaps_them();
    test_fixed_size_windows_are_not_offered();
    test_the_other_side_is_painted_ahead();
    test_preview_columns_hold_still_while_the_camera_drifts();
    test_covered_windows_are_pushed_aside();
    test_changed_neighbor_rejects_stale_preview();
    test_changed_target_rejects_stale_preview();
    test_fit_to_screen_pushes_a_group_as_one();
    test_a_zoomed_out_pair_forms_where_it_covers_least();
    puts("pointer-aimed tiling, split groups, framing, push-aside and rollback tests passed");
    return 0;
}
