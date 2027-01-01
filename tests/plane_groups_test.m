#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <CoreGraphics/CoreGraphics.h>
#include "../src/plane_group_geometry.h"
struct window_node { int window_count; uint32_t window_list[3]; };
struct view { struct window_node *root; double window_gap; };
static struct window_node node={3,{1,2,3}};
static struct window_node *window_node_find_first_leaf(struct window_node *n) { return n; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { (void)n; return NULL; }
#define WINDOW_RESIZABLE 1

struct application { int pid; };
static struct application app={123};
struct window { uint32_t id; double strip_world_x,strip_world_y; struct application *application; double strip_width,strip_height; };
static struct window windows[]={{1,10,20,&app,300,200},{2,30,40,&app,250,200},{3,50,60,&app,200,200}};
static struct { uint32_t focused_window_id; } g_window_manager={1};
static void *view_find_window_node(struct view *v,uint32_t id) { (void)v; return id>=1 && id<=3 ? (void *)1 : NULL; }
static struct window *window_manager_find_window(void *mgr,uint32_t id) { (void)mgr; return id>=1 && id<=3 ? &windows[id-1] : NULL; }
static bool window_check_flag(struct window *w,int flag) { (void)w;(void)flag;return true; }
static void hwm_tile_assign(struct window *w,HWMPlaneRect r) { w->strip_world_x=r.x;w->strip_world_y=r.y;w->strip_width=r.width;w->strip_height=r.height; }
static void hwm_layout(struct view *v,bool animate) { (void)v;(void)animate; }
static void hwm_wake(void) {}
static uint32_t hidden_window;
static bool hwm_plane_split_shown(struct window *w) { return w && w->id!=hidden_window; }
static void hwm_hud(NSString *s) { (void)s; }
static int tiles;
static void hwm_plane_tile_screen(struct view *v) { (void)v; tiles++; }
static bool hwm_drag_present_plane(struct view *v,struct window *w,CGPoint p,bool magnet,const void *snap) { (void)v;(void)magnet;(void)snap; w->strip_world_x=p.x; w->strip_world_y=p.y; return true; }
#include "../src/plane_groups.m"
int main(void) { @autoreleasepool {
    struct view v={&node,10};
    hwm_group_restore(@[@{@"id":@1.1,@"pid":@123,@"group":@8},
                        @{@"id":@2,@"pid":@123,@"group":@YES},
                        @{@"id":@3,@"pid":@123.2,@"group":@10}]);
    assert(!hwm_group_count);
    assert(hwm_group_action(&v,"mark-window"));
    assert(hwm_group_toggle_window(&v,2));
    assert(hwm_group_is_marked(1) && hwm_group_is_marked(2));
    assert(hwm_group_action(&v,"group-windows"));
    NSArray *saved=hwm_group_export(); assert(saved.count==2);
    hwm_group_forget(2); hwm_group_restore(saved); assert(hwm_group_entry(2,false)->group);
    assert(hwm_group_action(&v,"clear-marks"));
    hwm_group_drag_begin(&v,&windows[0]);
    hwm_group_drag_move(&v,&windows[0],CGPointMake(20,25));
    assert(windows[1].strip_world_x==40 && windows[1].strip_world_y==45);
    assert(windows[2].strip_world_x==50);
    hwm_group_resize_begin(&v,&windows[0],HWM_EDGE_RIGHT);
    CGRect limited=hwm_group_resize_limit(CGRectMake(10,20,400,200));
    assert(limited.size.width==400);
    windows[0].strip_width=400;
    hwm_group_resize_finish(&v,&windows[0]);
    assert(windows[1].strip_width==350);

    assert(hwm_group_action(&v,"tile-marked") && tiles==1 && !hwm_group_tile_selected());
    assert(hwm_group_action(&v,"group-windows"));
    hwm_group_drag_begin(&v,&windows[0]);
    assert(hwm_group_drag_count==0);
    windows[0].strip_world_x=0; windows[0].strip_world_y=0; windows[0].strip_width=300; windows[0].strip_height=200;
    windows[1].strip_world_x=310; windows[1].strip_world_y=0; windows[1].strip_width=250; windows[1].strip_height=200;
    windows[2].strip_world_x=1000;
    hwm_group_resize_begin(&v,&windows[0],HWM_EDGE_RIGHT);
    assert(hwm_group_resize_count==1);
    limited=hwm_group_resize_limit(CGRectMake(0,0,500,200));
    assert(limited.size.width==390);
    windows[0].strip_width=390;
    hwm_group_resize_finish(&v,&windows[0]);
    assert(windows[1].strip_world_x==400 && windows[1].strip_width==160);
    assert(!hwm_group_action(&v,"unknown"));

    /* Deselection, clearing and dissolving must release registry slots. */
    hwm_group_count=0;
    for(uint32_t id=10;id<10+HWM_GROUP_LIMIT;id++) {
        struct hwm_group_entry *e=hwm_group_entry(id,true);
        assert(e); e->marked=true;
    }
    assert(hwm_group_action(&v,"clear-marks"));
    assert(hwm_group_count==0);
    assert(hwm_group_toggle_window(&v,1));
    assert(hwm_group_toggle_window(&v,1));
    assert(hwm_group_count==0);
    hwm_group_entry(1,true)->group=123;
    hwm_group_entry(2,true)->group=123;
    assert(hwm_group_action(&v,"group-windows"));
    assert(hwm_group_count==0);
    hwm_group_entry(1,true)->group=124;
    hwm_group_entry(1,false)->marked=true;
    hwm_group_entry(2,true)->group=124;
    hwm_group_entry(2,false)->marked=true;
    assert(hwm_group_action(&v,"group-windows"));
    assert(hwm_group_count==0);

    /* Imported group identifiers and counter wrap must not merge groups. */
    hwm_group_entry(1,true)->group=1;
    hwm_group_entry(2,true)->marked=true;
    hwm_group_entry(3,true)->marked=true;
    hwm_group_next=1;
    assert(hwm_group_action(&v,"group-windows"));
    assert(hwm_group_entry(1,false)->group==1);
    assert(hwm_group_entry(2,false)->group==hwm_group_entry(3,false)->group);
    assert(hwm_group_entry(2,false)->group!=1);

    /* A follower can close and its WindowServer ID be reused mid-gesture. */
    hwm_group_count=0;
    windows[0].strip_world_x=10; windows[0].strip_world_y=20;
    windows[1].strip_world_x=30; windows[1].strip_world_y=40;
    hwm_group_entry(1,true)->group=7; hwm_group_entry(2,true)->group=7;
    hwm_group_drag_begin(&v,&windows[0]);
    struct application replacement={456}; windows[1].application=&replacement;
    hwm_group_drag_move(&v,&windows[0],CGPointMake(20,25));
    assert(windows[1].strip_world_x==30 && windows[1].strip_world_y==40);
    hwm_group_drag_count=0;
    windows[1].application=&app;
    hwm_group_resize_begin(&v,&windows[0],HWM_EDGE_RIGHT);
    assert(hwm_group_resize_count==1);
    windows[1].application=&replacement; windows[0].strip_width+=100;
    double replacement_width=windows[1].strip_width;
    hwm_group_resize_finish(&v,&windows[0]);
    assert(windows[1].strip_width==replacement_width);
    windows[1].application=&app;

    /* A hidden or closing marked window cannot turn a one-window visible
     * selection into a multi-window drag and suppress the leader's group. */
    hwm_group_count=0;
    hwm_group_entry(1,true)->group=9; hwm_group_entry(1,false)->marked=true;
    hwm_group_entry(2,true)->group=9;
    hwm_group_entry(3,true)->marked=true; hidden_window=3;
    hwm_group_drag_begin(&v,&windows[0]);
    assert(hwm_group_drag_count==1 && hwm_group_drag[0].id==2);
    hwm_group_drag_count=0;
    hwm_group_resize_begin(&v,&windows[0],HWM_EDGE_RIGHT);
    assert(hwm_group_resize_count==1 && hwm_group_resize[0].id==2);
    hidden_window=0;

    hwm_group_count=0;
    hwm_group_entry(1,true)->group=10; hwm_group_entry(2,true)->group=10;
    windows[1].strip_world_x=30; windows[1].strip_world_y=40;
    hwm_group_drag_begin(&v,&windows[0]); assert(hwm_group_drag_count==1);
    hidden_window=2; hwm_group_drag_move(&v,&windows[0],CGPointMake(20,25));
    assert(windows[1].strip_world_x==30 && windows[1].strip_world_y==40);
    hwm_group_drag_count=0; hidden_window=0;
    hwm_group_resize_begin(&v,&windows[0],HWM_EDGE_RIGHT); assert(hwm_group_resize_count==1);
    hidden_window=2; double before=windows[1].strip_width; windows[0].strip_width+=100;
    hwm_group_resize_finish(&v,&windows[0]); assert(windows[1].strip_width==before);
    hidden_window=0;
} return 0; }
