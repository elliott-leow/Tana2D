#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_displays.h"
#define HWM_PLANES_REHOME_TEST 1
#define VIEW_STRIP 1
struct application { pid_t pid; };
struct window { uint32_t id; struct application *application; CGRect frame; double strip_world_x,strip_world_y,strip_width,strip_height; };
struct window_node { int window_count; uint32_t window_list[2]; };
struct view { int layout; uint64_t sid; struct window_node *root; };
static struct application app={40};
static struct window window={.id=3,.application=&app,.frame={{50,60},{500,400}},.strip_world_x=12,.strip_world_y=13,.strip_width=500,.strip_height=400};
static struct view old={VIEW_STRIP,9,NULL},dest={VIEW_STRIP,1,NULL},*owner=&old;
static struct window other;
static struct window_node *window_node_find_first_leaf(struct window_node *n) { return n; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { (void)n; return NULL; }
static HWMDisplayPlanes hwm_planes={.count=1,.plane={{.display=1,.space=1}}};
static uint64_t hwm_space=1;
static int g_window_manager,g_space_manager,g_connection,attempts;
static bool move_ok;
static uint64_t actual_space=9;
static double now_clock=10;
static double hwm_now(void) { return now_clock; }
static struct view *window_manager_find_managed_window(void *m,struct window *w) { (void)m;(void)w;return owner; }
static struct window *window_manager_find_window(void *m,uint32_t id) { (void)m;return id==window.id?&window:id==other.id?&other:NULL; }
static bool window_manager_should_manage_window(struct window *w) { (void)w;return true; }
static uint32_t window_display_id(uint32_t id) { (void)id;return 1; }
static uint64_t window_space(uint32_t id) { (void)id; return actual_space; }
static struct view *space_manager_find_view(void *m,uint64_t sid) { (void)m;return sid==1 ? &dest : NULL; }
static int SLSGetWindowBounds(int c,uint32_t id,CGRect *r) { (void)c;(void)id;*r=window.frame;return 0; }
static HWMPlaneCamera camera={0,0,1};
static HWMPlaneCamera hwm_view_camera(struct view *v,double now) { (void)v;(void)now;return camera; }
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
    // The first post-unplug bounds query can still return the old display's
    // origin. Do not park the tile two screens to the right of its new home.
    hwm_planes.plane[0].space=1; actual_space=1;
    window.frame=CGRectMake(1791,45,1758,1047);
    camera=(HWMPlaneCamera){-132,-998,1};
    assert(hwm_planes_rehome(&window));
    assert(window.strip_world_x==camera.x && window.strip_world_y==camera.y);
    // Preserve an on-screen placement but keep the title bar reachable.
    owner=&old; window.frame=CGRectMake(950,-10,500,400);
    camera=(HWMPlaneCamera){240,100,.5};
    assert(hwm_planes_rehome(&window));
    assert(window.strip_world_x==1740 && window.strip_world_y==100);
    owner=&old; window.frame=CGRectMake(-2200,-300,500,400);
    assert(hwm_planes_rehome(&window));
    assert(window.strip_world_x==990 && window.strip_world_y==700);
    struct window_node node={1,{4}}; dest.root=&node;
    other=window; other.id=4;
    owner=&old; assert(hwm_planes_rehome(&window));
    assert(window.strip_world_x>=camera.x && window.strip_world_x+500<=camera.x+2000);
    assert(fabs(window.strip_world_x-other.strip_world_x)>=500 || fabs(window.strip_world_y-other.strip_world_y)>=400);
    // If no two windows fit, leave their title bars distinct.
    camera=(HWMPlaneCamera){0,0,1};
    window.frame=CGRectMake(2400,0,1000,800);
    other.strip_world_x=other.strip_world_y=0; other.strip_width=1000; other.strip_height=800;
    owner=&old; assert(hwm_planes_rehome(&window));
    assert(window.strip_world_y>=32 && window.strip_world_y<768 && window.strip_world_x<=840);
    assert(other.strip_world_x==0 && other.strip_world_y==0);
    puts("retired-plane rehome retries failures without overriding user or topology changes");
}
