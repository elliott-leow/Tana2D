#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
#include "../src/plane_displays.h"
#define HWM_PLANES_LOAD_TEST 1
#define VIEW_STRIP 1
struct view { uint64_t sid; int layout; bool strip_scrolling; double strip_offset,strip_target_offset,strip_from_offset; };
typedef struct { uint64_t space; CGPoint point; double last; } HWMWheelLanding;
static HWMDisplayPlanes hwm_planes;
static struct view views[2]={{.sid=1,.layout=VIEW_STRIP,.strip_offset=10,.strip_target_offset=15},{.sid=2,.layout=VIEW_STRIP,.strip_offset=300}};
static uint64_t hwm_space=1,hwm_middle_draw_space;
static double hwm_plane_y_target=20,hwm_plane_scale=1,hwm_plane_y,hwm_plane_y_from;
static double hwm_plane_y_initial_velocity,hwm_plane_y_current_velocity,hwm_scroll_initial_velocity,hwm_scroll_current_velocity;
static double hwm_rubber,hwm_scroll_pan_until,hwm_camera_rate,hwm_rendered_offset,hwm_rendered_camera_y,hwm_rendered_plane_scale=1;
static double hwm_screen_stamp,hwm_space_visible_stamp,hwm_underlap_bar_stamp,hwm_wheel_project_until;
static bool hwm_plane_fit_active,hwm_zoom_workspace,hwm_camera_animating,hwm_camera_wheel,hwm_plane_y_scrolling;
static bool hwm_settle_pending,hwm_scroll_pan_held,hwm_zoom_detent_armed,hwm_zoom_rest_focus_armed,hwm_focus_after_scroll,hwm_state_pending;
static HWMWheelLanding hwm_wheel_landing;
static _Atomic unsigned hwm_middle_state,hwm_middle_batches;
static _Atomic uint32_t hwm_live_display,hwm_workspace_frame_epoch;
static uint32_t hwm_drag_window; static bool hwm_resize_owned,hwm_pinch_raw_valid,pan_active;
static struct { bool active; } hwm_plane_gesture;
static int __pending_gesture;
static int layouts,placed,wakes;
static struct view *hwm_view(void) { return hwm_space==1 ? &views[0] : hwm_space==2 ? &views[1] : NULL; }
static HWMDisplayPlane *hwm_planes_live(void) { int i=hwm_display_planes_for_space(&hwm_planes,hwm_space); return i<0?NULL:&hwm_planes.plane[i]; }
static void hwm_display_preferences(void) {}
static void hwm_hover_reset(void) {}
static void hwm_place_unplaced(struct view *v) { (void)v; ++placed; }
static void hwm_layout(struct view *v,bool animate) { (void)v; assert(!animate); ++layouts; }
static void hwm_wake(void) { ++wakes; }
static double hwm_now(void) { return 20; }
static bool hwm_scroll_pan_active(double now) { (void)now; return pan_active; }
static bool hwm_view_live(struct view *v) { return v && v->sid==hwm_space; }
static bool hwm_ready=true,hwm_paused,hwm_suspended,hwm_overview_active,hwm_plane_selecting,hwm_zoom_landing;
static _Atomic bool hwm_workspace_browsing;
static struct { void *window; } g_mouse_state;
static bool left_down,visible=true;
#define hwm_window_pointer_owned() (hwm_drag_window || hwm_resize_owned)
#define mission_control_is_active() false
#define CGEventSourceButtonState(source,button) left_down
#define space_is_visible(sid) visible
static void hwm_planes_save_live(void);
static void hwm_planes_load(int index);
static void hwm_planes_activate(int index) { hwm_planes_save_live(); hwm_planes_load(index); }
#define dispatch_async(queue,block) ((void)0)
#include "../src/plane_displays.m"
int main(void) {
    hwm_planes=(HWMDisplayPlanes){.count=2,.display_count=2};
    hwm_planes.plane[0]=(HWMDisplayPlane){.space=1,.display=11};
    hwm_planes.plane[1]=(HWMDisplayPlane){.space=2,.display=22,.camera={230,-80,.5},.kept=true,.fit=true,.workspace=true};
    hwm_plane_fit_active=true; hwm_zoom_workspace=false; hwm_planes_save_live();
    assert(hwm_planes.plane[0].kept && hwm_planes.plane[0].camera.x==15 && hwm_planes.plane[0].camera.y==20);
    // Unplug while a spring is heading away from the drawn camera.
    views[0].strip_scrolling=true; hwm_plane_y_scrolling=true;
    hwm_rendered_offset=11; hwm_rendered_camera_y=13;
    hwm_planes_save_live();
    assert(hwm_planes.plane[0].camera.x==11 && hwm_planes.plane[0].camera.y==13);
    hwm_camera_animating=true; hwm_rendered_plane_scale=.6; hwm_plane_scale=.9;
    hwm_planes_save_live();
    assert(hwm_planes.plane[0].camera.x==11 && hwm_planes.plane[0].camera.y==13 && hwm_planes.plane[0].camera.scale==.6);
    hwm_camera_animating=false; views[0].strip_scrolling=false; hwm_plane_y_scrolling=false;
    hwm_middle_draw_space=1; hwm_planes_save_live();
    assert(hwm_planes.plane[0].camera.x==11 && hwm_planes.plane[0].camera.y==13 && hwm_planes.plane[0].camera.scale==.6);
    hwm_camera_animating=hwm_camera_wheel=true; hwm_wheel_landing=(HWMWheelLanding){1,{100,200},9}; hwm_wheel_project_until=100;
    hwm_plane_y_scrolling=true; hwm_plane_y_current_velocity=5; hwm_scroll_current_velocity=10; hwm_rubber=3;
    hwm_settle_pending=hwm_scroll_pan_held=hwm_zoom_detent_armed=true; views[1].strip_scrolling=true;
    hwm_planes_load(1);
    assert(hwm_space==2 && views[1].strip_offset==230 && views[1].strip_target_offset==230 && !views[1].strip_scrolling);
    assert(hwm_plane_y==-80 && hwm_plane_y_target==-80 && hwm_plane_scale==.5 && hwm_zoom_workspace);
    assert(!hwm_camera_animating && !hwm_camera_wheel && !hwm_wheel_landing.space && !hwm_wheel_project_until);
    assert(!hwm_plane_y_scrolling && !hwm_scroll_current_velocity && !hwm_rubber && !hwm_settle_pending && !hwm_scroll_pan_held);
    assert(hwm_rendered_offset==230 && hwm_rendered_camera_y==-80 && hwm_rendered_plane_scale==.5 && !hwm_middle_draw_space && atomic_load(&hwm_live_display)==22 && layouts==1 && placed==1 && wakes==1);
    // A press on another display must not transfer an active pan or gesture.
    hwm_middle_state=1; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    hwm_middle_state=0; hwm_middle_batches=1; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    hwm_middle_batches=0;
    hwm_middle_draw_space=2; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    hwm_middle_draw_space=0;
    pan_active=true; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    pan_active=false; hwm_plane_gesture.active=true; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    hwm_plane_gesture.active=false; hwm_pinch_raw_valid=true; assert(!hwm_planes_make_live(&views[0]) && hwm_space==2);
    hwm_pinch_raw_valid=false;
    // Once idle, freeze an in-flight glide at the last drawn point.
    views[1].strip_scrolling=true; views[1].strip_target_offset=300; hwm_rendered_offset=245;
    hwm_plane_y_scrolling=true; hwm_plane_y_target=80; hwm_rendered_camera_y=-65;
    assert(hwm_planes_make_live(&views[0]) && hwm_space==1);
    assert(hwm_planes.plane[1].camera.x==245 && hwm_planes.plane[1].camera.y==-65);
    // Freezing an animation must keep its drawn scale as well as its position.
    hwm_camera_animating=true; hwm_plane_scale=.9; hwm_rendered_plane_scale=.6;
    hwm_rendered_offset=20; hwm_rendered_camera_y=30;
    assert(hwm_planes_make_live(&views[1]));
    assert(hwm_planes.plane[0].camera.x==20 && hwm_planes.plane[0].camera.y==30 && hwm_planes.plane[0].camera.scale==.6);
    hwm_planes_load(99); assert(hwm_space==2 && layouts==3);
    // Hover is on display 2, but a deliberate mouse gesture started on 1.
    hwm_planes.plane[0].frame=(HWMPlaneRect){-1200,0,1200,900};
    hwm_planes.plane[1].frame=(HWMPlaneRect){0,0,1800,1200};
    CGPoint p=CGPointMake(-200,300);
    assert(!hwm_planes_direct_view(p,false));
    hwm_planes.plane[0].visible=true;
    visible=false; assert(!hwm_planes_direct_view(p,true));
    visible=true; left_down=true; assert(!hwm_planes_direct_view(p,true));
    left_down=false; hwm_drag_window=1; assert(!hwm_planes_direct_view(p,true));
    hwm_drag_window=0; hwm_middle_draw_space=2;
    assert(!hwm_planes_direct_view(p,true));
    hwm_middle_draw_space=0; hwm_middle_state=2; hwm_middle_batches=1;
    assert(!hwm_planes_switchable(true) && !hwm_planes_direct_view(p,false) && hwm_space==2);
    assert(hwm_planes_direct_view(p,true)==&views[0] && hwm_space==1);
    assert(!hwm_planes_switchable(true));
    hwm_middle_batches=hwm_middle_state=0;
    hwm_planes.plane[1].visible=true;
    assert(hwm_planes_direct_view(CGPointMake(300,200),false)==&views[1] && hwm_space==2);
    assert(!hwm_planes_direct_view(CGPointMake(-1210,200),false));
    puts("plane load keeps each camera and resets prior wheel state");
}
