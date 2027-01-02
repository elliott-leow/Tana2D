/* Native fullscreen hand-off (src/plane_fullscreen.m), with WindowServer,
 * Accessibility and the plane replaced by a small model. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <string.h>

enum { WINDOW_FULLSCREEN=0x02 };
enum { VIEW_STRIP=4 };
typedef enum { HWM_PLANE_INTERRUPT_UNMANAGE, HWM_PLANE_INTERRUPT_FULLSCREEN } HWMPlaneInterruptReason;
struct view { int layout; uint64_t sid; };
struct application { int pid; };
struct window {
    uint32_t id; AXUIElementRef ref; uint8_t flags; CGRect frame; struct application *application;
    double strip_world_x,strip_world_y,strip_width,strip_height,strip_native_resize_until,strip_added;
    bool strip_size_pending,strip_native_resize_pending,strip_native_move_pending,strip_native_move_confirmed,strip_transform_dirty,strip_full_width;
    bool strip_fullscreen_away,strip_fullscreen_probe,strip_placed,strip_initialized;
    CGRect strip_fullscreen_world; CGSize strip_fullscreen_checked;
    uint32_t strip_plane_display;
};

/* The model: three windows on a 1710x1112 display, plane Space 1. */
enum { TEST_WINDOWS=12 };
static struct window windows[TEST_WINDOWS], replacement;
static CGRect bounds[TEST_WINDOWS];
static uint64_t spaces[TEST_WINDOWS];
static bool ax_fullscreen[TEST_WINDOWS],ax_settable[TEST_WINDOWS],managed[TEST_WINDOWS];
static int active_windows=3; static bool use_replacement,move_ok=true,change_during_ax,ax_fails;
static int ax_queries,ax_sets,aborts,resets,untiles,retiles,layouts,cancels,menus;
static CFBooleanRef ax_set_value;
static NSString *last_hud;
/* Spaces: 1 the plane's desktop, 5 another desktop, 7 native fullscreen. */
static struct view plane={VIEW_STRIP,1};
static struct application app={42};
static uint64_t hwm_space=1;
static bool plane_visible=true,hwm_ready=true;
static _Atomic bool hwm_plane_hidden;
static double clock_now=100;
static struct { uint32_t focused_window_id; int window; } g_window_manager;
static struct { int front_pid; } g_process_manager;
static struct { struct window *window; } g_mouse_state;
#include "../src/plane_displays.h"
static HWMDisplayPlanes hwm_planes;
static bool hwm_planes_pointer_hidden;
static int transitions,activations,moves; static HWMPlaneCamera last_transition; static uint64_t moved_to;
static uint32_t hwm_preserve_focus_window; static double hwm_preserve_focus_until;
static int g_space_manager,g_connection;
static const CFStringRef kAXFullscreenAttribute=CFSTR("AXFullScreen");

static int index_of(uint32_t id) { return id>=1 && id<=TEST_WINDOWS ? (int)id-1 : -1; }
#define table_for(it,table,code) for(int table_i=0;table_i<active_windows;table_i++) { it=&windows[table_i]; code; }
static void window_set_flag(struct window *w,uint8_t f) { w->flags|=f; }
static void window_clear_flag(struct window *w,uint8_t f) { w->flags&=~f; }
static bool window_check_flag(struct window *w,uint8_t f) { return (w->flags&f)!=0; }
static struct window *window_manager_find_window(void *m,uint32_t id) { (void)m; int i=index_of(id); return i<0?NULL:use_replacement && id==1 ? &replacement : &windows[i]; }
static struct view *window_manager_find_managed_window(void *m,struct window *w) { (void)m; return managed[w->id-1]?&plane:NULL; }
static void window_manager_remove_managed_window(void *m,uint32_t id) { (void)m; managed[id-1]=false; }
static void window_manager_add_managed_window(void *m,struct window *w,struct view *v) { (void)m; managed[w->id-1]=v!=NULL; }
static void space_manager_untile_window(struct view *v,struct window *w) { (void)v; (void)w; ++untiles; }
// Never the fullscreen Space: tiled there, a window was lost from the plane.
static struct view *space_manager_tile_window_on_space(void *sm,struct window *w,uint64_t sid) { (void)sm; (void)w; assert(sid==hwm_space); ++retiles; return &plane; }
static bool space_is_user(uint64_t sid) { return sid && sid!=7; }
static bool space_is_fullscreen(uint64_t sid) { return sid==7; }
static bool scripting_addition_move_window_to_space(uint64_t sid,uint32_t wid) { ++moves; moved_to=sid; if(move_ok) spaces[wid-1]=sid; return move_ok; }
static bool minimized[TEST_WINDOWS];
static bool window_manager_should_manage_window(struct window *w) { return !window_check_flag(w,WINDOW_FULLSCREEN) && !minimized[w->id-1]; }
static uint64_t window_space(uint32_t id) { return spaces[id-1]; }
static bool space_is_visible(uint64_t sid) { return sid==hwm_space ? plane_visible : !plane_visible; }
static bool hwm_window_left_strip(struct window *w) { return hwm_space && window_space(w->id)!=hwm_space; }
static CGError SLSGetWindowBounds(int c,uint32_t id,CGRect *out) { (void)c; *out=bounds[id-1]; return kCGErrorSuccess; }
static bool window_is_fullscreen(struct window *w) { ++ax_queries; if(change_during_ax) bounds[w->id-1].size=CGSizeMake(1710,1112); return ax_fullscreen[w->id-1]; }
static AXError mock_copy(AXUIElementRef e,CFStringRef a,CFTypeRef *value) {
    (void)a; int i=(int)(intptr_t)e-1; ++ax_queries;
    if(change_during_ax) bounds[i].size=CGSizeMake(1710,1112);
    if(ax_fails) return kAXErrorCannotComplete;
    *value=CFRetain(ax_fullscreen[i] ? kCFBooleanTrue : kCFBooleanFalse); return kAXErrorSuccess;
}
static AXError mock_settable(AXUIElementRef e,CFStringRef a,Boolean *out) { (void)a; *out=ax_settable[(int)(intptr_t)e-1]; return kAXErrorSuccess; }
static AXError mock_set(AXUIElementRef e,CFStringRef a,CFTypeRef v) { (void)a; ++ax_sets; ax_set_value=(CFBooleanRef)v; ax_fullscreen[(int)(intptr_t)e-1]=CFBooleanGetValue(v); return kAXErrorSuccess; }
#define AXUIElementIsAttributeSettable mock_settable
#define AXUIElementSetAttributeValue mock_set
#define AXUIElementCopyAttributeValue mock_copy
static CGError mock_displays(CGPoint p,uint32_t max,CGDirectDisplayID *out,uint32_t *count) { (void)max; *count=CGRectContainsPoint(CGRectMake(0,0,1710,1112),p)?1:0; if(*count) *out=1; return kCGErrorSuccess; }
static CGRect mock_display_bounds(CGDirectDisplayID d) { (void)d; return CGRectMake(0,0,1710,1112); }
#define CGGetDisplaysWithPoint mock_displays
#define CGDisplayBounds mock_display_bounds
static void hwm_plane_abort_interaction(struct window *w,HWMPlaneInterruptReason r) { (void)w; assert(r==HWM_PLANE_INTERRUPT_FULLSCREEN); ++aborts; }
static bool hwm_plane_reset_transform(struct window *w) { (void)w; ++resets; return true; }
static bool hwm_view_live(struct view *v) { return v==&plane; }
static bool hwm_planes_switchable(bool force) { (void)force; return true; }
static void hwm_planes_activate(int index) { (void)index; ++activations; }
static double protected_until;
static bool hwm_middle_protects_camera(double now) { return now<protected_until; }
static bool hwm_plane_pointer_owned(void) { return false; }
static bool hwm_planes_hidden_now(void) { return (hwm_space && !space_is_visible(hwm_space)) || hwm_planes_pointer_hidden; }
static void hwm_hover_reset(void) {}
static uint64_t hwm_planes_destination(struct window *w,uint64_t sid) { (void)w; (void)sid; return hwm_space; }
static CGRect hwm_bounds(struct view *v) { (void)v; return CGRectMake(0,38,1710,1074); }
static HWMPlanePoint hwm_plane_frame_target(struct view *v,struct window *w,CGSize size) {
    (void)v;
    HWMPlaneRect r={w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
    return hwm_plane_explicit_camera(r,r,size.width,size.height);
}
static void hwm_plane_transition_to(struct view *v,double x,double y,double scale,bool animate) { assert(v==&plane && animate); ++transitions; last_transition=(HWMPlaneCamera){x,y,scale}; }
static void hwm_layout(struct view *v,bool animate) { (void)v; (void)animate; ++layouts; }
static void hwm_wake(void) {}
static double hwm_now(void) { return clock_now; }
static void hwm_workspace_cancel(void) { ++cancels; }
static void hwm_menu_status(void) { ++menus; }
static void hwm_hud(NSString *text) { last_hud=text; }
static void debug(const char *format,...) { (void)format; }
#include "../src/plane_fullscreen.m"

static void reset(void)
{
    for(int i=0;i<TEST_WINDOWS;i++) {
        windows[i]=(struct window){.id=(uint32_t)i+1,.ref=(AXUIElementRef)(intptr_t)(i+1),.application=&app,
            .strip_world_x=400.0*i,.strip_world_y=20,.strip_width=500,.strip_height=600,.strip_placed=true,.strip_initialized=true};
        bounds[i]=CGRectMake(12+520*i,51,500,600); spaces[i]=1; ax_fullscreen[i]=false; ax_settable[i]=true; managed[i]=true; minimized[i]=false;
    }
    ax_queries=ax_sets=aborts=resets=untiles=retiles=layouts=cancels=menus=0;
    active_windows=3; use_replacement=false; move_ok=true; change_during_ax=false; ax_fails=false;
    transitions=activations=moves=0; moved_to=0; g_process_manager.front_pid=0; g_mouse_state.window=NULL;
    hwm_planes=(HWMDisplayPlanes){.count=1,.display_count=1}; hwm_planes.plane[0]=(HWMDisplayPlane){.display=1,.space=1,.frame={0,0,1710,1112},.camera={0,0,1}};
    hwm_planes_pointer_hidden=false;
    hwm_fullscreen_probe_count=0; plane_visible=true; atomic_store(&hwm_plane_hidden,false); last_hud=nil;
    g_window_manager.focused_window_id=1;
}

/* Entering: the tile leaves the plane at once and keeps its world rect. */
static void test_enter(void)
{
    reset();
    struct window *w=&windows[0];
    // An ordinary resize never asks the application about fullscreen.
    bounds[0].size=CGSizeMake(640,700);
    assert(!hwm_fullscreen_began(w,&plane) && ax_queries==0 && managed[0]);
    // The green button: a display-sized frame (below a notch) that reports fullscreen.
    bounds[0]=CGRectMake(0,38,1710,1074); ax_fullscreen[0]=true;
    assert(hwm_fullscreen_began(w,&plane));
    assert(ax_queries==1 && !managed[0] && untiles==1 && aborts==1 && resets==1);
    assert(window_check_flag(w,WINDOW_FULLSCREEN) && w->strip_fullscreen_away);
    assert(CGRectEqualToRect(w->strip_fullscreen_world,CGRectMake(0,20,500,600)));
    assert(CGRectEqualToRect(w->frame,bounds[0])); // The engine sees leaving as a change.
    // Its later notifications are not the plane's.
    assert(!hwm_fullscreen_began(w,window_manager_find_managed_window(NULL,w)));
    // A tile that has moved to the fullscreen Space is asked even before
    // its frame reaches display size.
    struct window *v=&windows[1]; spaces[1]=7; ax_fullscreen[1]=true;
    assert(hwm_fullscreen_began(v,&plane) && !managed[1]);
}

/* The renderers never adopt a fullscreen frame as the tile's size, and an
 * ordinary display-sized window is asked once and then adopted. */
static void test_renderer_probe(void)
{
    reset();
    struct window *w=&windows[0];
    assert(hwm_fullscreen_frame_adoptable(w,CGRectMake(12,51,900,700)) && !hwm_fullscreen_probe_count);
    assert(hwm_fullscreen_frame_adoptable(w,CGRectMake(4000,38,1710,1074)) && !hwm_fullscreen_probe_count);
    // A saturated probe queue cannot authorize an unverified frame.
    hwm_fullscreen_probe_count=8;
    assert(!hwm_fullscreen_frame_adoptable(w,CGRectMake(0,38,1710,1074)) && !w->strip_fullscreen_probe);
    hwm_fullscreen_probe_count=0;
    // Zoomed with Option and the green button: as large as fullscreen, but windowed.
    CGRect zoomed=CGRectMake(0,38,1710,1074); bounds[0]=zoomed;
    assert(!hwm_fullscreen_frame_adoptable(w,zoomed) && hwm_fullscreen_probe_count==1 && w->strip_fullscreen_probe);
    assert(!hwm_fullscreen_frame_adoptable(w,zoomed) && hwm_fullscreen_probe_count==1); // Queued once.
    assert(ax_queries==0); // No Accessibility inside a frame.
    hwm_fullscreen_probe_drain();
    assert(ax_queries==1 && managed[0] && !w->strip_fullscreen_probe);
    assert(hwm_fullscreen_frame_adoptable(w,zoomed) && !hwm_fullscreen_probe_count);
    assert(!hwm_fullscreen_began(w,&plane) && ax_queries==1); // Known windowed size: not asked again.
    // The same tile then entering fullscreen is still caught once it leaves the Space.
    spaces[0]=7; ax_fullscreen[0]=true;
    assert(hwm_fullscreen_began(w,&plane) && ax_queries==2 && !managed[0]);
    // A fullscreen frame met first by the renderer leaves at the drain.
    struct window *v=&windows[1]; bounds[1]=zoomed; ax_fullscreen[1]=true;
    assert(!hwm_fullscreen_frame_adoptable(v,zoomed));
    hwm_fullscreen_probe_drain();
    assert(!managed[1] && v->strip_fullscreen_away && v->strip_width==500 && v->strip_height==600);
}

static void test_deferred_and_stale_probe(void)
{
    reset(); struct window *w=&windows[0];
    hwm_fullscreen_defer(w); hwm_fullscreen_defer(w);
    assert(hwm_fullscreen_probe_count==1 && !ax_queries); // No server or AX call.
    hwm_fullscreen_probe_drain();
    assert(!ax_queries && !w->strip_fullscreen_probe); // A small window needs no AX.

    CGRect zoomed=CGRectMake(0,38,1710,1074); bounds[0]=zoomed;
    assert(!hwm_fullscreen_frame_adoptable(w,zoomed));
    ax_fails=true; hwm_fullscreen_probe_drain(); ax_fails=false;
    assert(!hwm_fullscreen_checked_size(w,zoomed.size));
    assert(!hwm_fullscreen_frame_adoptable(w,zoomed));
    change_during_ax=true; hwm_fullscreen_probe_drain(); change_during_ax=false;
    assert(ax_queries==2 && !hwm_fullscreen_checked_size(w,bounds[0].size));
    ax_fullscreen[0]=true; // The new size was never verified.
    assert(!hwm_fullscreen_frame_adoptable(w,bounds[0]));
    hwm_fullscreen_probe_drain(); assert(w->strip_fullscreen_away && ax_queries==3);

    reset(); w=&windows[0]; bounds[0]=zoomed;
    assert(!hwm_fullscreen_frame_adoptable(w,zoomed));
    replacement=*w; replacement.strip_fullscreen_probe=true; use_replacement=true;
    hwm_fullscreen_probe_drain();
    assert(!ax_queries && replacement.strip_fullscreen_probe); // Old ID is not the new object.
}

static void test_sweep_fairness_and_transfer_failure(void)
{
    reset(); hwm_fullscreen_sweep(); // Reset the sweep cursor with no away windows.
    active_windows=TEST_WINDOWS;
    for(int i=0;i<TEST_WINDOWS;i++) {
        windows[i].strip_fullscreen_away=true; managed[i]=false;
        spaces[i]=i<8 ? 7 : 1;
    }
    hwm_fullscreen_sweep();
    assert(!managed[8] && !managed[11]);
    hwm_fullscreen_sweep();
    for(int i=8;i<TEST_WINDOWS;i++) assert(managed[i] && !windows[i].strip_fullscreen_away);

    reset(); struct window *w=&windows[0]; managed[0]=false;
    w->strip_fullscreen_away=true; window_set_flag(w,WINDOW_FULLSCREEN); spaces[0]=5;
    move_ok=false; assert(!hwm_fullscreen_return(w));
    assert(!managed[0] && w->strip_fullscreen_away && window_check_flag(w,WINDOW_FULLSCREEN) && !retiles);
    move_ok=true; assert(hwm_fullscreen_return(w));
    assert(managed[0] && !w->strip_fullscreen_away && spaces[0]==1 && retiles==1);

    // A stale exit notification must not restore an already retiled window
    // while it has re-entered fullscreen or is still on the fullscreen Space.
    reset(); w=&windows[0]; w->strip_fullscreen_away=true;
    spaces[0]=7; horizontal_fullscreen_returning(w);
    assert(w->strip_fullscreen_away && !transitions);
    spaces[0]=1; ax_fullscreen[0]=true; horizontal_fullscreen_returning(w);
    assert(w->strip_fullscreen_away && !transitions);
    ax_fails=true; horizontal_fullscreen_returning(w); ax_fails=false;
    assert(w->strip_fullscreen_away && !transitions);
    ax_fullscreen[0]=false; w->strip_fullscreen_checked=CGSizeMake(1710,1074);
    horizontal_fullscreen_returning(w);
    assert(!w->strip_fullscreen_away && CGSizeEqualToSize(w->strip_fullscreen_checked,CGSizeZero));
}

/* Leaving: the tile returns to its world rect at the restored size. */
static void test_exit(void)
{
    reset();
    struct window *w=&windows[0];
    bounds[0]=CGRectMake(0,38,1710,1074); ax_fullscreen[0]=true; spaces[0]=7;
    assert(hwm_fullscreen_began(w,&plane));
    w->strip_world_x=-9999; w->strip_width=1710; // Whatever happened meanwhile.
    // The engine re-tiles it after its exit resize, then hands it back.
    ax_fullscreen[0]=false; spaces[0]=1; window_clear_flag(w,WINDOW_FULLSCREEN); managed[0]=true;
    horizontal_fullscreen_exited(w);
    assert(!w->strip_fullscreen_away && w->strip_world_x==0 && w->strip_world_y==20 && w->strip_width==500 && w->strip_height==600);
    assert(w->strip_native_resize_pending && w->strip_native_resize_until>clock_now && w->strip_transform_dirty);
    // Focused: the camera shows it at 100%, centred, as Return to window does.
    assert(transitions==1 && last_transition.scale==1 && layouts>=2);
    assert(last_transition.x==(500-1710)*.5 && last_transition.y==20-(1074-600)*.5 && hwm_preserve_focus_window==1);
    horizontal_fullscreen_exited(w); assert(transitions==1); // Once only.

    // A delayed exit still restores the tile, without interrupting a recent pan.
    w->strip_fullscreen_away=true; protected_until=clock_now+.4;
    horizontal_fullscreen_exited(w);
    assert(!w->strip_fullscreen_away && transitions==1 && !activations);
    w->strip_fullscreen_away=true; clock_now+=.41;
    horizontal_fullscreen_exited(w);
    assert(transitions==2); protected_until=0;

    // The exit notification read fullscreen still: the sweep finds it back.
    reset(); w=&windows[1]; g_window_manager.focused_window_id=1;
    bounds[1]=CGRectMake(0,38,1710,1074); ax_fullscreen[1]=true; spaces[1]=7;
    assert(hwm_fullscreen_began(w,&plane));
    hwm_fullscreen_sweep(); assert(!managed[1] && w->strip_fullscreen_away); // Still in fullscreen.
    spaces[1]=1; ax_fullscreen[1]=false; bounds[1]=CGRectMake(532,51,500,600);
    hwm_fullscreen_sweep();
    assert(managed[1] && retiles==1 && !w->strip_fullscreen_away && !window_check_flag(w,WINDOW_FULLSCREEN));
    assert(w->strip_world_x==400 && transitions==0); // Not focused: the camera stays.
}

/* The reported bug: the exit resize arrives while the window is still on
 * the fullscreen Space. It used to be tiled there, a Space with no plane,
 * and was never on the plane again. Now it waits until it lands. */
static void test_exit_before_landing(void)
{
    reset();
    struct window *w=&windows[0];
    bounds[0]=CGRectMake(0,38,1710,1074); ax_fullscreen[0]=true; spaces[0]=7;
    assert(hwm_fullscreen_began(w,&plane) && !managed[0]);
    // WINDOW_RESIZED: the attribute reads windowed, the Space is still 7.
    ax_fullscreen[0]=false; window_clear_flag(w,WINDOW_FULLSCREEN);
    horizontal_fullscreen_returning(w);
    assert(!managed[0] && retiles==0 && w->strip_fullscreen_away); // Not tiled on Space 7.
    hwm_fullscreen_sweep(); assert(!managed[0] && w->strip_fullscreen_away);
    // The animation ends on the plane's desktop: the sweep returns it to its place.
    spaces[0]=1; bounds[0]=CGRectMake(12,51,500,600);
    hwm_fullscreen_sweep();
    assert(managed[0] && retiles==1 && !w->strip_fullscreen_away && w->strip_world_x==0 && w->strip_world_y==20);
    assert(transitions==1); // Focused: brought into view.

    // macOS put it on another desktop: it goes back to the plane's.
    reset(); w=&windows[1]; g_process_manager.front_pid=42; // Its application is in front.
    bounds[1]=CGRectMake(0,38,1710,1074); ax_fullscreen[1]=true; spaces[1]=7;
    assert(hwm_fullscreen_began(w,&plane));
    ax_fullscreen[1]=false; spaces[1]=5; window_clear_flag(w,WINDOW_FULLSCREEN);
    horizontal_fullscreen_returning(w);
    assert(managed[1] && moves==1 && moved_to==1 && spaces[1]==1 && w->strip_world_x==400 && transitions==1);

    // Minimized meanwhile: nothing to return, and nothing is kept waiting.
    reset(); w=&windows[2];
    bounds[2]=CGRectMake(0,38,1710,1074); ax_fullscreen[2]=true; spaces[2]=7;
    assert(hwm_fullscreen_began(w,&plane));
    ax_fullscreen[2]=false; spaces[2]=1; minimized[2]=true;
    hwm_fullscreen_sweep();
    assert(!managed[2] && !w->strip_fullscreen_away && retiles==0);
}

/* A window already fullscreen when Tana2D started was never a tile. */
static void test_exit_never_tiled(void)
{
    reset();
    struct window *w=&windows[0];
    managed[0]=false; w->strip_initialized=false; w->strip_placed=true; spaces[0]=1;
    horizontal_fullscreen_returning(w);
    // Placed as a new window is, in view: not at a world origin it never had.
    assert(managed[0] && !w->strip_placed && w->strip_added>0 && !w->strip_fullscreen_away);
    // One with a place in the saved layout goes back to it.
    reset(); w=&windows[1]; managed[1]=false; spaces[1]=1; w->strip_world_x=-300;
    horizontal_fullscreen_returning(w);
    assert(managed[1] && w->strip_placed && w->strip_world_x==-300 && !w->strip_fullscreen_away);
}

/* While the fullscreen Space is in front, gestures and the pointer are
 * macOS's; tiles found on it are handed off; coming back restores both. */
static void test_space_change(void)
{
    reset();
    spaces[2]=7; ax_fullscreen[2]=true; plane_visible=false;
    hwm_fullscreen_space_changed();
    assert(atomic_load(&hwm_plane_hidden) && cancels==1 && menus==1);
    assert(!managed[2] && windows[2].strip_fullscreen_away && managed[0] && managed[1]);
    hwm_fullscreen_space_changed(); assert(cancels==1); // Entering is noted once.
    spaces[2]=1; ax_fullscreen[2]=false; plane_visible=true;
    hwm_fullscreen_space_changed();
    assert(!atomic_load(&hwm_plane_hidden) && managed[2] && !windows[2].strip_fullscreen_away);
    // A missed Space notification is corrected by the sweep.
    plane_visible=false; hwm_fullscreen_sweep(); assert(atomic_load(&hwm_plane_hidden));
    plane_visible=true; hwm_fullscreen_sweep(); assert(!atomic_load(&hwm_plane_hidden));
    // With two displays: the pointer over one showing fullscreen hides the plane from input.
    int before=cancels;
    hwm_planes_pointer_hidden=true; hwm_fullscreen_space_changed();
    assert(atomic_load(&hwm_plane_hidden) && cancels==before+1);
    hwm_planes_pointer_hidden=false; hwm_fullscreen_space_changed();
    assert(!atomic_load(&hwm_plane_hidden));
}

/* F11 toggles the focused window like its green button. */
static void test_toggle(void)
{
    reset();
    hwm_fullscreen_toggle();
    assert(ax_sets==1 && ax_set_value==kCFBooleanTrue && ax_fullscreen[0] && resets==1);
    hwm_fullscreen_toggle();
    assert(ax_sets==2 && ax_set_value==kCFBooleanFalse && !ax_fullscreen[0]);
    ax_settable[0]=false; hwm_fullscreen_toggle();
    assert(ax_sets==2 && [last_hud isEqual:@"This window has no full screen mode"]);
    g_window_manager.focused_window_id=0; hwm_fullscreen_toggle();
    assert(ax_sets==2 && [last_hud isEqual:@"No window to make full screen"]);
}

int main(void)
{
    @autoreleasepool {
        test_enter(); test_renderer_probe(); test_deferred_and_stale_probe(); test_sweep_fairness_and_transfer_failure(); test_exit(); test_exit_before_landing(); test_exit_never_tiled();
        test_space_change(); test_toggle();
        puts("plane fullscreen tests passed");
    }
    return 0;
}
