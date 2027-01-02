#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_displays.h"
enum { VIEW_STRIP=1, WINDOW_FULLSCREEN=1, WINDOW_MINIMIZE=2 };
struct application { bool is_hidden; pid_t pid; };
struct window {
    struct application *application;
    uint32_t id,strip_plane_display,flags;
    bool strip_initialized,strip_plane_scaled,strip_offscreen,strip_transform_dirty;
    bool strip_fullscreen_away,strip_ordered_out;
    bool strip_native_move_pending,strip_native_resize_pending,strip_close_pending,strip_close_ghost;
    double strip_world_x,strip_world_y,strip_width,strip_height;
    double strip_native_resize_until,strip_close_restore_at,strip_start,strip_reveal_suspect_at;
    double strip_plane_pinned,strip_last_offset,strip_last_camera_y,strip_last_plane_scale,strip_last_shift;
    bool strip_native_riding,strip_plane_carried;
    CGRect strip_last_frame;
};
struct view { int layout; uint64_t sid; };
static HWMDisplayPlanes hwm_planes={.count=2,.plane={
    {.space=1,.display=1,.visible=true,.frame={0,0,1710,1112}},
    {.space=28,.display=2,.visible=true,.frame={1710,0,1920,1080}}}};
static bool hwm_ready=true,hwm_paused,move_ok=true;
static uint32_t hwm_drag_window,hwm_edge_window;
static struct { struct window *window; } g_mouse_state;
static double clock_now=10;
static uint64_t actual=1;
static int wakes,moves;
#define window_check_flag(w,flag) ((w)->flags & (flag))
static uint64_t window_space(uint32_t wid) { assert(wid==671); return actual; }
#define hwm_now() clock_now
static bool hwm_planes_is_plane_space(uint64_t sid) { return hwm_display_planes_for_space(&hwm_planes,sid)>=0; }
static bool scripting_addition_move_window_to_space(uint64_t sid,uint32_t wid)
{
    assert(wid==671); ++moves;
    if(move_ok) actual=sid;
    return move_ok;
}
static void hwm_wake(void) { ++wakes; }
#include "../src/plane_ownership.m"
#include "../src/plane_projection.h"
static uint64_t live=28;
static bool moving,protected_camera,blocked,hwm_nav_pending,hidden_tab;
static const double hwm_duration=.36;
static int hwm_reveal_repairs,publications,reads,transforms,batch;
static bool hwm_backend_ok=true,busy,reused,send_ok=true,reveal_ok=true,commit_ok=true;
static CGRect sent;
static HWMPlaneRect hwm_planes_rect(CGRect r) { return (HWMPlaneRect){r.origin.x,r.origin.y,r.size.width,r.size.height}; }
static bool hwm_zoom_native_busy(uint32_t wid) { assert(wid==671); return busy; }
static bool hwm_visibility_owned(uint32_t wid,pid_t pid) { return wid==671 && pid==16288 && !reused; }
static void hwm_batch_begin_plane(void) { assert(!batch); ++batch; }
static void hwm_batch_end(void) { assert(batch==1); --batch; if(!commit_ok) hwm_backend_ok=false; }
static bool scripting_addition_set_plane_transform_xy(uint32_t wid,double x,double y,double sx,double sy)
{
    assert(batch==1 && wid==671);
    sent=CGRectMake(x,y,sx,sy); ++transforms;
    return send_ok;
}
static void hwm_visibility_set_for_plane(struct window *w,bool hidden,CGRect frame,bool fit)
{
    assert(batch && !hidden && CGPointEqualToPoint(sent.origin,frame.origin));
    assert(fit==hwm_planes.plane[0].fit);
    if(reveal_ok) w->strip_offscreen=false;
}
static void hwm_plane_resize_publish(struct view *v) { assert(v->sid==1 && live==28 && !batch); ++publications; }

static bool hwm_view_live(struct view *v) { return v->sid==live; }
static bool hwm_view_in_motion(struct view *v,double now) { (void)v; (void)now; return moving; }
static HWMPlaneCamera hwm_view_camera(struct view *v,double now)
{
    assert(v->sid==live && now>0);
    return (HWMPlaneCamera){1214,-27,1};
}
static CGRect hwm_display_surface(struct view *v)
{
    return v->sid==1 ? CGRectMake(0,0,1710,1112) : CGRectMake(1710,0,1920,1080);
}
static CGRect hwm_bounds(struct view *v)
{
    ++reads;
    return v->sid==1 ? CGRectMake(12,53,1686,1047) : CGRectMake(1722,45,1896,1023);
}
static bool hwm_middle_protects_camera(double now) { assert(now>0); return protected_camera; }
#define hwm_planes_switchable(force) (!blocked)
#define hwm_workflow_tab_hidden(w) hidden_tab
static bool space_is_visible(uint64_t sid)
{
    int at=hwm_display_planes_for_space(&hwm_planes,sid);
    return at>=0 && hwm_planes.plane[at].visible;
}
#include "../src/plane_recovery.m"

static void test_inactive_projection(void)
{
    struct application app={0};
    struct view home={VIEW_STRIP,1};
    app.pid=16288; actual=1;
    struct window w={.id=671,.application=&app,.strip_initialized=true,.strip_plane_scaled=true,
        .strip_world_x=735.4375,.strip_world_y=-1059,.strip_width=1758,.strip_height=1047};
    HWMDisplayPlane *p=&hwm_planes.plane[0];
    p->camera=(HWMPlaneCamera){5,-999,1}; p->kept=true;
    CGRect lost=CGRectMake(2207,351,352,210),correct=CGRectMake(742,-7,1758,1047);
    CGRect native=CGRectMake(191,38,1758,1047);
    HWMRecoveryPass pass={0};
    hwm_check_projection(&pass,&home,&w,10,lost,native);
    assert(w.strip_reveal_suspect_at==10 && !pass.repaired[0]);
    hwm_check_projection(&pass,&home,&w,10.5,correct,native);
    assert(!w.strip_reveal_suspect_at && !pass.repaired[0] && reads==1);
    w.strip_last_frame=CGRectNull;
    assert(hwm_reveal_due(&pass,&home,&w,10.6,correct,NULL));
    w.strip_last_frame=correct;
    hwm_check_projection(&pass,&home,&w,11,lost,native);
    protected_camera=true;
    hwm_check_projection(&pass,&home,&w,11.6,lost,native);
    assert(!pass.repaired[0] && !w.strip_transform_dirty);
    protected_camera=false; blocked=true;
    hwm_check_projection(&pass,&home,&w,12,lost,native);
    assert(!pass.repaired[0] && !w.strip_transform_dirty);
    blocked=false; hwm_check_projection(&pass,&home,&w,12.5,lost,native);
    assert(pass.repaired[0]==&home && !w.strip_transform_dirty && hwm_reveal_repairs==1 && live==28);
    assert(CGRectEqualToRect(sent,CGRectMake(742,-7,1,1)) && CGRectEqualToRect(w.strip_last_frame,correct));
    assert(transforms==1 && w.strip_last_offset==5 && w.strip_last_camera_y==-999);
    hwm_finish_recovery(&pass);
    assert(publications==1 && live==28 && p->camera.y==-999 && w.strip_world_x==735.4375);
    pass=(HWMRecoveryPass){0};
    p->camera.scale=.2; p->fit=true;
    assert(!hwm_reveal_due(&pass,&home,&w,16,CGRectMake(158,41,352,209),NULL));
    assert(hwm_reveal_due(&pass,&home,&w,16,correct,NULL));
    p->camera.x=12000; w.strip_offscreen=true;
    assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL));
    p->camera.x=5; assert(hwm_reveal_due(&pass,&home,&w,16,lost,NULL));
    moving=true; assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL)); moving=false;
    hidden_tab=true; assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL)); hidden_tab=false;
    p->visible=false; assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL)); p->visible=true;
    app.is_hidden=true; assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL)); app.is_hidden=false;
    w.flags=WINDOW_MINIMIZE; assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL)); w.flags=0;
    w.strip_native_resize_pending=true; w.strip_native_resize_until=17;
    assert(!hwm_reveal_due(&pass,&home,&w,16,lost,NULL));
    assert(hwm_reveal_due(&pass,&home,&w,18,lost,NULL));
    // A stale id, incomplete handoff or in-flight operation cannot be touched.
    hwm_check_projection(&pass,&home,&w,18,lost,native);
    reused=true; hwm_check_projection(&pass,&home,&w,19,lost,native); reused=false;
    actual=28; hwm_check_projection(&pass,&home,&w,20,lost,native); actual=1;
    busy=true; hwm_check_projection(&pass,&home,&w,21,lost,native); busy=false;
    hwm_nav_pending=true; hwm_check_projection(&pass,&home,&w,22,lost,native); hwm_nav_pending=false;
    hwm_check_projection(&pass,&home,&w,23,lost,CGRectZero);
    assert(!pass.repaired[0] && transforms==1 && w.strip_offscreen);
    // Neither a dropped transform nor a failed reveal may publish a hit.
    send_ok=false; hwm_check_projection(&pass,&home,&w,24,lost,native); send_ok=true;
    assert(w.strip_offscreen && w.strip_transform_dirty && !pass.repaired[0] && transforms==2);
    hwm_check_projection(&pass,&home,&w,25,lost,native);
    assert(transforms==2);
    reveal_ok=false; hwm_check_projection(&pass,&home,&w,26,lost,native); reveal_ok=true;
    assert(w.strip_offscreen && !pass.repaired[0] && transforms==3);
    commit_ok=false; hwm_check_projection(&pass,&home,&w,28,lost,native); commit_ok=hwm_backend_ok=true;
    assert(w.strip_transform_dirty && !pass.repaired[0] && transforms==4);
    // Retry even if the primary rectangle landed but the rest did not.
    assert(hwm_reveal_due(&pass,&home,&w,29,CGRectMake(158,41,352,209),NULL));
    native.size.width/=2;
    hwm_check_projection(&pass,&home,&w,30,lost,native);
    assert(!w.strip_offscreen && pass.repaired[0] && !w.strip_transform_dirty && transforms==5);
    assert(fabs(sent.size.width-.4)<1e-6 && fabs(sent.size.height-.2)<1e-6);
    assert(w.strip_last_plane_scale==.2 && w.strip_last_frame.size.width==1758);
    hwm_finish_recovery(&pass);
    assert(publications==2 && live==28 && !batch);
    // The live plane still repairs through its own renderer.
    home.sid=28; actual=28; w.strip_world_x=1215; w.strip_world_y=-27;
    pass=(HWMRecoveryPass){0};
    int was=wakes;
    hwm_check_projection(&pass,&home,&w,33,lost,native);
    hwm_check_projection(&pass,&home,&w,34,lost,native);
    assert(wakes==was+1 && w.strip_transform_dirty && transforms==5 && !pass.repaired[1]);
}
static void test_ownership(void)
{
    struct application app={0};
    struct window w={.id=671,.application=&app,.strip_initialized=true,.strip_plane_display=2,.strip_plane_scaled=true};
    struct view owner={VIEW_STRIP,28};
    // The listing must not claim a temporarily ownerless tile first.
    w.strip_ordered_out=true;
    assert(horizontal_keep_plane_owner(&w,NULL,1) && !horizontal_keep_plane_owner(&w,NULL,28));
    assert(!horizontal_keep_plane_owner(&w,NULL,55));
    w.strip_ordered_out=false;
    assert(horizontal_keep_plane_owner(&w,NULL,1));
    hwm_planes.plane[1].visible=false;
    assert(!horizontal_keep_plane_owner(&w,NULL,1));
    hwm_planes.plane[1].visible=true;
    hwm_planes.plane[1].retiring=true;
    w.strip_plane_scaled=false;
    assert(horizontal_keep_plane_owner(&w,&owner,1) && !moves);
    w.strip_plane_scaled=true;
    assert(horizontal_keep_plane_owner(&w,&owner,1) && !moves);
    hwm_planes.plane[1].retiring=false;
    // Home list misses the tile. A stale list on the laptop then sees it.
    assert(horizontal_keep_plane_owner(&w,&owner,0));
    assert(actual==28 && moves==1 && wakes==1 && w.strip_transform_dirty);
    assert(horizontal_keep_plane_owner(&w,&owner,1) && moves==1);
    // Scan the laptop first, with a failed move. Keep the same owner.
    clock_now+=2; move_ok=false; actual=1;
    assert(horizontal_keep_plane_owner(&w,&owner,1) && actual==1 && moves==2);
    assert(horizontal_keep_plane_owner(&w,&owner,0) && moves==2);
    uint64_t sid=1;
    assert(!hwm_planes_return_home(&w,&sid) && sid==1);
    move_ok=true; clock_now+=2;
    assert(hwm_planes_return_home(&w,&sid) && sid==28 && actual==28 && moves==3);
    // Drag handoff owns both membership and the eventual destination.
    actual=1; clock_now+=2; hwm_drag_window=w.id;
    assert(horizontal_keep_plane_owner(&w,&owner,1) && moves==3);
    hwm_drag_window=0; w.strip_plane_display=1;
    assert(!horizontal_keep_plane_owner(&w,&owner,1));
    w.strip_plane_display=2; w.flags=WINDOW_FULLSCREEN;
    assert(!horizontal_keep_plane_owner(&w,&owner,1));
    w.flags=WINDOW_MINIMIZE; assert(!horizontal_keep_plane_owner(&w,&owner,1));
    w.flags=0; actual=55; assert(!horizontal_keep_plane_owner(&w,&owner,0));
    hwm_planes.count=1;
    assert(!horizontal_keep_plane_owner(&w,&owner,1));
    sid=1; assert(hwm_planes_return_home(&w,&sid) && sid==1 && moves==3);
    hwm_planes.count=2;
}
int main(void)
{
    test_ownership();
    test_inactive_projection();
    puts("Display ownership and recovery passed.");
}
