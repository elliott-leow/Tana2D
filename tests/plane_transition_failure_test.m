/* Transition cancellation tests using the production runtime fixture. */
#define main strip_runtime_test_main
#include "strip_runtime_test.m"
#undef main

static void test_cancel_close_keeps_offscreen_window_hidden(void)
{
    reset(); struct window *w=&windows[0];
    w->strip_offscreen=true; w->strip_close_pending=true; w->strip_close_alpha=1;
    alphas[0]=0;
    hwm_cancel_closing();
    assert(!w->strip_close_pending && alphas[0]==0);
}
static void test_cancel_close_restores_nonzero_alpha(void)
{
    reset(); struct window *w=&windows[0];
    w->strip_close_pending=true; w->strip_close_alpha=0;
    alphas[0]=0;
    hwm_cancel_closing();
    assert(!w->strip_close_pending && alphas[0]>0);
}
static void test_declined_close_does_not_show_offscreen_window(void)
{
    reset(); struct window *w=&windows[0];
    w->strip_offscreen=true; w->strip_close_restore_at=1; w->strip_close_alpha=1;
    alphas[0]=0;
    hwm_render_closing(2);
    assert(w->strip_close_restore_at==0 && alphas[0]==0);
}
static void test_failed_final_float_move_retries(void)
{
    reset(); struct window *w=&windows[0]; w->floating=true;
    w->strip_float_from=CGRectMake(100,100,400,600);
    w->strip_float_last=w->strip_float_from;
    w->strip_float_target=CGRectMake(200,100,400,600);
    w->strip_float_start=0; w->strip_float_animating=true;
    move_fails=true;
    assert(hwm_render_floating(1));
    assert(w->strip_float_animating && w->strip_float_last.origin.x==100);
    move_fails=false;
    assert(!hwm_render_floating(1.1));
    assert(!w->strip_float_animating && actual[0].origin.x==200);
}
static void test_interrupted_float_does_not_leave_hidden_alpha(void)
{
    reset(); struct window *w=&windows[0]; w->floating=true;
    w->strip_offscreen=true; w->strip_float_animating=true; alphas[0]=0;
    g_mouse_state.window=w;
    hwm_render_floating(1);
    assert(!w->strip_float_animating && !w->strip_offscreen && alphas[0]>0);
    g_mouse_state.window=NULL;
}
static void test_legacy_fades_follow_the_frame(void)
{
    reset(); struct window *w=&windows[0];
    ordered_fade=false; plane_alpha_supported=true; hwm_transitions_live=false;
    alphas[0]=1; w->strip_rule_alpha=.4;
    hwm_alpha_apply(w,false);
    assert(hwm_transitions_live && w->strip_fade_duration>0 && alphas[0]==1);
    clock_now+=.08; assert(hwm_render_transitions(clock_now));
    assert(fabs(alphas[0]-.7)<.001 && !fade_duration[0]);
    // A new fade starts at the displayed value, even during the first one.
    w->strip_rule_alpha=1; hwm_alpha_apply(w,false);
    clock_now+=.08; assert(hwm_render_transitions(clock_now));
    assert(fabs(alphas[0]-.85)<.001);
    // An immediate hide in a pan owns alpha until the next reveal.
    hwm_visibility_set(w,true,CGRectNull);
    assert(!w->strip_fade_duration && !alphas[0]);
    clock_now+=.25; assert(!hwm_render_transitions(clock_now) && !alphas[0]);
    hwm_visibility_set(w,false,CGRectNull);
    assert(alphas[0]==1 && !fade_duration[0]);
    hwm_close_animated(w);
    clock_now+=HWMCloseDuration*.5; assert(hwm_render_transitions(clock_now));
    assert(fabs(alphas[0]-.5)<.001 && !fade_duration[0]);
    clock_now+=HWMCloseDuration; assert(hwm_render_transitions(clock_now));
    assert(!alphas[0] && !w->strip_close_pending);
    clock_now+=.31; assert(hwm_render_transitions(clock_now));
    clock_now+=.07; assert(hwm_render_transitions(clock_now));
    assert(fabs(alphas[0]-.5)<.001);
    clock_now+=.08; assert(!hwm_render_transitions(clock_now) && alphas[0]==1);
    // Pause/restore and a failed final sample cannot leave old fades active.
    w->strip_rule_alpha=.4; hwm_alpha_apply(w,false); hwm_alpha_apply(w,true);
    assert(!w->strip_fade_duration && alphas[0]==1);
    hwm_alpha_apply(w,false); hwm_alpha_resync=false; fail_opacity=true;
    clock_now+=.2; hwm_render_transitions(clock_now);
    assert(hwm_alpha_resync && w->strip_fade_duration<0);
    fail_opacity=false; w->floating=true;
    hwm_alpha_resync_flush();
    assert(!hwm_alpha_resync && !w->strip_fade_duration && fabs(alphas[0]-.4)<.001 && alphas[0]==w->strip_alpha);
    ordered_fade=true; plane_alpha_supported=false;
    w->strip_rule_alpha=.7; hwm_alpha_apply(w,false);
    assert(!w->strip_fade_duration && fabs(fade_duration[0]-.16)<.001);
}

static void test_declined_slide_keeps_placement(void)
{
    reset(); struct window *w=&windows[0]; hwm_close_style=1;
    double x=w->strip_world_x,y=w->strip_world_y;
    double top=projected[0].origin.y;
    w->strip_close_ghost=true; w->strip_alpha=1; alphas[0]=.55f;
    hwm_close_animated(w);
    assert(!hwm_native_placement_ready(&view,clock_now+.05));
    clock_now+=.075; hwm_render(&view,clock_now);
    assert(projected[0].origin.y>top && w->strip_world_x==x && w->strip_world_y==y);
    clock_now+=.1; hwm_render_closing(clock_now);
    assert(close_calls==1 && w->strip_close_restore_at>0);
    hwm_close_animated(w); assert(!w->strip_close_pending);
    clock_now+=.31; hwm_render_closing(clock_now); hwm_render(&view,clock_now);
    assert(!w->strip_close_ghost && alphas[0]==1 && close_calls==1);
    assert(w->strip_world_x==x && w->strip_world_y==y && projected[0].origin.y==top);
    hwm_close_style=0;
}
int main(void)
{
    @autoreleasepool {
        test_legacy_fades_follow_the_frame();
        test_declined_slide_keeps_placement();
        test_cancel_close_keeps_offscreen_window_hidden();
        test_cancel_close_restores_nonzero_alpha();
        test_declined_close_does_not_show_offscreen_window();
        test_failed_final_float_move_retries();
        test_interrupted_float_does_not_leave_hidden_alpha();
        puts("plane transition failure tests passed");
    }
    return 0;
}
