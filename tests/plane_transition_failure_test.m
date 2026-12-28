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
int main(void)
{
    @autoreleasepool {
        test_cancel_close_keeps_offscreen_window_hidden();
        test_cancel_close_restores_nonzero_alpha();
        test_declined_close_does_not_show_offscreen_window();
        test_failed_final_float_move_retries();
        test_interrupted_float_does_not_leave_hidden_alpha();
        puts("plane transition failure tests passed");
    }
    return 0;
}
