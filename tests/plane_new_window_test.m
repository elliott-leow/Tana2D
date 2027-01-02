#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_geometry.h"

#define HWM_ADOPT_LATE 16
#include "../src/plane_late_admission.h"
struct application { pid_t pid; };
struct view { uint64_t sid; double window_gap,strip_target_offset; };
struct window {
    struct application *application;
    uint32_t id,strip_column,strip_rule_anchor;
    bool strip_placed,strip_close_pending,strip_close_ghost,strip_offscreen;
    CGRect frame;
    int strip_shelf;
    double strip_world_x,strip_world_y,strip_width,strip_height;
    CGSize strip_display_preferred,strip_display_fitted;
    double strip_min_width;
    bool strip_native_resize_pending;
};
static struct { struct { uint64_t space; } plane[2]; } hwm_planes;
static struct { uint32_t focused_window_id; } g_window_manager;
static struct window opener;
static CGRect native_bounds;
static bool protect,is_live,resize;
static int follows,layouts,hwm_adopt_late_placed;
static double hwm_plane_y_target=40;
static NSMutableSet *hwm_zoom_restore_sizes;
#define SLSGetWindowBounds(cid,wid,r) (*(r)=native_bounds,kCGErrorSuccess)
#define hwm_bounds(view) CGRectMake(1800,40,1200,800)
#define hwm_now() 10.
#define window_can_resize(w) resize
static NSDictionary *saved_late;
#define hwm_late_take(wid,pid,now) saved_late
#define hwm_saved_local_rect(entry,v,r) ((*(r)=(HWMPlaneRect){31,42,612,503}),true)
#define hwm_planes_for_display_uuid(display) (-1)
#define hwm_view_camera(view,now) ((HWMPlaneCamera){100,300,.5})
#define hwm_rehome_fallback(...) ((HWMPlanePoint){0,0})
#define hwm_saved_transfer(...) ((void)0)
#define hwm_view_live(view) is_live
#define hwm_offset(view,now) (105.)
#define hwm_middle_protects_camera(now) protect
#define hwm_plane_free_near(...) ((void)0)
#define hwm_plane_set_camera(...) (++follows)
#define hwm_layout(view,animate) (++layouts)
#define hwm_tile(wid) ((wid)==opener.id ? &opener : NULL)
#define view_find_window_node(view,wid) ((wid)==opener.id)
#define window_manager_find_window(wm,wid) (hwm_tile(wid))
static bool hwm_plane_window_selectable(struct view *v,struct window *w) {
    return v && w && !w->strip_close_pending && !w->strip_close_ghost && !w->strip_offscreen && view_find_window_node(v,w->id);
}
#include "../src/plane_new_window.m"

int main(void)
{
    @autoreleasepool {
        struct application app={35};
        struct view v={42,12,10};
        struct window w={.id=5,.application=&app,.strip_width=620,.frame=CGRectMake(0,0,540,320)};
        opener=(struct window){.id=3,.strip_world_x=600,.strip_world_y=400,.strip_width=450};
        native_bounds=CGRectMake(1900,50,800,600);
        resize=true;
        // The inactive plane has its own Y and scale, and cannot start a live camera animation.
        hwm_place_new(&v,&w,@{@"width":@620});
        assert(!follows && w.strip_width==620 && w.strip_world_x==990 && w.strip_world_y==800);
        resize=false;
        hwm_place_new(&v,&w,@{@"width":@620});
        assert(w.strip_width==800 && w.strip_world_x==900);
        is_live=true;
        w.strip_rule_anchor=opener.id;
        hwm_place_new(&v,&w,nil);
        assert(follows==1 && w.strip_world_x==1062 && w.strip_world_y==400);
        opener.strip_close_pending=true;
        g_window_manager.focused_window_id=opener.id;
        protect=true;
        hwm_place_new(&v,&w,nil);
        assert(follows==1 && w.strip_world_x==810 && w.strip_world_y==540);
        // A late, clipped window joins where observed without pulling the camera after release.
        native_bounds=CGRectMake(1550,0,800,600);
        hwm_adopt_note_late(w.id,app.pid,9);
        hwm_place_new(&v,&w,nil);
        assert(follows==1 && hwm_adopt_late_placed==1 && w.strip_world_x==5 && w.strip_world_y==520);
        protect=false;
        hwm_place_new(&v,&w,nil);
        assert(follows==2 && hwm_adopt_late_placed==1);
        hwm_adopt_note_late(w.id,app.pid,9);
        hwm_place_new(&v,&w,nil);
        assert(follows==3 && hwm_adopt_late_placed==2);
        hwm_adopt_note_late(w.id,app.pid+1,9);
        hwm_place_new(&v,&w,nil);
        assert(hwm_adopt_late_placed==2 && w.strip_world_x==810);
        hwm_adopt_note_late(w.id,app.pid,0);
        assert(!hwm_adopt_was_late(w.id,app.pid,10));
        native_bounds.origin.x=NAN;
        hwm_adopt_note_late(w.id,app.pid,9);
        hwm_place_new(&v,&w,nil);
        assert(w.strip_width==540 && w.strip_height==320 && isfinite(w.strip_world_x));
        assert(layouts==9);
        native_bounds=CGRectMake(1900,50,800,600);
        opener.strip_close_pending=false;
        opener.strip_offscreen=true;
        hwm_place_new(&v,&w,nil);
        assert(w.strip_world_x==810 && w.strip_world_y==540);
        opener.strip_offscreen=false;
        hwm_place_new(&v,&w,@{@"openBesideCurrent":@NO});
        assert(w.strip_world_x==810 && w.strip_world_y==540);
        hwm_place_new(&v,&w,@{@"openBesideCurrent":@YES});
        assert(w.strip_world_x==1062 && w.strip_world_y==400);
        saved_late=@{@"display":@"disconnected",@"x":@10000,@"y":@20000,@"width":@1100,@"height":@700};
        resize=true;
        hwm_place_new(&v,&w,nil);
        assert(w.strip_world_x==31 && w.strip_world_y==42 && w.strip_width==612 && w.strip_height==503);
        resize=false;
        hwm_place_new(&v,&w,nil);
        assert(w.strip_world_x==31 && w.strip_world_y==42 && w.strip_width==800 && w.strip_height==600);
        saved_late=nil;
        native_bounds=CGRectMake(1900,50,855,1050);
        [hwm_zoom_restore_sizes removeAllObjects];
        hwm_place_new(&v,&w,nil);
        assert(w.strip_height==1050 && !hwm_zoom_restore_sizes.count); // fixed size
        resize=true;
        hwm_place_new(&v,&w,@{@"openBesideCurrent":@NO});
        assert(w.strip_width==855 && w.strip_height==800 && w.strip_world_y==440);
        assert([hwm_zoom_restore_sizes containsObject:@(w.id)]);
        saved_late=@{@"x":@123,@"y":@456,@"width":@640,@"height":@950};
        hwm_place_new(&v,&w,nil);
        assert(w.strip_width==640 && w.strip_height==800 && w.strip_world_x==123 && w.strip_world_y==456);
        [hwm_zoom_restore_sizes release];
    }
    return 0;
}
