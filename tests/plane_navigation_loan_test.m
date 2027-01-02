#define main workflow_fixture_main
#include "strip_workflow_runtime_test.m"
#undef main
static bool hwm_plane_split_shown(struct window *w) { return w && w->application; }
static HWMPlaneCamera hwm_place_now(struct view *v) { return (HWMPlaneCamera){v->strip_target_offset,hwm_plane_y_target,hwm_plane_scale}; }
static void hwm_visit_place(struct view *v,HWMPlaneCamera c) { v->strip_target_offset=c.x;hwm_plane_y_target=c.y;hwm_plane_scale=c.scale; }
static void hwm_hud(NSString *s) { (void)s; }
static uint32_t hwm_preserve_focus_window,hwm_nav_window;
static double hwm_preserve_focus_until,hwm_nav_time;
static bool hwm_nav_pending,hwm_nav_automatic;
static double hwm_now(void) { return 10; }
static void hwm_focus_queue_enqueue(uint32_t *w,bool *pending,bool *automatic,uint32_t id,bool a) { *w=id;*pending=true;*automatic=a; }
#define WINDOW_RESIZABLE 8
static bool test_window_check_flag(struct window *w,int flag) { return flag==WINDOW_RESIZABLE ? true : window_check_flag(w,flag); }
#define window_check_flag test_window_check_flag
#define HWM_NAVIGATION_LOAN_TEST
#include "../src/plane_navigation.m"
#undef HWM_NAVIGATION_LOAN_TEST
#undef window_check_flag

int main(void) { @autoreleasepool {
    reset(); view.sid=9; g_window_manager.focused_window_id=1;
    hwm_summon(&view,2);
    assert(hwm_loan.sid==9);
    /* Both originally summoned windows close; an abandoned loan must not
     * prevent later summon operations. */
    windows[0].application=NULL; windows[1].application=NULL;
    g_window_manager.focused_window_id=3;
    hwm_summon(&view,4);
    assert(hwm_loan.sid==9 && hwm_loan.slots[0].identity.id==3 && hwm_loan.slots[1].identity.id==4);
    hwm_return_loan(&view);
    assert(!hwm_loan.sid);

    reset(); view.sid=9; g_window_manager.focused_window_id=1;
    hwm_summon(&view,2);
    struct view other=view; other.sid=10;
    hwm_return_loan(&other); /* The original plane still has both windows. */
    assert(hwm_loan.sid==9);
    windows[0].application=NULL; /* One close must not discard the survivor. */
    hwm_return_loan(&view);
    assert(!hwm_loan.sid && windows[1].strip_width==400);

    reset(); view.sid=9; g_window_manager.focused_window_id=1;
    hwm_summon(&view,2);
    view.sid=10; /* Neither window remains on the original plane. */
    g_window_manager.focused_window_id=3;
    hwm_summon(&view,4);
    assert(hwm_loan.sid==10 && hwm_loan.slots[1].identity.id==4);
    hwm_return_loan(&view);
    reset();
} return 0; }
