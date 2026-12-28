#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_displays.h"
#define HWM_PLANES_REHOME_TEST 1
#define VIEW_STRIP 1
struct application { pid_t pid; };
struct window { uint32_t id; struct application *application; CGRect frame; double strip_world_x,strip_world_y,strip_width,strip_height; };
struct view { int layout; uint64_t sid; };
static struct application app={40};
static struct window window={.id=3,.application=&app,.frame={{50,60},{500,400}},.strip_world_x=12,.strip_world_y=13,.strip_width=500,.strip_height=400};
static struct view old={VIEW_STRIP,9},dest={VIEW_STRIP,1},*owner=&old;
static HWMDisplayPlanes hwm_planes={.count=1,.plane={{.display=1,.space=1}}};
static uint64_t hwm_space=1;
static int g_window_manager,g_space_manager,g_connection,attempts;
static bool move_ok;
static uint64_t actual_space=9;
static double now_clock=10;
static double hwm_now(void) { return now_clock; }
static struct view *window_manager_find_managed_window(void *m,struct window *w) { (void)m;(void)w;return owner; }
static struct window *window_manager_find_window(void *m,uint32_t id) { (void)m;return id==window.id?&window:NULL; }
static bool window_manager_should_manage_window(struct window *w) { (void)w;return true; }
static uint32_t window_display_id(uint32_t id) { (void)id;return 1; }
static uint64_t window_space(uint32_t id) { (void)id; return actual_space; }
static struct view *space_manager_find_view(void *m,uint64_t sid) { (void)m;return sid==1 ? &dest : NULL; }
static int SLSGetWindowBounds(int c,uint32_t id,CGRect *r) { (void)c;(void)id;*r=window.frame;return 0; }
static HWMPlaneCamera hwm_view_camera(struct view *v,double now) { (void)v;(void)now;return (HWMPlaneCamera){0,0,1}; }
static CGRect hwm_bounds(struct view *v) { (void)v;return CGRectMake(0,0,1000,800); }
static bool hwm_planes_place(struct window *w,struct view *v,HWMPlanePoint p) {
    attempts++; if(actual_space!=v->sid && !move_ok) return false;
    actual_space=v->sid; owner=v;w->strip_world_x=p.x;w->strip_world_y=p.y;return true;
}
#include "../src/plane_displays.m"
int main(void) {
    assert(!hwm_planes_rehome(&window));
    assert(attempts==1 && hwm_rehome_count==1 && hwm_rehome_waiting(window.id) && hwm_rehome_due==11 && owner==&old && window.strip_world_x==12);
    now_clock=10.5; hwm_rehome_retry(now_clock); assert(attempts==1);
    move_ok=true; now_clock=11; hwm_rehome_retry(now_clock);
    assert(attempts==2 && owner==&dest && window.strip_world_x==50 && !hwm_rehome_count && !hwm_rehome_due);
    // A changed placement or new owner wins over an old retry.
    owner=&old; actual_space=9; move_ok=false; window.strip_world_x=12; assert(!hwm_planes_rehome(&window));
    window.strip_world_x=99; now_clock=12; hwm_rehome_retry(now_clock);
    assert(attempts==3 && owner==&old && window.strip_world_x==99 && !hwm_rehome_count);
    assert(!hwm_planes_rehome(&window)); owner=&dest; now_clock=13; hwm_rehome_retry(now_clock);
    assert(attempts==4 && owner==&dest && !hwm_rehome_count);
    owner=&old; assert(!hwm_planes_rehome(&window)); actual_space=5;
    now_clock=14; hwm_rehome_retry(now_clock);
    assert(attempts==5 && owner==&old && !hwm_rehome_count); actual_space=9;
    // WindowServer finishes migration after the failed helper call. The
    // actual Space already matches the live display: adopt without a move.
    assert(!hwm_planes_rehome(&window)); actual_space=1;
    now_clock=15; hwm_rehome_retry(now_clock);
    assert(attempts==7 && owner==&dest && actual_space==1 && window.strip_world_x==50 && !hwm_rehome_count);
    // If the old Space becomes a live plane again, it is no longer retired.
    owner=&old; actual_space=9; assert(!hwm_planes_rehome(&window)); hwm_planes.plane[0].space=9;
    now_clock=16; hwm_rehome_retry(now_clock);
    assert(attempts==8 && owner==&old && !hwm_rehome_count);
    puts("retired-plane rehome retries failures without overriding user or topology changes");
}
