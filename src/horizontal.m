/* Tana2D. MIT license; see LICENSE. */
#include <math.h>
#include <stdatomic.h>
#include "strip_geometry.h"
#include "plane_geometry.h"
#include "plane_budget.h"
#include "plane_order.h"
#include "strip_columns.h"
#include "focus_policy.h"
#include "plane_click_runtime.h"
#include "window_overview.m"
#include "tana_config.m"
#include "strip_workflow.h"

extern struct window_manager g_window_manager;
extern struct space_manager g_space_manager;
extern struct mouse_state g_mouse_state;
extern struct event_loop g_event_loop;
extern volatile bool __pending_gesture;
extern volatile uint64_t __last_gesture_time;

static _Atomic bool hwm_ready, hwm_paused;
static double hwm_screen_stamp=-10; // Usable-screen cache; reset whenever the display, Dock or menu bar reports a change.
static _Atomic unsigned hwm_workspace_frame_epoch; // The visible-frame cache (plane_controls.m); bumped with that reset.
static bool hwm_backend_ok = true;
/* The live plane's Space. With several displays each has a plane of its own
 * (plane_displays.m); this is the one whose camera the globals below hold. */
static uint64_t hwm_space;
#include "plane_displays.h"
static HWMDisplayPlanes hwm_planes;
static void hwm_planes_refresh(void);
static void hwm_plane_border_displays_changed(void);
static bool hwm_planes_make_live(struct view *view);
static bool hwm_planes_spills(CGRect frame);
static bool hwm_planes_overlaps_other(CGRect frame);
static CVDisplayLinkRef hwm_display_link;
static _Atomic bool hwm_ca_clock_running;
static _Atomic double hwm_ca_target_time;
static void hwm_ca_stop(void);
static void hwm_ca_rebind(void);
static dispatch_source_t hwm_fallback_timer;
static _Atomic bool hwm_suspended;
static _Atomic bool hwm_overview_active;
static _Atomic double hwm_overview_progress;
static _Atomic uint64_t hwm_overview_generation;
static _Atomic unsigned hwm_overview_window_count;
static void hwm_overview_tick(void);
static double hwm_vertical_last_progress;
static void hwm_start_clock(void);
static bool hwm_tick_pending, hwm_active;
static bool hwm_reconcile_pending;
static bool hwm_swiping; // Only accessed by the main-thread event tap.
static uint64_t hwm_swipe_time;
static bool hwm_keys[128];
static int hwm_spring_key=-1; // Event tap, paired by keycode even if modifiers change.
static double hwm_wheel_gain=1;
static void hwm_reconnect_forget(uint32_t wid);
static bool hwm_tab_click;
static double hwm_duration = 0.36; // Settle horizon of the tile springs.
static double hwm_scroll_omega = 22;
static double hwm_rubber; // Signed overscroll shown while a finger holds the strip past an end.
/* Finger reports and display refreshes are not in step: a frame can follow one
 * report, two, or none, so a steady swipe drawn straight from the latest
 * report advances in uneven steps. Each frame of a held swipe is instead drawn
 * where the fingers are at that frame, carried on from the latest report at
 * the speed they were moving, for no longer than about one report interval
 * (hwm_pan_lead_at, hwm_pinch_lead_at). */
/* How far past the newest report a frame may be drawn. The frame is shown at
 * the vsync the clock named, a whole refresh after the tick; a fixed 12 ms
 * covered that on a 120 Hz panel but left a 60 Hz panel's frames drawn for
 * a moment 5 to 10 ms before they appeared, so the strip trailed the fingers
 * by that much. One refresh plus a report interval's slack, bounded so a
 * reversal never overshoots by more than a frame or two of travel. */
static _Atomic double hwm_display_hz;
static double hwm_held_lead_max(void)
{
    double hz=hwm_display_hz, interval=hz>1 ? 1/hz : 1.0/60;
    return fmax(.012,fmin(.022,interval+.004));
}
#define HWMHeldLeadMax hwm_held_lead_max()
/* A speed is read from at least three reports spread over this long. The
 * first reports of a gesture often arrive bunched within a millisecond; a
 * line through two of them read as a huge speed, and the first frames of a
 * pinch leapt ahead of the fingers and then stood still while they caught up. */
static const double HWMHeldLeadSpan=.02;
/* The last few reports of the gesture in hand. Reports reach this process
 * bunched and late by varying amounts, so one report and its neighbour are a
 * poor measure of speed; a line through the last twentieth of a second is not. */
enum { HWM_HELD_SAMPLES=6 };
/* The plane's three-finger pan, resampled the same way on both axes. The
 * camera the gesture integrates is the latest report (hwm_pan_raw); each frame
 * is drawn at that plus how far the fingers have moved by the frame's vsync. */
static bool hwm_pan_raw_valid;
static double hwm_pan_raw_x,hwm_pan_raw_y;
static double hwm_pan_raw_handled; // When the last report was taken in, on the frame clock.
#include "plane_pan_resample.h"
static HWMPanResampler hwm_pan_resampler;
static HWMPanPresenter hwm_pan_presenter; // Reset with the resampler when a pan begins or ends.
static void hwm_pan_note(double time,double x,double y)
{
    if(!hwm_pan_resample_add(&hwm_pan_resampler,time,x,y)) {
        // Clock rebasing can coalesce timestamps. Preserve the newest actual
        // camera position rather than predicting from a superseded report.
        hwm_pan_resample_reset(&hwm_pan_resampler);
        hwm_pan_resample_add(&hwm_pan_resampler,time,x,y);
    }
}
static void hwm_pan_lead_at(double time,double *lead_x,double *lead_y)
{
    *lead_x=*lead_y=0;
    if(!hwm_pan_resampler.count) return;
    double hz=hwm_display_hz;
    HWMPanPosition position=hwm_pan_present(&hwm_pan_presenter,&hwm_pan_resampler,hwm_pan_raw_x,hwm_pan_raw_y,time,hz>1 ? 1/hz : 1.0/60);
    *lead_x=position.x-hwm_pan_raw_x; *lead_y=position.y-hwm_pan_raw_y;
}
/* When a trackpad report was made, rather than when this thread got to it. */
static double hwm_event_time(CGEventRef event,double now)
{
    double stamp=(double)CGEventGetTimestamp(event)/1e9;
    return stamp<=now && now-stamp<.05 ? stamp : now;
}
static int hwm_snap = 2; // 0 free, 1 column edges, 2 centre the nearest column
static double hwm_snap_threshold = .15; // Share of the way to the next column that commits a swipe to it.
static double hwm_swipe_gain = 1.15; // Strip travel per unit of finger travel.
static double hwm_pinch_gain = 1.35; // Zoom (in log scale) per unit of trackpad magnification.
static int hwm_focus_follow = 2; // After the strip is moved: 0 leave focus, 1 focus the window brought to the centre, 2 the one under the pointer.
static void hwm_focus_follow_to(struct view *view,double offset);
static _Atomic bool hwm_scroll_interrupt;
static bool hwm_settle_pending; // A wheel pan has no release event; settle when it goes quiet.
static uint32_t hwm_nav_window; // Keyboard navigation cursor; leads the reported focus.
static double hwm_nav_time;
static bool hwm_nav_pending;
static bool hwm_nav_automatic;
static void hwm_nav_flush(void);
static bool hwm_place(struct view *view,uint32_t source,uint32_t target,HStripPlacement placement,bool commit,CGRect *preview);
static NSString *hwm_terminal_command, *hwm_browser_command;
static double hwm_config_mtime;
static void hwm_config_poll(void);
static void hwm_alpha_sync(bool restore);
static _Atomic double hwm_motion_scale=1;
static double hwm_scroll_initial_velocity,hwm_scroll_current_velocity;
static bool hwm_release_velocity;
/* The x camera remains in view->strip_offset for compatibility with the
 * vendored manager.  The independent y camera makes the managed space a
 * plane; neither axis has an edge or a shelf boundary. */
static double hwm_plane_y, hwm_plane_y_from, hwm_plane_y_target, hwm_plane_y_start;
static double hwm_plane_y_initial_velocity, hwm_plane_y_current_velocity;
static bool hwm_plane_y_scrolling;
#include "plane_gesture.h"
#include "plane_pinch.h"
static HWMPlaneGesture hwm_plane_gesture;
/* Bare trackpad gestures are the one-handed default. Fn activation remains
 * opt-in; a contact sequence cannot be claimed halfway through. */
static _Atomic bool hwm_gesture_requires_fn=false;
static _Atomic bool hwm_workspace_browsing;
#include "plane_mouse.h"
static bool horizontal_mouse_mode(void) { return atomic_load(&hwm_mouse_mode); }
static void hwm_menu_status(void);
static _Atomic bool hwm_workspace_touch_owned;
static _Atomic bool hwm_native_touch_active;
static _Atomic bool hwm_native_input_active;
/* Set while another Space covers the plane's: an application in native
 * fullscreen. The plane cannot be seen then, so trackpad gestures and the
 * pointer belong to macOS and that application (swiping between Spaces,
 * pinching a page, Mission Control). Written by the event loop; read by the
 * event tap and the multitouch thread. See plane_fullscreen.m. */
static _Atomic bool hwm_plane_hidden;
static bool hwm_workspace_gesture_allowed(void)
{
    if(atomic_load(&hwm_plane_hidden)) return false;
    if(atomic_load(&hwm_native_input_active)) return false;
    CGEventFlags flags=CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState);
    return atomic_load(&hwm_workspace_browsing) || !atomic_load(&hwm_gesture_requires_fn) ||
        ((flags&kCGEventFlagMaskSecondaryFn) &&
         !(flags&(kCGEventFlagMaskCommand|kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|kCGEventFlagMaskShift)));
}
/* The two-finger pinch read from the raw contacts (plane_pinch.h). The
 * recogniser runs on the multitouch thread; what the event tap needs to know
 * is shared through these. hwm_contact_pinch_state: 0 no pair in hand, 1 a
 * pair still undecided, 2 zooming, 3 decided a scroll until it lifts,
 * 4 owned by a click/drag until every contact lifts.
 * hwm_contact_pinch_seen: when a pair was last reported, on this process's
 * clock. hwm_contact_pinch_system: when the system's recogniser last
 * reported a magnify while a pair was undecided; the contacts then zoom at
 * once, since the system only reports fingers moving against each other. */
static HWMPlanePinch hwm_contact_pinch;
static _Atomic int hwm_contact_pinch_state;
static _Atomic double hwm_contact_pinch_seen=-10;
static _Atomic double hwm_contact_pinch_system;
/* When a trackpad scroll (or its momentum) last reached an application: the
 * pair that lands just after is most likely its next stroke (plane_pinch.h). */
static _Atomic double hwm_native_scroll_seen=-10;
/* A two-finger pair that landed over an application's own content is that
 * application's (plane_pinch_zone.h): set while it is down, with when it was
 * last seen so the tail of its magnify events follows it. */
static _Atomic bool hwm_pinch_app_pair;
static _Atomic double hwm_pinch_app_seen=-10;
static bool hwm_pinch_pointer_app(void);
/* Fence queued samples when a native mouse interaction starts, including
 * drags on screenshot overlays and in apps that have no managed window. */
static _Atomic uint64_t hwm_pinch_interrupt_generation;
static _Atomic uint64_t hwm_pinch_interrupt_timestamp;
static uint64_t hwm_pinch_present_generation;
static void hwm_workspace_cancel(void)
{
    hwm_middle_cancel();
    atomic_store(&hwm_scroll_interrupt,true);
    atomic_store(&hwm_spring_active,false);
    hwm_click_history_reset();
    if(atomic_exchange(&hwm_workspace_browsing,false)) hwm_menu_status();
    atomic_store(&hwm_workspace_touch_owned,false);
    atomic_fetch_add(&hwm_pinch_interrupt_generation,1);
    atomic_store(&hwm_contact_pinch_system,0);
}

static bool hwm_pinch_button_down(void)
{
    return CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft) ||
           CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonRight) ||
           CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonCenter);
}
typedef struct {
    double time,delta; int phase; uint64_t generation;
    CGPoint pointer; bool has_pointer;
} HWMPlanePinchFrame;
static HWMPlaneCamera hwm_plane_pan_origin,hwm_scroll_pan_origin;
static bool hwm_plane_pan_release(struct view *view,HWMPlaneCamera start,HWMPlanePoint velocity);
static bool hwm_wheel_center(struct view *view,CGPoint pointer,HWMPlaneCamera *target);
static HWMPlaneVelocity hwm_plane_pan_velocity;
static HWMPlaneSelectionGesture hwm_selection_gesture;
static HWMPlaneTriPinch hwm_tri_pinch; // The three-finger zoom; see plane_gesture.h.
static double hwm_plane_scale=1;
static bool hwm_camera_animating,hwm_camera_wheel;
static uint64_t hwm_mouse_return_space;
static HWMPlaneCamera hwm_mouse_return_camera;
static HWMPlaneCamera hwm_place_now(struct view *view);
static void hwm_visit_place(struct view *view,HWMPlaneCamera point);
static HWMPlaneCamera hwm_camera_from,hwm_camera_target;
static double hwm_camera_start,hwm_camera_width,hwm_camera_height,hwm_camera_duration=.36;
// Progress per second the current transition started with (see hwm_plane_camera_launch).
static double hwm_camera_launch,hwm_camera_rate;
static _Atomic bool hwm_plane_selecting;
/* Browsing owns input; live app windows are always native and unscaled. */
#define HWM_NATIVE_ZOOM 1
#include "plane_input_guard.h"
#include "plane_history.h"
static HWMViewHistory *hwm_history_for(struct view *view);
static HWMViewHistory hwm_browse_history;
static double hwm_spring_began;
#include "plane_groups.h"
static HWMInputGuard hwm_input_guard;
static void hwm_snap_index_invalidate(void);
static void hwm_record_place(struct view *view);
static void hwm_drag_overview(struct view *view,bool enter);
static bool hwm_drag_overview_active;
static void hwm_agent_list(FILE *rsp);
static void hwm_go_to_window(uint32_t wid);
static double hwm_now(void);
static bool hwm_guarded(void) { return hwm_guard_active(&hwm_input_guard,hwm_now()); }
static bool hwm_zoom_workspace;
static uint32_t hwm_zoom_buttons;
static bool hwm_zoom_render_native(struct view *view,double now);
static void hwm_zoom_hover_tick(void);
static bool hwm_zoom_rest_focus_armed;
static double hwm_zoom_pinch_time=-1; // Last pinch sample; hover waits for the zoom to rest.
// The last pinch moved toward 100% at hwm_zoom_detent_point; see hwm_plane_zoom_detent.
static bool hwm_zoom_detent_armed;
static CGPoint hwm_zoom_detent_point;
static void hwm_zoom_rest_focus(struct view *view);
static void hwm_zoom_cancel_native(void);
static bool hwm_zoom_native_busy(uint32_t wid);
static bool hwm_zoom_wait_native(uint32_t wid);
static bool hwm_zoom_size_restoring(uint32_t wid);
static bool hwm_zoom_waiting_only; // See native_zoom.m.
static bool hwm_zoom_landing; // Native frames are still being placed after motion.
static bool hwm_plane_select_click;
static bool hwm_plane_pick_automatic;
static uint32_t hwm_plane_pick_window;
static CGPoint hwm_plane_pick_origin;
static void hwm_plane_pointer(CGEventType type,CGPoint point);
static bool hwm_plane_pan_press;
static void hwm_plane_pointer_finish(bool choose);
static void hwm_plane_pointer_release_at(CGPoint point,bool choose);
static void hwm_plane_transition_to(struct view *view,double x,double y,double scale,bool animate);
static bool hwm_plane_fit_active;
static bool hwm_magnetic_centering=false;
static bool hwm_auto_center=true,hwm_pan_momentum=true;
static double hwm_auto_center_radius=200;
static void hwm_plane_actual_size(struct view *view);
static void hwm_plane_arrange_grid(struct view *view);
static _Atomic bool hwm_pointer_focus=false;
static uint64_t hwm_frames, hwm_slow_frames, hwm_move_failures, hwm_resize_operations;
static _Atomic uint64_t hwm_key_actions;
static double hwm_max_frame_ms;
static double hwm_last_input;
static _Atomic uint32_t hwm_drag_window;
static CGPoint hwm_drag_point;
static double hwm_drag_tick_time;
static bool hwm_drag_camera_owned;
static bool hwm_plane_pointer_owned(void);
static HWMPlaneEdgePan hwm_drag_edge_pan;
static double hwm_drag_edge_panned_at=-10; // When a drag last moved the camera at the screen edge.
static bool hwm_drag_cancelled,hwm_drag_shadow;
/* Worst time per tick section since the last `profile-reset`, in ms. */
enum { HWM_PROF_DRAG, HWM_PROF_RENDER, HWM_PROF_EXTRAS, HWM_PROF_PREVIEW, HWM_PROF_FEEDBACK, HWM_PROF_TICK_DRAGGING, HWM_PROF_BORDER, HWM_PROF_RELEASE, HWM_PROF_HOVER, HWM_PROF_BORDER_PAINT, HWM_PROF_BORDER_SHAPE, HWM_PROF_COUNT };
static double hwm_prof[HWM_PROF_COUNT];
static uint64_t hwm_prof_drag_ticks, hwm_prof_drag_events;
static double hwm_now(void);
static double hwm_prof_mark(int slot,double since) { double t=hwm_now(), ms=(t-since)*1000; if(ms>hwm_prof[slot]) hwm_prof[slot]=ms; return t; }
/* Frame pacing, as opposed to frame cost: how long a tick waited to run after
 * the display asked for it, how often an animating strip missed a refresh, and
 * which other event-loop work held the frame thread up meanwhile. */
static uint64_t hwm_tick_posted;
static uint64_t hwm_tick_late, hwm_frames_dropped, hwm_stalls;
static double hwm_tick_latency_max_ms, hwm_tick_latency_total_ms, hwm_frame_gap_max_ms, hwm_stall_max_ms;
static const char *hwm_tick_reason="idle";
static double hwm_tick_previous; static bool hwm_tick_previous_active;
static double hwm_drawn_time; // When a frame was last actually drawn.
// Windows under the menu bar (menu_bar_underlap.m).
static double hwm_underlap_bar_stamp;
static void hwm_underlap_sync(struct view *view,double now,bool frame);
static int hwm_stall_type=-1;
// event_section_name and _ms of the longest stall, if one was named.
static const char *hwm_stall_section;
static double hwm_stall_section_ms;
// max_section: the slowest named section of the slowest event of the type.
static struct { uint64_t count; double total_ms, max_ms, max_section_ms; const char *max_section; } hwm_event_prof[64];
static const char *hwm_event_names[] = {
#define EVENT_TYPE_ENTRY(value) #value,
    EVENT_TYPE_LIST
#undef EVENT_TYPE_ENTRY
};
enum { HWM_FRAME_LOG=1024 };
static struct { double time, offset, tick_ms, latency_ms, camera_y, scale; } hwm_frame_log[HWM_FRAME_LOG];
static struct { double time, offset, arrival_time, handled_time; } hwm_input_log[HWM_FRAME_LOG];
static uint64_t hwm_frame_log_count, hwm_input_log_count;
static double hwm_helper_due; // When to run the helper's loader after a Dock restart; 0 for never.
/* Whether the strip's Space is the one on screen. Asking costs WindowServer
 * round trips on every frame; the answer changes only with the events that
 * reset hwm_space_visible_stamp, and is checked twice a second regardless. */
static double hwm_space_visible_stamp=-10;
static uint64_t hwm_space_visible_sid;
static bool hwm_space_visible;
static bool hwm_view_space_visible(struct view *view,double now)
{
    if(view->sid!=hwm_space_visible_sid || now-hwm_space_visible_stamp>.5) {
        hwm_space_visible_sid=view->sid; hwm_space_visible_stamp=now;
        hwm_space_visible=space_is_visible(view->sid);
    }
    return hwm_space_visible;
}
static uint64_t hwm_hover_geometry_epoch;
static bool horizontal_known_display(uint32_t did,uint64_t sid)
{
    if(!hwm_ready || hwm_paused || hwm_suspended || !did || !sid || hwm_planes.display_count<2) return false;
    int i=hwm_display_planes_for_display(&hwm_planes,did);
    return i>=0 && hwm_planes.plane[i].visible && hwm_planes.plane[i].space==sid;
}

static void horizontal_event_timed(int type,double ms)
{
    if(type>=APPLICATION_OBSERVED && type!=MOUSE_MOVED) ++hwm_hover_geometry_epoch;
    if(type<0 || type>=64) return;
    if((type>=DISPLAY_ADDED && type<=DISPLAY_CHANGED) || type==SPACE_CHANGED || type==DOCK_DID_RESTART || type==MENU_BAR_HIDDEN_CHANGED ||
       type==DOCK_DID_CHANGE_PREF || type==SYSTEM_WOKE) {
        hwm_screen_stamp=hwm_space_visible_stamp=hwm_underlap_bar_stamp=-10;
        atomic_fetch_add(&hwm_workspace_frame_epoch,1);
    }
    if((type>=DISPLAY_ADDED && type<=DISPLAY_CHANGED) || type==SPACE_CHANGED || type==SYSTEM_WOKE)
        dispatch_async(dispatch_get_main_queue(),^{ if(hwm_ready) hwm_ca_rebind(); });
    // DISPLAY_CHANGED alone can just mean focus crossed to another screen.
    if((type>=DISPLAY_ADDED && type<=DISPLAY_RESIZED) || type==SYSTEM_WOKE || type==DOCK_DID_RESTART)
        hwm_plane_border_displays_changed();
    // A display connected, disconnected or rearranged: one plane per display.
    if(((type>=DISPLAY_ADDED && type<=DISPLAY_CHANGED) || type==SYSTEM_WOKE) && hwm_ready && !hwm_paused &&
       !(type==DISPLAY_CHANGED && horizontal_known_display(g_display_manager.current_display_id,g_space_manager.current_space_id)))
        hwm_planes_refresh();
    // The helper went with the old Dock; give the new one a moment to come up.
    if(type==DOCK_DID_RESTART) hwm_helper_due=hwm_now()+1.5;
    ++hwm_event_prof[type].count; hwm_event_prof[type].total_ms+=ms;
    if(ms>hwm_event_prof[type].max_ms) {
        hwm_event_prof[type].max_ms=ms;
        hwm_event_prof[type].max_section=event_section_name; hwm_event_prof[type].max_section_ms=event_section_ms;
    }
    // Anything but a frame that takes this long while the strip is animating delays the next frame.
    if(type!=HORIZONTAL_TICK && ms>2 && hwm_tick_previous_active) {
        ++hwm_stalls;
        if(ms>hwm_stall_max_ms) { hwm_stall_max_ms=ms; hwm_stall_type=type; hwm_stall_section=event_section_name; hwm_stall_section_ms=event_section_ms; }
    }
}
static double hwm_tick_note(double now)
{
    uint64_t posted=__atomic_load_n(&hwm_tick_posted,__ATOMIC_RELAXED);
    double latency=posted ? (now-(double)posted/(double)read_os_freq())*1000 : 0;
    if(latency<0 || latency>1000) latency=0;
    hwm_tick_latency_total_ms+=latency;
    if(latency>4) ++hwm_tick_late;
    if(latency>hwm_tick_latency_max_ms) hwm_tick_latency_max_ms=latency;
    if(hwm_tick_previous_active) {
        double gap=(now-hwm_tick_previous)*1000;
        // A frame is dropped when the gap exceeds one and a half refresh
        // intervals of the panel actually driving the clock (60 or 120 Hz).
        double period=hwm_display_hz>1 ? 1000/hwm_display_hz : 1000/60.0;
        if(gap>period*1.5 && gap<1000) ++hwm_frames_dropped;
        if(gap<1000 && gap>hwm_frame_gap_max_ms) hwm_frame_gap_max_ms=gap;
    }
    hwm_tick_previous=now;
    return latency;
}
static CGPoint hwm_drag_move;
static bool hwm_drag_move_pending;
static _Atomic bool hwm_drag_native_moved;
static CGPoint hwm_drag_world_origin, hwm_drag_pointer_origin;
/* The held window's place in the world when the drag began. The origin above
 * comes from the pixel-snapped displayed frame (up to 0.5/zoom off): stable
 * for the grab, but too far off for split-group recognition and rollback. */
static CGPoint hwm_drag_world_start;
static double hwm_drag_camera_x, hwm_drag_camera_y, hwm_drag_scale;
static uint64_t hwm_drag_present_count;
static double hwm_drag_present_total_ms,hwm_drag_present_max_ms;
static _Atomic bool hwm_plane_pick_drag_queued;
static void hwm_drag_autoscroll(struct view *view,double now);
static bool hwm_tile_split_tick(struct view *view,double now);
static void hwm_cancel_drag(void);
static double hwm_focus_guard_time;
static CGPoint hwm_focus_guard_point;
static bool hwm_focus_guard;
static pid_t hwm_hover_pid;
static double hwm_hover_time;
static uint32_t hwm_close_source, hwm_close_target;
static double hwm_close_time;
static uint64_t hwm_close_space, hwm_close_generation;
static _Atomic uint64_t hwm_close_input;
static pid_t hwm_close_pid;
static bool hwm_close_tick(struct view *view,double now);
static uint32_t hwm_preserve_focus_window;
static uint32_t hwm_requested_focus; static double hwm_requested_focus_time; // See horizontal_expected_focus.
static double hwm_preserve_focus_until;
static uint32_t hwm_previous_focus;
static double hwm_previous_focus_time;
static CGRect hwm_preview_from, hwm_preview_target, hwm_preview_current;
static double hwm_preview_start;
static bool hwm_preview_visible;
static bool hwm_preview_hiding;
static double hwm_preview_alpha, hwm_preview_alpha_from, hwm_preview_alpha_start;
static bool hwm_preview_render(double now);
static void hwm_preview_hide(void);
static void hwm_preview_hide_immediately(void);
static double hwm_last_backend_retry;
static bool hwm_focus_after_scroll;
static volatile sig_atomic_t hwm_stop_requested;
static void hwm_shutdown(void);
static void hwm_save_state(void);
static bool hwm_state_pending;
static bool hwm_resume_load_state;
static void hwm_hold_focus(void);
static bool hwm_named_action(const char *name);
static TanaConfig *hwm_config;
static NSArray *hwm_width_presets(void);
static bool hwm_hot_reload=true;
static NSArray *hwm_config_problems;
static double hwm_overview_duration=.34, hwm_overview_dim=.38;
static void hwm_apply_app_rule(struct window *window);
static void hwm_apply_app_rule_now(struct window *window);
static void hwm_config_begin(void);
static struct window *hwm_tile(uint32_t wid);
static double hwm_rendered_offset, hwm_rendered_camera_y; // The camera of the frame last drawn.
static int hwm_shelf_limit(struct view *view);
static struct window_node *hwm_slot(struct window_node *node);
static void hwm_shelf_go(int target,bool focus);
static bool hwm_render_shelf_floats(struct view *view,double now);
static void hwm_ipc_layout(struct view *view);
static _Atomic int hwm_key_capture; // The next key press names a mark: 1 to set it, 2 to go to it.
static _Atomic uint64_t hwm_key_capture_time;
static bool hwm_mark_apply(int code,int mode);
static void hwm_attention_apps(NSArray *pids);
static void hwm_helper_reload(void);
static int hwm_helper_attempts;
static bool hwm_auto_pip=true;
static double hwm_center_target(struct view *view,struct window *w);
static void hwm_place_unplaced(struct view *view);
static struct window *hwm_action_window(void);
static void hwm_apply_rule(struct window *w,bool full,bool late);
static void hwm_focus_history_note(uint32_t wid); // plane_find.m
/* Repairs and finder use, reported by `strip status`; counted in the sweep,
 * the adoption pass, hwm_place_new and plane_find.m. */
static uint64_t hwm_adopt_asks,hwm_adopt_late_placed,hwm_alpha_repairs,hwm_reveal_repairs,hwm_alpha_resyncs,hwm_tidy_runs,hwm_find_jumps;

enum hwm_action { HWM_EVENT, HWM_MARK_CLICK, HWM_TOUCH_FRAME, HWM_PINCH_FRAME, HWM_PLANE_PICK, HWM_PLANE_RESIZE, HWM_PLANE_INTERRUPT, HWM_LEFT, HWM_RIGHT, HWM_MOVE_LEFT, HWM_MOVE_RIGHT,
                  HWM_FLOAT, HWM_FULL, HWM_CENTER, HWM_HOME, HWM_PAUSE, HWM_REFLOW, HWM_QUIT, HWM_CLOSE, HWM_TERMINAL, HWM_BROWSER,
                  HWM_MOVE_FIRST, HWM_MOVE_LAST, HWM_OVERVIEW_FILTER, HWM_OVERVIEW_DRAG, HWM_OVERVIEW_HIGHLIGHT, HWM_OVERVIEW, HWM_OVERVIEW_GESTURE, HWM_OVERVIEW_CANCEL, HWM_OVERVIEW_POINTER, HWM_OVERVIEW_KEY, HWM_CANCEL_DRAG, HWM_NAMED_ACTION, HWM_APPLY_RULE, HWM_TAB_SELECT, HWM_MARK_KEY, HWM_ATTENTION, HWM_APPLY_RULE_LATE, HWM_POPUP_READY, HWM_FIREFOX_UNAVAILABLE,
                  HWM_SPRING_BEGIN, HWM_SPRING_END, HWM_SPRING_CANCEL, HWM_BROWSE_BACK, HWM_BROWSE_FORWARD, HWM_FIND_MATCHES, HWM_MIDDLE_PAN, HWM_PAN_LIFT, HWM_PAN_ABORT };

static double hwm_now(void) { return (double) read_os_timer() / (double) read_os_freq(); }
#include "plane_multitouch.m"
/* Animations are sampled for the moment the frame will be on screen, not for
 * whenever this thread happened to wake. The display link supplies that
 * moment; sampling at it gives evenly spaced motion however late a tick runs. */
static uint64_t hwm_vsync_host;
static double hwm_presented; // The time the last frame was sampled for.
static double hwm_frame_time(double now)
{
    static mach_timebase_info_data_t base;
    if(!base.denom) mach_timebase_info(&base);
    double target=hwm_ca_clock_running ? hwm_ca_target_time : (double)__atomic_load_n(&hwm_vsync_host,__ATOMIC_RELAXED)*base.numer/base.denom/1e9;
    return target>now && target-now<.05 ? target : now;
}
/* "Now" for anything that restarts an animation: never earlier than the frame
 * already shown, or the restart would step backwards in time. */
static double hwm_clock(void) { double now=hwm_now(); return now>hwm_presented ? now : hwm_presented; }
static double horizontal_ease(double t)
{
    return hstrip_ease(t);
}

static void hwm_ca_resume(void);
static void hwm_hud(NSString *text);
static bool hwm_helper_lost_shown;
/* Every wake bumps a generation. A tick that ends idle only lets the clock
 * sleep if nothing woke it meanwhile, so a wake from another thread (a title
 * arriving, a helper reply) is never lost to the tick's own idle store. */
static uint64_t hwm_wake_generation;
static void hwm_wake(void)
{
    __atomic_add_fetch(&hwm_wake_generation,1,__ATOMIC_SEQ_CST);
    __atomic_store_n(&hwm_active, true, __ATOMIC_SEQ_CST); hwm_ca_resume();
}
static void hwm_tick_idle(uint64_t generation)
{
    __atomic_store_n(&hwm_active,false,__ATOMIC_SEQ_CST);
    if(__atomic_load_n(&hwm_wake_generation,__ATOMIC_SEQ_CST)!=generation) {
        // The clock may have paused in the instant active read false.
        __atomic_store_n(&hwm_active,true,__ATOMIC_SEQ_CST); hwm_ca_resume();
    }
}
static uint64_t hwm_tick_wake_generation; // The generation the running tick began with.
static struct view *hwm_view(void)
{
    if (!hwm_space) return NULL;
    return space_manager_find_view(&g_space_manager, hwm_space);
}
/* Whether `view` is the live plane, whose camera the globals hold. Camera
 * functions given any other view do nothing: another display's plane keeps
 * its own camera (plane_displays.m), and mixing the two moved its windows. */
static bool hwm_view_live(struct view *view) { return view && hwm_space && view->sid==hwm_space; }
static HWMPlaneCamera hwm_view_camera(struct view *view,double now);
static uint32_t hwm_planes_display_of(uint64_t sid);
/* The usable screen rectangle takes half a dozen WindowServer and Dock round
 * trips to work out, and it is wanted many times in every frame. It changes
 * only when the Dock, menu bar or display does, so it is remembered briefly. */
static CGRect hwm_screen(struct view *view)
{
    static uint64_t sid; static CGRect frame;
    // Another display's plane, asked about rarely: not cached over the live one.
    if(!hwm_view_live(view)) return display_bounds_constrained(space_display_id(view->sid), false);
    double now=hwm_now();
    // Never in the middle of a swipe or a glide: the answer cannot change
    // there, and asking costs a frame's worth of round trips.
    bool moving=hwm_mouse_pan_active(now) || hwm_camera_animating || view->strip_scrolling || hwm_plane_y_scrolling || g_mouse_state.window || hwm_drag_window ||
                __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED);
    if(view->sid!=sid || (now-hwm_screen_stamp>2 && !(moving && hwm_screen_stamp>0))) {
        uint32_t display=space_display_id(view->sid);
        CGRect fresh=display_bounds_constrained(display, false);
        bool usable=display && !CGRectIsNull(fresh) && isfinite(fresh.origin.x) && isfinite(fresh.origin.y) &&
                    fresh.size.width>=100 && fresh.size.height>=100;
        /* Around a wake or a display change the desktop can briefly have no
         * display. An empty screen made every window "off screen": all were
         * made transparent, and at rest nothing drew them again. Keep the
         * last good rectangle and ask again in a fifth of a second. */
        sid=view->sid; hwm_screen_stamp=now;
        if(usable || !(frame.size.width>=100 && frame.size.height>=100)) {
            frame=fresh;
        } else hwm_screen_stamp=now-1.8;
    }
    return frame;
}
/* Layout excludes the Dock and menu bar. Presentation continues to the
 * physical edge, including the portion visible under a translucent bar.
 * Use the display snapshot so this never queries WindowServer mid-frame. */
static CGRect hwm_display_surface(struct view *view)
{
    int i=hwm_display_planes_for_space(&hwm_planes,view->sid);
    if(i>=0) {
        HWMPlaneRect r=hwm_planes.plane[i].frame;
        if(hwm_plane_rect_valid(r)) return CGRectMake(r.x,r.y,r.width,r.height);
    }
    return hwm_screen(view);
}
static CGRect hwm_bounds(struct view *view)
{
    CGRect frame = hwm_screen(view);
    frame.origin.x += view->left_padding;
    frame.origin.y += view->top_padding;
    frame.size.width = fmax(100, frame.size.width-view->left_padding-view->right_padding);
    frame.size.height = fmax(100, frame.size.height-view->top_padding-view->bottom_padding);
    return frame;
}
static double hwm_max_offset(void)
{
    /* A plane has no final column and no left edge. Kept as a compatibility
     * hook for older feedback code, whose callers naturally become unbounded. */
    return INFINITY;
}
static double hwm_clamp_offset(double offset)
{
    return isfinite(offset) ? offset : 0;
}
/* The displayed camera position. It may lie slightly past either end: a finger
 * holding the strip there is resisted, and a fling into an end bounces off it.
 * view->strip_offset is always the clamped, in-bounds value. */
static void hwm_plane_camera_sample(struct view *view,double now)
{
    if(!view || !hwm_camera_animating || !hwm_view_live(view)) return;
    double duration=hwm_camera_duration*fmax(0,hwm_motion_scale);
    double elapsed=fmax(0,fmax(now,hwm_presented)-hwm_camera_start);
    double progress=duration<=0 ? 1 : hwm_plane_camera_progress(elapsed,duration,hwm_camera_launch,&hwm_camera_rate);
    HWMPlaneCamera camera=hwm_plane_camera_mix(hwm_camera_from,hwm_camera_target,hwm_camera_width,hwm_camera_height,progress);
    view->strip_offset=camera.x; hwm_plane_y=camera.y; hwm_plane_scale=hwm_plane_zoom_clamp(camera.scale);
    hwm_plane_fit_active=fabs(camera.scale-1)>.001;
    if(progress>=1) {
        if(hwm_camera_wheel) hwm_wheel_project_until=fmax(hwm_wheel_project_until,now+.025);
        hwm_camera_animating=false; hwm_camera_rate=0;
    }
}
static void hwm_plane_camera_stop(struct view *view,double now)
{
    if(!hwm_camera_animating || !hwm_view_live(view)) return;
    hwm_plane_camera_sample(view,now); hwm_camera_animating=false; hwm_camera_rate=0;
    view->strip_target_offset=view->strip_offset; hwm_plane_y_target=hwm_plane_y;
    hwm_scroll_current_velocity=0; hwm_plane_y_current_velocity=0;
}
static double hwm_offset(struct view *view, double now)
{
    if(!hwm_view_live(view)) return view ? view->strip_offset : 0;
    hwm_plane_camera_sample(view,now);
    if (!view->strip_scrolling) return view->strip_offset+hwm_rubber;
    double elapsed=now-view->strip_scroll_start;
    double value=hstrip_spring(view->strip_from_offset,view->strip_target_offset,hwm_scroll_initial_velocity,
                              elapsed,hwm_scroll_omega/fmax(.15,hwm_motion_scale),&hwm_scroll_current_velocity);
    view->strip_offset=hwm_clamp_offset(value);
    if(hwm_motion_scale==0 || (fabs(value-view->strip_target_offset)<.25 && fabs(hwm_scroll_current_velocity)<3) || elapsed>1.2) {
        view->strip_offset=view->strip_target_offset; view->strip_scrolling=false; hwm_scroll_current_velocity=0;
        return view->strip_offset;
    }
    return value;
}
static void hwm_scroll(struct view *view, double target, bool animate)
{
    if (!view || !hwm_view_live(view) || !isfinite(target) || (hwm_plane_pointer_owned() && !hwm_drag_camera_owned)) return;
    hwm_state_pending = true;
    double now = hwm_clock();
    hwm_plane_camera_stop(view,now);
    double release=hwm_scroll_current_velocity;
    view->strip_from_offset = hwm_offset(view, now);
    hwm_rubber=0;
    hwm_scroll_initial_velocity=hwm_release_velocity?release:hwm_scroll_current_velocity;
    hwm_release_velocity=false;
    // A placement aimed at the old camera must not land during the new motion.
    if(fabs(hwm_clamp_offset(target)-view->strip_target_offset)>.25) hwm_zoom_cancel_native();
    view->strip_target_offset = hwm_clamp_offset(target);
    view->strip_scroll_start = now;
    view->strip_scrolling = animate && fabs(view->strip_target_offset-view->strip_from_offset) > .25;
    if (!view->strip_scrolling) { view->strip_offset = view->strip_target_offset; hwm_scroll_current_velocity=0; }
    hwm_wake();
}

static double hwm_plane_camera_y(double now)
{
    hwm_plane_camera_sample(hwm_view(),now);
    if(!hwm_plane_y_scrolling) return hwm_plane_y;
    double velocity=0, value=hstrip_spring(hwm_plane_y_from,hwm_plane_y_target,hwm_plane_y_initial_velocity,
                                           now-hwm_plane_y_start,hwm_scroll_omega/fmax(.15,hwm_motion_scale),&velocity);
    hwm_plane_y=value; hwm_plane_y_current_velocity=velocity;
    if(hwm_motion_scale==0 || (fabs(value-hwm_plane_y_target)<.25 && fabs(velocity)<3) || now-hwm_plane_y_start>1.2) {
        hwm_plane_y=hwm_plane_y_target; hwm_plane_y_initial_velocity=hwm_plane_y_current_velocity=0; hwm_plane_y_scrolling=false;
    }
    return hwm_plane_y;
}

/* Translation intentionally never clamps.  An empty quadrant is a valid part
 * of the plane, and negative coordinates are ordinary saved coordinates. */
static void hwm_plane_set_camera(struct view *view,double x,double y,bool animate)
{
    if(!view || !hwm_view_live(view) || !isfinite(x) || !isfinite(y) || (hwm_plane_pointer_owned() && !hwm_drag_camera_owned)) return;
    /* A zoom still on its way (entering a window, Show workspace) keeps going
     * to the scale it was headed for, now centred where this asks: stopping
     * it left the plane at whatever scale it had reached, with scaled windows
     * and no native frames. x and y were worked out at the scale on screen;
     * what they centre is kept at the scale it will end at. */
    if(animate && hwm_camera_animating && !hwm_drag_camera_owned && fabs(hwm_camera_target.scale-hwm_plane_scale)>1e-4) {
        CGRect b=hwm_bounds(view); double s=hwm_plane_scale>0 ? hwm_plane_scale : 1,S=hwm_camera_target.scale;
        double cx=x+b.size.width/(2*s),cy=y+b.size.height/(2*s);
        hwm_plane_transition_to(view,cx-b.size.width/(2*S),cy-b.size.height/(2*S),S,true);
        return;
    }
    /* At 100% an animated camera lands on whole points: native AppKit frames
     * are whole points, so a fractional rest would make every window hop a
     * pixel when the handoff to native frames follows. */
    if(animate && hwm_plane_scale==1) { x=round(x); y=round(y); }
    double now=hwm_clock();
    hwm_settle_pending=hwm_scroll_pan_held=false;
    hwm_wheel_landing=(HWMWheelLanding){0}; hwm_wheel_project_until=0;
    hwm_scroll(view,x,animate);
    if(fabs(y-hwm_plane_y_target)>.25) hwm_zoom_cancel_native();
    hwm_plane_y_from=hwm_plane_camera_y(now); hwm_plane_y_target=y;
    hwm_plane_y_initial_velocity=animate ? hwm_plane_y_current_velocity : 0;
    hwm_plane_y_start=now;
    hwm_plane_y_scrolling=animate && fabs(y-hwm_plane_y_from)>.25;
    if(!hwm_plane_y_scrolling) { hwm_plane_y=y; hwm_plane_y_initial_velocity=hwm_plane_y_current_velocity=0; }
    hwm_state_pending=true; hwm_wake();
}

static void hwm_plane_transition_at(struct view *view,double x,double y,double scale,bool animate,double now,bool wheel,bool quick)
{
    if(!view || !hwm_view_live(view) || (hwm_plane_pointer_owned() && !hwm_drag_camera_owned) || !isfinite(x) || !isfinite(y) || !isfinite(scale) || scale<=0) return;
    scale=hwm_plane_zoom_clamp(scale);
    if(animate && scale==1) { x=round(x); y=round(y); } // See hwm_plane_set_camera.
    hwm_settle_pending=hwm_scroll_pan_held=false;
    hwm_zoom_workspace=scale<1; hwm_zoom_detent_armed=false;
    double current_x=hwm_offset(view,now),current_y=hwm_plane_camera_y(now);
    /* Whatever the camera is doing now (a transition, a glide, a settle)
     * carries into this one, so a retarget bends the path instead of
     * stopping dead and restarting. Sampled after hwm_offset above. */
    HWMPlaneCameraVelocity moving={0,0,0};
    if(hwm_camera_animating)
        moving=hwm_plane_camera_velocity(hwm_camera_from,hwm_camera_target,hwm_camera_width,hwm_camera_height,
            hwm_plane_camera_progress(now-hwm_camera_start,hwm_camera_duration*fmax(0,hwm_motion_scale),hwm_camera_launch,NULL),hwm_camera_rate);
    else {
        if(view->strip_scrolling) moving.x=hwm_scroll_current_velocity;
        if(hwm_plane_y_scrolling) moving.y=hwm_plane_y_current_velocity;
    }
    hwm_camera_from=(HWMPlaneCamera){current_x,current_y,hwm_plane_scale};
    hwm_camera_target=(HWMPlaneCamera){x,y,scale};
    hwm_camera_wheel=wheel;
    if(!wheel) { hwm_wheel_landing=(HWMWheelLanding){0}; hwm_wheel_project_until=0; }
    hwm_zoom_cancel_native();
    CGRect bounds=hwm_bounds(view);
    hwm_camera_width=bounds.size.width; hwm_camera_height=bounds.size.height;
    hwm_camera_duration=quick ? .14 : hwm_plane_camera_duration(hwm_camera_from,hwm_camera_target,hwm_camera_width,hwm_camera_height);
    hwm_camera_launch=hwm_plane_camera_launch(hwm_camera_from,hwm_camera_target,hwm_camera_width,hwm_camera_height,
                                              moving,hwm_camera_duration*fmax(0,hwm_motion_scale));
    hwm_camera_rate=hwm_camera_launch;
    hwm_camera_start=now;
    view->strip_scrolling=false; hwm_plane_y_scrolling=false;
    hwm_scroll_initial_velocity=hwm_scroll_current_velocity=0;
    hwm_plane_y_initial_velocity=hwm_plane_y_current_velocity=0;
    view->strip_target_offset=x; hwm_plane_y_target=y;
    hwm_camera_animating=animate && hwm_motion_scale>0;
    if(!hwm_camera_animating) {
        view->strip_offset=x; hwm_plane_y=y; hwm_plane_scale=scale;
        hwm_plane_fit_active=fabs(scale-1)>.001;
    }
    hwm_state_pending=true; hwm_wake();
}

static void hwm_plane_transition_to(struct view *view,double x,double y,double scale,bool animate)
{
    hwm_plane_transition_at(view,x,y,scale,animate,hwm_clock(),false,false);
}

static bool hwm_plane_displayed_frame(uint32_t wid,CGRect *out);
static void hwm_zoom_native_press(struct view *view,struct window *w)
{
    if(!view || !w || hwm_plane_scale!=1 ||
       (!w->strip_plane_scaled && !hwm_camera_animating && !view->strip_scrolling && !hwm_plane_y_scrolling && !hwm_zoom_native_busy(w->id))) return;
    // Freeze at the native frame actually grabbed, rather than a camera
    // sample whose AX placements have not painted yet. Otherwise the first
    // drag incorrectly counts the remaining camera travel as user movement.
    CGRect frame=g_mouse_state.window_frame,bounds=hwm_bounds(view);
    if(CGRectIsNull(frame) || frame.size.width<=0)return;
    hwm_zoom_cancel_native();
    (void)hwm_zoom_wait_native(w->id);
    if(SLSGetWindowBounds(g_connection,w->id,&frame)==kCGErrorSuccess)g_mouse_state.window_frame=frame;
    CGRect shown=frame;
    if(w->strip_plane_scaled && !hwm_plane_displayed_frame(w->id,&shown))shown=w->strip_last_frame;
    double x=w->strip_world_x-(shown.origin.x-bounds.origin.x);
    double y=w->strip_world_y-(shown.origin.y-bounds.origin.y);
    hwm_plane_set_camera(view,x,y,false);
    hwm_plane_selecting=false;hwm_zoom_workspace=false;
    w->frame=frame;w->strip_last_frame=shown;w->strip_last_plane_scale=1;
    w->strip_last_offset=x;w->strip_last_camera_y=y;
}

#include "plane_split.m"
static HWMPlaneRect hwm_plane_bounds(struct view *view,bool focused_only)
{
    HWMPlaneRect result={0,0,0,0}; bool any=false;
    uint32_t focused=g_window_manager.focused_window_id;
    for(struct window_node *n=view?window_node_find_first_leaf(view->root):NULL;n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!w || w->strip_close_ghost || hwm_workflow_tab_hidden(w) || (focused_only && w->id!=focused)) continue;
        HWMPlaneRect r={w->strip_world_x,w->strip_world_y,fmax(1,w->strip_width),fmax(1,w->strip_height)};
        if(!any) { result=r; any=true; continue; }
        double right=fmax(result.x+result.width,r.x+r.width), bottom=fmax(result.y+result.height,r.y+r.height);
        result.x=fmin(result.x,r.x); result.y=fmin(result.y,r.y); result.width=right-result.x; result.height=bottom-result.y;
    }
    return result;
}

static void hwm_plane_fit(struct view *view,bool focused)
{
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window) return;
    CGRect bounds=hwm_bounds(view); HWMPlaneRect world=hwm_plane_bounds(view,focused);
    if(world.width<=0 || world.height<=0) return;
    HWMPlaneCamera camera=hwm_plane_camera_fit(world,(HWMPlaneRect){0,0,bounds.size.width,bounds.size.height},36);
    hwm_plane_transition_to(view,camera.x,camera.y,camera.scale,true);
    hwm_zoom_workspace=true;
}
static void hwm_plane_fit_all(struct view *view) {
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window) return;
    if(!atomic_load(&hwm_workspace_browsing)) {
        hwm_mouse_return_space=view->sid;
        hwm_mouse_return_camera=hwm_place_now(view);
        // Browse a copy so cancelling leaves both branches of history intact.
        hwm_browse_history=*hwm_history_for(view);
        hwm_history_visit(&hwm_browse_history,hwm_mouse_return_camera);
    }
    hwm_plane_fit(view,false);
    atomic_store(&hwm_workspace_browsing,true);
    hwm_menu_status();
    if(atomic_load(&hwm_spring_active)) hwm_hud(@"Point to a window   ·   Release to enter   ·   Esc to return");
    else if(hwm_mouse_browsing()) {
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        NSInteger shown=[defaults integerForKey:@"Tana2D.MouseHintsShown"];
        if(shown<3) [defaults setInteger:shown+1 forKey:@"Tana2D.MouseHintsShown"];
        hwm_hud(shown<3 ? @"Drag to pan   ·   Wheel to zoom   ·   ⌥ Drag to move   ·   Click to enter   ·   Esc to return"
                        : @"Workspace   ·   Esc to return");
    } else hwm_hud(@"Drag background or swipe to pan   ·   Pinch to zoom   ·   Click to enter");
}
/* Dismissing a mouse browse goes back to the view it started from. A
 * window chosen explicitly still uses the ordinary 100% landing. */
static void hwm_browse_return(struct view *view)
{
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window) return;
    if(hwm_mouse_browsing() && view->sid==hwm_mouse_return_space) {
        hwm_click_history_reset();
        hwm_visit_place(view,hwm_mouse_return_camera);
    } else hwm_plane_actual_size(view);
}
static void hwm_plane_fit_focused(struct view *view) { hwm_plane_actual_size(view); }
static void hwm_plane_actual_size(struct view *view)
{
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window) return;
    // Sample rather than stop: a transition in flight hands its motion on.
    double now=hwm_clock(); hwm_plane_camera_sample(view,now);
    CGRect bounds=hwm_bounds(view);
    struct window *w=hwm_action_window();
    /* A dialog, panel or floating window has no place on the plane: frame
     * the tile it belongs to, or none. Framed itself, its stale or empty
     * world rectangle sent the camera off, even to the world origin. */
    if(w && !view_find_window_node(view,w->id)) w=w->strip_owner ? hwm_tile(w->strip_owner) : NULL;
    if(w && !view_find_window_node(view,w->id)) w=NULL;
    HWMPlaneRect r=hwm_plane_frame_rect(view,w); // A split group fills the screen together.
    // With no window, zoom in about the middle of the screen.
    double s=hwm_plane_scale>0 ? hwm_plane_scale : 1;
    double x=w ? r.x+(r.width-bounds.size.width)*.5 : hwm_offset(view,now)+bounds.size.width*(1/s-1)*.5;
    double y=w ? r.y-fmax(0,(bounds.size.height-r.height)*.5) : hwm_plane_camera_y(now)+bounds.size.height*(1/s-1)*.5;
    atomic_store(&hwm_workspace_browsing,false);
    hwm_menu_status();
    hwm_zoom_cancel_native();
    hwm_plane_transition_to(view,x,y,1,true);
}
/* pointer is where the pinch happened: the event's own location. A location
 * off the screen (some forwarded gestures carry none) falls back to asking
 * WindowServer, which costs a round trip on every pinch sample. */
static CGPoint hwm_plane_zoom_point(CGRect bounds,CGPoint pointer)
{
    CGPoint cursor;
    if(CGRectContainsPoint(bounds,pointer)) return pointer;
    if(SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess && CGRectContainsPoint(bounds,cursor)) return cursor;
    return CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
}
/* The camera that keeps screen point p over the same world point while
 * `from` changes to scale. */
static HWMPlaneCamera hwm_plane_zoom_about(HWMPlaneCamera from,double scale,CGRect bounds,CGPoint p)
{
    double wx=from.x+(p.x-bounds.origin.x)/from.scale;
    double wy=from.y+(p.y-bounds.origin.y)/from.scale;
    HWMPlaneCamera to={wx-(p.x-bounds.origin.x)/scale,wy-(p.y-bounds.origin.y)/scale,scale};
    // Native frames are placed on whole points at 100%.
    if(scale==1) { to.x=round(to.x); to.y=round(to.y); }
    return to;
}
/* Zoom to scale about the pinch point, from `from` (the camera's target when
 * NULL). 0: refused, 1: already at that scale, 2: zoomed. The point used is
 * stored in *anchor when zooming. */
static int hwm_plane_zoom_from(struct view *view,const HWMPlaneCamera *from,double scale,CGPoint pointer,CGPoint *anchor)
{
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window || !isfinite(scale)) return 0;
    scale=hwm_plane_zoom_clamp(fmax(HWM_PLANE_MIN_SCALE,fmin(1,scale)));
    if(scale==(from ? from->scale : hwm_plane_scale)) return 1;
    /* Zoom stays anchored at the pointer all the way to 100%. Jumping to the
     * focused window at the end of a pinch read as a stutter. */
    hwm_zoom_workspace=scale<1;
    double now=hwm_now();
    hwm_plane_camera_stop(view,now);
    CGRect bounds=hwm_bounds(view); CGPoint point=hwm_plane_zoom_point(bounds,pointer);
    if(anchor) *anchor=point;
    /* From the camera as drawn: a glide's destination is not on screen yet,
     * and zooming from it threw the plane forward before the zoom began. */
    HWMPlaneCamera start=from ? *from : (HWMPlaneCamera){hwm_offset(view,now),hwm_plane_camera_y(now),hwm_plane_scale};
    HWMPlaneCamera next=hwm_plane_zoom_about(start,scale,bounds,point);
    hwm_plane_scale=scale; hwm_plane_fit_active=fabs(hwm_plane_scale-1)>.001;
    hwm_plane_set_camera(view,next.x,next.y,false);
    return 2;
}
/* Pinch reports arrive unevenly and slower than a ProMotion panel draws, so a
 * pinch drawn straight from them zoomed in uneven steps. As with the pan,
 * each frame is drawn where the fingers are at its vsync: the latest report
 * carried on at the rate the zoom was changing (in log scale, so steady
 * fingers give a steady zoom), for no longer than about one report interval.
 * Reports integrate onto the latest report (hwm_pinch_raw), never onto a
 * resampled frame. Anything else that moves the camera ends the resampling,
 * leaving the camera where it was last drawn. */
static bool hwm_pinch_raw_valid;
static HWMPlaneCamera hwm_pinch_raw,hwm_pinch_shown;
/* How far out a pinch may take the camera: until every window fits on screen
 * with room to spare, and never closer than HWM_PINCH_FLOOR allows. Beyond
 * that a pinch only shrank everything into empty plane, and a quick pinch got
 * there before the fingers could stop it. Set when a pinch begins. */
#define HWM_PINCH_FLOOR .2
static double hwm_pinch_floor=HWM_PINCH_FLOOR;
static bool hwm_plane_window_selectable(struct view *view,struct window *w);
static double hwm_pinch_floor_for(struct view *view)
{
    double x0=INFINITY,y0=INFINITY,x1=-INFINITY,y1=-INFINITY;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!hwm_plane_window_selectable(view,w) || !(w->strip_width>0) || !(w->strip_height>0)) continue;
        x0=fmin(x0,w->strip_world_x); y0=fmin(y0,w->strip_world_y);
        x1=fmax(x1,w->strip_world_x+w->strip_width); y1=fmax(y1,w->strip_world_y+w->strip_height);
    }
    CGRect bounds=hwm_bounds(view);
    if(!(x1>x0) || !(y1>y0) || bounds.size.width<=0 || bounds.size.height<=0) return HWM_PINCH_FLOOR;
    double fit=.85*fmin(bounds.size.width/(x1-x0),bounds.size.height/(y1-y0));
    return fmax(HWM_PLANE_MIN_SCALE,fmin(HWM_PINCH_FLOOR,fit));
}
// The floor never pulls a camera that is already further out back in.
static double hwm_pinch_limit(double scale,double from)
{
    return fmax(scale,fmin(hwm_pinch_floor,from));
}
/* Accumulate fast notches on the pending scale, but anchor each one at
 * the point actually under the mouse. A new grab stops the short transition
 * at its drawn frame, just like a pinch. */
static void hwm_mouse_wheel_zoom(struct view *view,double steps,CGPoint pointer)
{
    if(hwm_plane_pointer_owned() || g_mouse_state.window || hwm_plane_gesture.active ||
       hwm_suspended || atomic_load(&hwm_plane_hidden) || mission_control_is_active()) return;
    // Sample the anchor and the transition start at one presentation
    // instant. Looking up the window can itself take a display frame.
    double now=hwm_clock();
    double x=hwm_offset(view,now),y=hwm_plane_camera_y(now);
    HWMPlaneCamera shown={x,y,hwm_plane_scale};
    double base=hwm_camera_animating && hwm_camera_wheel ? hwm_camera_target.scale : shown.scale;
    double scale=hwm_mouse_wheel_scale(base,steps*hwm_wheel_gain,hwm_pinch_floor_for(view));
    // Extra notches must not retarget a centering animation as the next
    // window passes underneath a stationary pointer.
    if(steps<=0 || scale<1) hwm_wheel_landing=(HWMWheelLanding){0};
    if(scale==base && ((steps>0 && hwm_wheel_same_landing(&hwm_wheel_landing,view->sid,pointer,now)) ||
                       (hwm_camera_animating && hwm_camera_wheel))) return;
    HWMPlaneCamera target=hwm_plane_zoom_about(shown,scale,hwm_bounds(view),pointer);
    bool center=steps>0 && scale==1 && hwm_wheel_center(view,pointer,&target);
    if(scale==base && !hwm_camera_animating && (!center || (target.x==shown.x && target.y==shown.y))) return;
    hwm_last_input=hwm_now(); hwm_click_navigation(hwm_last_input);
    if(steps>0 && scale==1) hwm_wheel_landing=(HWMWheelLanding){view->sid,pointer,now};
    hwm_wheel_project_until=now+.18;
    hwm_plane_transition_at(view,target.x,target.y,target.scale,true,now,true,
                            !center || hypot(target.x-shown.x,target.y-shown.y)<200);
}
/* After the newest report the lead carries on for one report interval, then
 * runs back to nothing over this long: the zoom comes to rest exactly where
 * the fingers left it. Holding the extrapolated scale when they stopped left
 * a quick pinch further out than the fingers had taken it. */
#define HWM_PINCH_SETTLE .03
/* When the fingers lift (the gesture's ended phase), nothing more is coming:
 * the remaining lead goes within a frame, so a pinch stopped abruptly does
 * not show the zoom carrying on past the fingers and easing back. */
static double hwm_pinch_ended=-1;
static CGPoint hwm_pinch_anchor;
static struct { double time,log_scale; } hwm_pinch_samples[HWM_HELD_SAMPLES];
static int hwm_pinch_count;
static void hwm_pinch_reset(void) { hwm_pinch_raw_valid=false; hwm_pinch_count=0; }
static bool hwm_pinch_intact(struct view *view)
{
    return !hwm_camera_animating && !view->strip_scrolling && !hwm_plane_y_scrolling && !hwm_plane_gesture.active &&
           !hwm_plane_pointer_owned() && !g_mouse_state.window &&
           view->strip_offset==hwm_pinch_shown.x && hwm_plane_y==hwm_pinch_shown.y && hwm_plane_scale==hwm_pinch_shown.scale;
}
static void hwm_pinch_note(double time,double log_scale)
{
    if(hwm_pinch_count && time<hwm_pinch_samples[hwm_pinch_count-1].time) time=hwm_pinch_samples[hwm_pinch_count-1].time;
    if(hwm_pinch_count==HWM_HELD_SAMPLES) memmove(hwm_pinch_samples,hwm_pinch_samples+1,(HWM_HELD_SAMPLES-1)*sizeof(*hwm_pinch_samples));
    else ++hwm_pinch_count;
    hwm_pinch_samples[hwm_pinch_count-1].time=time; hwm_pinch_samples[hwm_pinch_count-1].log_scale=log_scale;
}
/* How far the fingers have zoomed by `time` beyond the latest report, in log scale. */
static double hwm_pinch_lead_at(double time)
{
    if(hwm_pinch_count<2) return 0;
    double newest=hwm_pinch_samples[hwm_pinch_count-1].time,st=0,stt=0,ss=0,sts=0; int n=0;
    double oldest=0;
    for(int i=hwm_pinch_count-1;i>=0 && newest-hwm_pinch_samples[i].time<=.05;i--) {
        double t=hwm_pinch_samples[i].time-newest,v=hwm_pinch_samples[i].log_scale;
        st+=t; stt+=t*t; ss+=v; sts+=t*v; ++n; oldest=t;
    }
    double spread=n*stt-st*st;
    if(n<3 || -oldest<HWMHeldLeadSpan || !(spread>1e-9)) return 0;
    double rate=(n*sts-st*ss)/spread,at_newest=(ss-rate*st)/n;
    double ahead=fmax(0,fmin(HWMHeldLeadMax,time-newest));
    // Never further from the latest report than the fingers could have zoomed since.
    double lead=at_newest+rate*ahead-log(hwm_pinch_raw.scale),limit=fabs(rate)*(HWMHeldLeadMax+.004);
    return fmax(-limit,fmin(limit,lead));
}
static void hwm_pinch_report(struct view *view,double delta,CGPoint pointer,double time)
{
    bool resume=hwm_pinch_raw_valid && hwm_pinch_intact(view);
    if(!resume) { hwm_pinch_reset(); hwm_pinch_floor=hwm_pinch_floor_for(view); hwm_pinch_ended=-1; }
    CGPoint anchor=hwm_pinch_anchor;
    double from=resume ? hwm_pinch_raw.scale : hwm_plane_scale;
    int zoomed=hwm_plane_zoom_from(view,resume ? &hwm_pinch_raw : NULL,hwm_pinch_limit(from*exp(delta),from),pointer,&anchor);
    if(!zoomed) { hwm_pinch_reset(); return; }
    if(zoomed==2 || !resume) hwm_pinch_raw=(HWMPlaneCamera){view->strip_target_offset,hwm_plane_y_target,hwm_plane_scale};
    if(zoomed==1 && !resume) {
        CGRect bounds=hwm_bounds(view);
        anchor=CGRectContainsPoint(bounds,pointer) ? pointer : CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
    }
    hwm_pinch_anchor=anchor;
    hwm_pinch_shown=(HWMPlaneCamera){view->strip_offset,hwm_plane_y,hwm_plane_scale};
    hwm_pinch_note(time,log(hwm_pinch_raw.scale));
    hwm_pinch_raw_valid=true;
}
/* One pinch sample, from the contacts or from a magnify event: delta is the
 * zoom in log scale before pinchGain; phase is 1 began, 2 changed, 4 ended,
 * 8 cancelled. */
static void hwm_pinch_input(struct view *view,double delta,CGPoint pointer,int phase,double time,double now)
{
    hwm_pinch_present_generation=atomic_load(&hwm_pinch_interrupt_generation);
    if(delta) hwm_click_navigation(now);
    if(phase&1) hwm_pinch_ended=-1;
    hwm_pinch_report(view,delta*hwm_pinch_gain,pointer,time);
    if(phase&(4|8)) hwm_pinch_ended=now;
    hwm_zoom_pinch_time=now;
    /* The finish to 100% follows where the pinch has been heading, not the
     * sign of its latest report: fingers resting before they lift still
     * report tiny zooms of either sign, and the last one decided, so a pinch
     * in to 94% stayed there about half the time. The net zoom of the last
     * 60 ms decides, and only once it is more than about 1%. */
    static double net,net_time;
    if(phase&1) net=0;
    if(delta) {
        net=net*exp(-fmax(0,time-net_time)/.06)+delta; net_time=time;
        if(fabs(net)>.01) hwm_zoom_detent_armed=net>0 && hwm_plane_scale<1;
        hwm_zoom_detent_point=pointer;
    }
    hwm_last_input=now;
}
/* Draw this frame's zoom; time is the frame's vsync. */
static void hwm_pinch_present(struct view *view,double time)
{
    if(!hwm_pinch_raw_valid && !hwm_zoom_detent_armed) return;
    if(hwm_pinch_present_generation!=atomic_load(&hwm_pinch_interrupt_generation) ||
       atomic_load(&hwm_contact_pinch_state)==4 || hwm_pinch_button_down()) {
        hwm_pinch_reset(); hwm_zoom_detent_armed=false; return;
    }
    if(!hwm_pinch_raw_valid) return;
    // Something else took the camera: stay where drawn.
    if(!hwm_pinch_intact(view)) { hwm_pinch_reset(); return; }
    double since=time-hwm_pinch_samples[hwm_pinch_count-1].time;
    double carry=fmax(0,fmin(1,1-(since-HWMHeldLeadMax)/HWM_PINCH_SETTLE));
    if(hwm_pinch_ended>=0) carry=fmin(carry,fmax(0,1-(time-hwm_pinch_ended)/.016));
    double scale=hwm_pinch_raw.scale*exp(hwm_pinch_lead_at(time)*carry);
    scale=hwm_plane_zoom_clamp(fmax(HWM_PLANE_MIN_SCALE,fmin(1,hwm_pinch_limit(scale,hwm_pinch_raw.scale))));
    // At rest: drawn at the latest report itself, and done.
    if(carry<=0) hwm_pinch_reset();
    HWMPlaneCamera next=hwm_plane_zoom_about(hwm_pinch_raw,scale,hwm_bounds(view),hwm_pinch_anchor);
    if(next.x==view->strip_offset && next.y==hwm_plane_y && next.scale==hwm_plane_scale) return;
    hwm_zoom_workspace=next.scale<1;
    hwm_plane_scale=next.scale; hwm_plane_fit_active=fabs(hwm_plane_scale-1)>.001;
    hwm_plane_set_camera(view,next.x,next.y,false);
    hwm_pinch_shown=(HWMPlaneCamera){view->strip_offset,hwm_plane_y,hwm_plane_scale};
}

#include "strip_ax_async.m"
#include "strip_hud.m"
#include "strip_signals.m"
#include "plane_controls.m"
static void hwm_resize_submit(struct window *w,CGRect frame,bool full) { (void)full; hwm_ax_resize(w->id,w->ref,w->application->ref,frame.size); }
static bool hwm_resize_busy(struct window *w) { return hwm_ax_resize_busy(w->id); }
static void hwm_close_submit(struct window *w) { horizontal_removing(w,false); hwm_ax_close(w->ref); }
/* Whether a tile is no longer on its plane's desktop (native fullscreen took
 * it to a Space of its own, or it was moved to another desktop). */
static bool hwm_window_left_strip(struct window *w)
{
    if(!hwm_space) return false;
    struct view *home=window_manager_find_managed_window(&g_window_manager,w);
    return window_space(w->id)!=(home && home->layout==VIEW_STRIP ? home->sid : hwm_space);
}
static void hwm_plane_border_batch_failed(void);
static void hwm_plane_labels_batch_failed(void);
#include "strip_layout.m"
/* The strip in view. */
static size_t hwm_items(struct view *view, CGRect bounds, HStripColumnItem **out) { return hwm_shelf_items(view,bounds,hwm_shelf,out); }
static void hwm_column_width(struct view *view,struct window *window,double width)
{
    uint64_t column=window->strip_column;
    table_for(struct window *w,g_window_manager.window, {
        if (w==window || (column && w->strip_column==column && window_manager_find_managed_window(&g_window_manager,w)==view)) {
            w->strip_width=width; w->strip_full_width=false;
        }
    })
}

static bool horizontal_flush_node(struct window_node *node)
{
    struct window_node *root = node;
    while (root && root->parent) root = root->parent;
    table_for (struct view *view, g_space_manager.view, {
        if (view->layout == VIEW_STRIP && view->root == root) {
            // A window that has just become a tile is given its place before it is first drawn.
            hwm_place_unplaced(view);
            hwm_layout(view, true);
            return true;
        }
    })
    return false;
}

#include "plane_drag_begin.m"

static uint32_t hwm_edge_window;
#include "strip_feedback.m"
#define HWM_PROF_BORDER_PAINT_ENABLED 1
#include "plane_border.m"
static double hwm_rendered_offset,hwm_rendered_camera_y;
#include "plane_labels.m"
#include "plane_guides.m"
#include "strip_interaction.m"
#include "strip_visibility.m"
#include "strip_renderer.m"
#include "window_transitions.m"
#include "native_zoom.m"
#include "plane_resize.m"
#include "plane_pinch_zone.m"
static bool hwm_window_pointer_owned(void) { return hwm_drag_window || hwm_item_drag.confirmed || hwm_edge_window || hwm_resize_owned; }
static bool hwm_plane_pointer_owned(void) { return hwm_window_pointer_owned() || hwm_middle_panning(); }
#include "plane_pick_event.m"
/* Called by the tap before forwarding the first content drag/up. Events
 * posted through its proxy skip this tap, so enqueue the retained down for
 * the manager too, ahead of the current native drag. */
static void horizontal_replay_native_down(CGEventTapProxy proxy)
{
    if(hwm_middle_replay) {
        // Middle clicks have no manager-side window drag to replay.
        CGEventTapPostEvent(proxy,hwm_middle_replay);
        CFRelease(hwm_middle_replay); hwm_middle_replay=NULL;
    }
    CGEventRef down=hwm_plane_replay_down;
    if(!down) return;
    hwm_plane_replay_down=NULL;
    mouse_capture_note_down(&g_mouse_state,down);
    event_loop_post(&g_event_loop,MOUSE_DOWN,(void *)CFRetain(down),0);
    CGEventTapPostEvent(proxy,down);
    CFRelease(down);
}
/* A removal path can already have freed a feedback node before it reaches the
 * managed-window hook. Compare addresses while walking the live view trees;
 * never dereference the stored pointer until that check succeeds. */
static bool hwm_plane_feedback_node_is_live(struct window_node *candidate)
{
    if(!candidate) return false;
    table_for(struct view *view,g_space_manager.view, {
        if(!view->root) continue;
        for(struct window_node *node=window_node_find_first_leaf(view->root);node;node=window_node_find_next_leaf(node)) {
            if(node==candidate) return true;
        }
    })
    return false;
}
static void hwm_plane_clear_legacy_pointer(struct window *window)
{
    if(window && g_mouse_state.window!=window) return;
    struct window_node *feedback=g_mouse_state.feedback_node;
    if(hwm_plane_feedback_node_is_live(feedback)) {
        feedback->insert_dir=0;
        insert_feedback_destroy(feedback);
    }
    g_mouse_state.feedback_node=NULL;
    g_mouse_state.window=NULL;
    g_mouse_state.current_action=MOUSE_MODE_NONE;
    g_mouse_state.direction=0;
    hwm_mouse_pointer_generation=0;
    hwm_mouse_pointer_button=-1;
}
#include "plane_interaction_lifecycle.m"
static void hwm_fullscreen_space_changed(void);
static bool hwm_fullscreen_return(struct window *w);
#include "plane_displays.m"
#include "plane_fullscreen.m"
#include "plane_satellite.m"
/* Collect the reply to the last frame handed to the helper, so every handler
 * still starts with all earlier presentation applied. It has almost always
 * arrived by now; the frame itself no longer waits for it. */
static void horizontal_event_settle(void)
{
    if(!scripting_addition_settle()) hwm_batch_failed();
}
/* A held pan or pinch reports every few milliseconds, each moving only the
 * camera. Waiting on the frame just handed to Dock before each one put Dock's
 * commit time between every report and the next frame. Paths that go on to
 * read window geometry settle there instead. */
static bool horizontal_event_settles(int type,void *context,int param1)
{
    if(type==WINDOW_MOVED) return false; // horizontal_window_moved settles before reading.
    // Once the plane owns this press the next sample is an absolute
    // projection. Mouse-up still settles before checking the final frame.
    if(type==MOUSE_DRAGGED && hwm_drag_window && hwm_drag_pointer_generation &&
       (!hwm_drag_native || (hwm_drag_native_projected && !hwm_drag_native_finishing)) &&
       !hwm_edge_window && !hwm_resize_owned && hwm_pointer_sample_generation_is_active(hwm_drag_pointer_generation)) return false;
    /* Hover hit-tests what is displayed and only changes focus. A frame still
     * in Dock's hands at worst places a window one frame behind, and hover
     * does nothing while the camera moves. */
    if(type==MOUSE_MOVED) return false;
    /* The housekeeping sweep settles itself before it asks WindowServer
     * anything, and it does not while frames are being drawn; a title
     * change reads no geometry at all. Both arrive throughout a gesture. */
    if(type==HORIZONTAL_RECONCILE || type==HORIZONTAL_ORDER_RESULT || type==WINDOW_TITLE_CHANGED) return false;
    /* A frame of a held pan or pinch moves the camera over windows whose
     * geometry it already knows. Waiting for Dock to acknowledge the previous
     * frame before drawing the next made every frame wait on Dock's
     * scheduling: under load that wait was most of a refresh, the tick
     * missed its vsync, and the gesture fell behind. The renderer settles
     * itself at the two places a frame does read geometry (an application's
     * own move or resize). Anything pointer-owned keeps the wait. */
    if(type==HORIZONTAL_TICK && (hwm_mouse_pan_active(hwm_now()) || __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) || hwm_pinch_raw_valid || hwm_camera_animating || atomic_load(&hwm_workspace_browsing)) &&
       !hwm_drag_window && !hwm_edge_window && !hwm_resize_owned && !g_mouse_state.window) return false;
    if(type!=HORIZONTAL_INPUT) return true;
    if(param1==HWM_MIDDLE_PAN || param1==HWM_TOUCH_FRAME || param1==HWM_PINCH_FRAME || param1==HWM_POPUP_READY) return false;
    return !(param1==HWM_EVENT && context &&
             (CGEventGetType((CGEventRef)context)==kCGEventScrollWheel ||
              (CGEventGetType((CGEventRef)context)==29 && CGEventGetIntegerValueField((CGEventRef)context,110)==8)));
}
/* After a failed helper batch (hwm_alpha_resync): every plane window's alpha
 * as its state says it should be, in one batch. A window mid-fade lands at
 * the end of its fade at once; nothing is left transparent by mistake. */
static void hwm_alpha_resync_flush(void)
{
    hwm_alpha_resync=false; ++hwm_alpha_resyncs;
    scripting_addition_batch_begin();
    table_for(struct window *w,g_window_manager.window, {
        struct view *home=window_manager_find_managed_window(&g_window_manager,w);
        if(!home || home->layout!=VIEW_STRIP || !w->strip_initialized) continue;
        float alpha=w->strip_offscreen || w->strip_close_pending || w->strip_close_restore_at>0 ? 0 : hwm_window_alpha(w);
        if(!scripting_addition_set_opacity(w->id,alpha,0)) { hwm_alpha_resync=true; break; }
    })
    if(!scripting_addition_batch_end()) hwm_batch_failed();
}
static int hwm_backend_misses;
static void horizontal_tick(void)
{
    __atomic_store_n(&hwm_tick_pending, false, __ATOMIC_RELEASE);
    uint64_t wake_generation=__atomic_load_n(&hwm_wake_generation,__ATOMIC_SEQ_CST);
    hwm_tick_wake_generation=wake_generation;
    if (hwm_stop_requested) { hwm_shutdown(); return; }
    if(hwm_resize_owned && (hwm_paused || hwm_suspended || hwm_overview_active)) hwm_plane_resize_tick(hwm_view(),hwm_now());
    if (!hwm_ready || hwm_paused || hwm_suspended || mission_control_is_active()) {
        hwm_guides_hide();
        // Paused, locked or not started: nothing is drawn, so the display
        // clock may sleep. Resuming lays out and wakes it again.
        if(!hwm_resize_owned && (!hwm_ready || hwm_paused || hwm_suspended)) hwm_tick_idle(wake_generation);
        // Nothing is being drawn: an event now does not hold up a frame.
        hwm_tick_previous_active=false;
        return;
    }
    double start = hwm_now(), latency = hwm_tick_note(start);
    if(hwm_overview_active) { hwm_guides_hide(); hwm_drawn_time=start; hwm_overview_tick(); hwm_tick_previous_active=hwm_active; return; }
    hwm_tick_previous_active=false;
    struct view *view = hwm_view();
    bool space_visible=false;
    if (view) EVENT_SECTION("space_visible", space_visible=hwm_view_space_visible(view,start));
    if (!space_visible) {
        hwm_guides_hide();
        // Nothing can be drawn (a native fullscreen Space is in front). Returning
        // to the strip wakes the clock again; until then it should not keep ticking.
        hwm_tick_idle(wake_generation);
        return;
    }
    hwm_drawn_time=start;
    if (!hwm_backend_ok) {
        // A failed command is usually one slow reply, not a lost helper: ask
        // again at once and carry on if it answers. Only a helper that keeps
        // not answering is reloaded.
        // Between retries the housekeeping timer keeps ticking; the display
        // clock may sleep.
        if (hwm_backend_misses && start-hwm_last_backend_retry < .5) { hwm_tick_idle(wake_generation); return; }
        hwm_last_backend_retry = start;
        EVENT_SECTION("backend_retry", hwm_backend_ok = tana_backend_ready());
        if (!hwm_backend_ok) { if (++hwm_backend_misses >= 3) hwm_helper_reload(); hwm_tick_idle(wake_generation); return; }
        hwm_backend_misses = 0;
        if(hwm_helper_attempts || hwm_helper_lost_shown) { hwm_helper_attempts=0; hwm_helper_lost_shown=false; hwm_hud(@"Window helper reconnected"); hwm_menu_status(); }
        hwm_alpha_resync=true; // A restarted Dock dropped every alpha record as well.
        /* A Dock that restarted took with it every presentation override its
         * helper had set, and windows fell back to their native anchors.
         * Nothing moved in the plane, so place every window again. */
        table_for(struct window *w,g_window_manager.window, {
            if(w->strip_initialized) w->strip_transform_dirty=true;
            if(w->strip_owner) w->strip_sat_scale=0;
        })
        EVENT_SECTION("backend_layout", hwm_layout(view, false));
    }
    /* A pan whose lift never came. Measured from when this thread last took
     * a report in, not from the report's own time: that is the trackpad's
     * clock mapped onto this one, and when the mapping lagged, this ended
     * every frame of a live pan. */
    if (__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) && start-view->strip_last_time > .8) {
        __atomic_store_n(&__pending_gesture,false,__ATOMIC_RELEASE);
        hwm_plane_gesture.active=false;
        hwm_focus_after_scroll = true;
    }
    // Where the fingers are as this frame is drawn; see HWMHeldLeadMax.
    if(hwm_plane_gesture.active && hwm_pan_raw_valid && __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) {
        double lead_x,lead_y; hwm_pan_lead_at(hwm_frame_time(start),&lead_x,&lead_y);
        hwm_plane_set_camera(view,hwm_pan_raw_x+lead_x,hwm_pan_raw_y+lead_y,false);
    }
    hwm_pinch_present(view,hwm_frame_time(start));
    // Use the same unpredicted camera sample on both axes during held input.
    // Applied once the keys or fingers rest; a swipe still in progress may yet go further.
    if(hwm_nav_pending && start-hwm_nav_time>.07 && !__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) hwm_nav_flush();
    // A wheel pan that has been quiet for 90 ms is taken as "this is where I want to be".
    if(hwm_settle_pending && start>=hwm_scroll_pan_until) {
        hwm_settle_pending=false;
        if(!hwm_plane_pointer_owned() && !g_mouse_state.window && !hwm_plane_gesture.active &&
           !atomic_load(&hwm_input_guard.down) && !hwm_pinch_button_down() && !hwm_overview_active &&
           !hwm_camera_animating && !hwm_suspended && !atomic_load(&hwm_plane_hidden) &&
           !__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED))
            hwm_plane_pan_release(view,hwm_scroll_pan_origin,(HWMPlanePoint){0,0});
    }
    // A pinch toward 100% that rests just short of it finishes the zoom.
    if(hwm_zoom_detent_armed && start-hwm_zoom_pinch_time>=.15) {
        hwm_zoom_detent_armed=false;
        HWMPlaneCamera camera={view->strip_offset,hwm_plane_y,hwm_plane_scale},next;
        CGRect bounds=hwm_bounds(view); CGPoint p=hwm_zoom_detent_point;
        if(!CGRectContainsPoint(bounds,p)) p=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
        if(!hwm_camera_animating && !view->strip_scrolling && !hwm_plane_y_scrolling && !g_mouse_state.window &&
           !__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) &&
           hwm_plane_zoom_detent(camera,(HWMPlanePoint){p.x-bounds.origin.x,p.y-bounds.origin.y},true,&next)) {
            // A pinch into a split group lands on it exactly, filling the screen.
            HWMPlanePoint group;
            if(hwm_auto_center && hwm_plane_split_nearest(view,next.x,next.y,hwm_auto_center_radius,&group)) { next.x=group.x; next.y=group.y; }
            hwm_plane_transition_to(view,next.x,next.y,next.scale,true);
        }
    }
    // Content can shrink under a parked camera; glide back inside the strip.
    if(!view->strip_scrolling && !__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) &&
       (view->strip_offset>hwm_max_offset()+.5 || hwm_rubber)) hwm_scroll(view,fmin(view->strip_offset,hwm_max_offset()),true);
    bool dragging=hwm_drag_window!=0;
    double mark=hwm_now(), frame=hwm_frame_time(start);
    hwm_presented=frame;
    // Everything this frame changes is presented together.
    hwm_batch_hold=true;
    struct window *edge;
    EVENT_SECTION("drag_resize",
                  hwm_drag_autoscroll(view,start);
                  hwm_plane_resize_tick(view,start);
                  edge=window_manager_find_window(&g_window_manager,hwm_edge_window);
                  if(edge && !hwm_resize_owned) hwm_edge_update(edge,view));
    mark=hwm_prof_mark(HWM_PROF_DRAG,mark);
    bool active, render_pending=false;
    EVENT_SECTION("render", render_pending = hwm_render(view, frame); active = render_pending || edge!=NULL || hwm_drag_window!=0 ||
                  hwm_item_drag.confirmed || hwm_item_drag.waiting || hwm_item_drag.edge.side);
    // Name the first reason a frame requested another refresh. This also
    // distinguishes an animation from a new wake arriving during a tick.
    hwm_tick_reason=render_pending ? "render" : active ? "pointer" : "idle";
    EVENT_SECTION("split", if(hwm_tile_split_tick(view,start) && !active) { active=true; hwm_tick_reason="split"; });
    mark=hwm_prof_mark(HWM_PROF_RENDER,mark);
    EVENT_SECTION("extras",
                  if(hwm_render_shelf_floats(view,frame) && !active) { active=true; hwm_tick_reason="shelf"; };
                  if(hwm_render_satellites(view,frame) && !active) { active=true; hwm_tick_reason="panels"; };
                  if(hwm_render_transitions(frame) && !active) { active=true; hwm_tick_reason="transitions"; });
    mark=hwm_prof_mark(HWM_PROF_EXTRAS,mark);
    // PREVIEW spans this whole block; its border, batch release and hover
    // parts are also kept apart, to tell which one cost a slow frame.
    EVENT_SECTION("preview", if(hwm_preview_render(frame) && !active) { active=true; hwm_tick_reason="preview"; });
    double segment=hwm_now();
    EVENT_SECTION("border", if(hwm_plane_border_tick(view,frame) && !active) { active=true; hwm_tick_reason="border"; });
    EVENT_SECTION("labels", if(hwm_plane_labels_tick(view,frame) && !active) { active=true; hwm_tick_reason="labels"; });
    segment=hwm_prof_mark(HWM_PROF_BORDER,segment);
    EVENT_SECTION("resize_publish", hwm_plane_resize_publish(view));
    hwm_underlap_sync(view,start,true); // Collect a completed scan without waiting for WindowServer.
    EVENT_SECTION("batch_release", hwm_batch_release());
    EVENT_SECTION("guides", hwm_guide_tick(view,start));
    EVENT_SECTION("reveals", hwm_visibility_flush_reveals());
    if(hwm_alpha_resync && hwm_backend_ok) EVENT_SECTION("alpha_resync", hwm_alpha_resync_flush());
    if(hwm_fullscreen_probe_count) {
        if(!hwm_mouse_pan_active(start)) EVENT_SECTION("fullscreen_probe", hwm_fullscreen_probe_drain());
        active=true;
    }
    segment=hwm_prof_mark(HWM_PROF_RELEASE,segment);
    hwm_zoom_hover_tick(); // Its menu, popup and focus checks name themselves.
    hwm_prof_mark(HWM_PROF_HOVER,segment);
    mark=hwm_prof_mark(HWM_PROF_PREVIEW,mark);
    active |= hwm_nav_pending || hwm_settle_pending || hwm_zoom_detent_armed;
    if(hwm_close_tick(view,start)) active=true;
    if (__atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) active = true;
    EVENT_SECTION("feedback", hwm_feedback_tick(view,start));
    active |= hwm_feedback_animating(start);
    hwm_prof_mark(HWM_PROF_FEEDBACK,mark);
    if(dragging) { ++hwm_prof_drag_ticks; hwm_prof_mark(HWM_PROF_TICK_DRAGGING,start); }
    if (!active && hwm_focus_after_scroll && hwm_backend_ok) {
        hwm_focus_after_scroll = false;
        if(hwm_pointer_focus) { hwm_hold_focus(); }
        // This is focus inferred from a completed gesture, never an explicit
        // click.  Do not let it dismiss a just-opened menu or popup.
        if (g_window_manager.ffm_mode!=FFM_DISABLED && !hwm_guarded() && !hwm_pointer_focus && !hwm_focus_follow && !menu_focus_suppressed() && !popup_focus_suppressed()) {
            CGPoint cursor; SLSGetCurrentCursorLocation(g_connection,&cursor);
            struct window *target;
            EVENT_SECTION("settle_window_at_point", target = window_manager_find_window_at_point(&g_window_manager,cursor));
            if (target && window_manager_is_window_eligible(target)) {
                hwm_last_input = start; // A partially visible hover must not snap the viewport.
                EVENT_SECTION("settle_focus", window_manager_focus_window_without_raise(&target->application->psn,target->id));
            }
        }
    }
    static double save_deferred_since;
    if (!active && hwm_state_pending) {
        hwm_record_place(view);
        bool pressure=event_loop_has_urgent_input() || hwm_budget_frame_over(hwm_now()-start,hwm_display_hz);
        if(hwm_budget_defer(hwm_now(),&save_deferred_since,pressure,.25)) active=true;
        else EVENT_SECTION("save_state", hwm_ipc_layout(view); hwm_save_state());
    } else if(!hwm_state_pending) save_deferred_since=0;
    // A busy helper may still hold the newest position. A stationary grab
    // keeps the clock active even when rendering opens no new batch.
    if(hwm_backend_ok && (hwm_sa_plane_carried || hwm_sa_plane_pending_count)) {
        scripting_addition_batch_begin();
        if(!scripting_addition_batch_end_deferred()) hwm_batch_failed();
        if(!active && (hwm_sa_plane_carried || hwm_sa_plane_pending_count)) { active=true; hwm_tick_reason="delivery"; }
    }
    if (hwm_planes_paint_until) EVENT_SECTION("planes_paint", hwm_planes_paint_step(render_pending,start));
    double elapsed = (hwm_now()-start)*1000;
    ++hwm_frames;
    if (elapsed > (hwm_display_hz>1 ? 1000/hwm_display_hz : 8.34)) ++hwm_slow_frames;
    if (elapsed > hwm_max_frame_ms) hwm_max_frame_ms = elapsed;
    hwm_frame_log[hwm_frame_log_count%HWM_FRAME_LOG].time=start; hwm_frame_log[hwm_frame_log_count%HWM_FRAME_LOG].offset=hwm_rendered_offset;
    hwm_frame_log[hwm_frame_log_count%HWM_FRAME_LOG].camera_y=hwm_plane_y; hwm_frame_log[hwm_frame_log_count%HWM_FRAME_LOG].scale=hwm_plane_scale;
    hwm_frame_log[hwm_frame_log_count%HWM_FRAME_LOG].tick_ms=elapsed; hwm_frame_log[hwm_frame_log_count++%HWM_FRAME_LOG].latency_ms=latency;
    if(!active) hwm_tick_reason=__atomic_load_n(&hwm_wake_generation,__ATOMIC_SEQ_CST)!=wake_generation ? "wake" : "idle";
    else if(!strcmp(hwm_tick_reason,"idle")) hwm_tick_reason="input_or_feedback";
    hwm_tick_previous_active=active;
    // One failed command is retried on the very next frame, as one slow reply
    // usually is. A helper that keeps missing is retried by the housekeeping
    // timer: keeping the display clock awake for it would hold a ProMotion
    // panel at full refresh for as long as the helper is gone.
    if(active || (!hwm_backend_ok && !hwm_backend_misses)) __atomic_store_n(&hwm_active,true,__ATOMIC_RELEASE);
    else hwm_tick_idle(wake_generation);
}

static CVReturn hwm_display_tick(CVDisplayLinkRef link, const CVTimeStamp *now, const CVTimeStamp *out, CVOptionFlags inFlags, CVOptionFlags *outFlags, void *context)
{
    (void)link; (void)now; (void)inFlags; (void)outFlags; (void)context;
    if(out) __atomic_store_n(&hwm_vsync_host,out->hostTime,__ATOMIC_RELAXED);
    bool expected = false;
    if ((__atomic_load_n(&hwm_active, __ATOMIC_ACQUIRE) || hwm_stop_requested) &&
        __atomic_compare_exchange_n(&hwm_tick_pending, &expected, true, false, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
        __atomic_store_n(&hwm_tick_posted, read_os_timer(), __ATOMIC_RELAXED);
        event_loop_post(&g_event_loop, HORIZONTAL_TICK, NULL, 0);
    }
    return kCVReturnSuccess;
}

static void hwm_hold_focus(void)
{
    hwm_focus_guard=true; hwm_focus_guard_time=hwm_now();
    SLSGetCurrentCursorLocation(g_connection,&hwm_focus_guard_point);
    hwm_focus_after_scroll=false;
}
/* Called directly from the AX menu-open path.  It only clears focus inferred
 * from strip motion; keyboard navigation, clicks, and close handoffs retain
 * their explicit user intent. */
static void horizontal_cancel_automatic_focus(void)
{
    hwm_focus_after_scroll=false;
    hwm_hover_reset();
    hwm_focus_queue_cancel_automatic(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic);
}
static bool horizontal_hover_allowed(CGPoint point)
{
    if (hwm_overview_active || hwm_plane_selecting) return false;
    if (!hwm_ready || !hwm_focus_guard) return true;
    if (hypot(point.x-hwm_focus_guard_point.x,point.y-hwm_focus_guard_point.y)<.01) return false;
    hwm_focus_guard=false; return true;
}
static void horizontal_hover_received(struct window *window)
{
    hwm_hover_pid=window->application->pid; hwm_hover_time=hwm_now();
}
static void horizontal_activated(struct application *application)
{
    if (!hwm_ready) return;
    if(application->pid==hwm_hover_pid && hwm_now()-hwm_hover_time<.3) return;
    struct window *hover=window_manager_find_window(&g_window_manager,g_mouse_state.ffm_window_id);
    if (hover && hover->application==application) return;
    hwm_hold_focus(); hwm_last_input=0;
}
static void horizontal_deliberate_focus(struct window *window)
{ if(window) hwm_click_interaction(window->id,hwm_now()); }

static void horizontal_focused(struct window *window, struct view *view)
{
    if(window) atomic_store(&hwm_click_published_focus,window->id);
    if (!hwm_ready || hwm_paused || hwm_overview_active) return;
#ifdef HWM_TEST_FIXTURE_ONLY
    if(!window_manager_is_window_eligible(window)) return;
#endif
    hwm_workflow_note_explicit_focus(window,view);
    hwm_hold_focus();
    // A window in native fullscreen has a Space of its own: its level is macOS's.
    if(window_check_flag(window,WINDOW_FULLSCREEN) || window->strip_fullscreen_away) return;
    int layer=window->layer==LAYER_AUTO ? (window_check_flag(window,WINDOW_FLOAT)?LAYER_ABOVE:LAYER_BELOW) : window->layer;
    scripting_addition_set_layer(window->id,layer);
    /* Focus given to a window on another display's plane (Command-Tab, the
     * Dock, an application bringing itself forward) makes that plane live,
     * so its camera can show the window. Hover never does: it focuses only
     * on the plane under the pointer, and a late report of focus on the
     * plane just left must not take the pointer's plane away from it. */
    if(view && view->layout==VIEW_STRIP && !hwm_view_live(view) && view_find_window_node(view,window->id)) {
        bool hovered=window->application->pid==hwm_hover_pid && hwm_now()-hwm_hover_time<.6;
        int plane=hwm_display_planes_for_space(&hwm_planes,view->sid);
        if(hovered || plane<0 || !hwm_planes_switchable(false)) return;
        hwm_planes_activate(plane);
    }
    // Focus that lands on another strip (the Dock, Command-Tab, a mark) brings that strip into view.
    if (!hwm_plane_pointer_owned() && hwm_shelf_of(window)!=hwm_shelf && ((view && view->layout==VIEW_STRIP && view_find_window_node(view,window->id)) || window->strip_float_homed)) {
        hwm_shelf_go(hwm_shelf_of(window),false);
        if (view && hwm_shelf==hwm_shelf_of(window) && view_find_window_node(view,window->id)) hwm_scroll(view,hwm_center_target(view,window),true);
        return;
    }
    // Keyboard navigation has already aimed the camera at its cursor. Focus
    // reports for windows it passed on the way must not pull the camera back.
    if (hwm_nav_window && hwm_now()-hwm_nav_time<.6) return;
    // A camera transition already in flight was asked for explicitly. Revealing
    // from here would stop it, freezing a zoom part-way at a fractional scale.
    if ((window->id==hwm_preserve_focus_window && hwm_now()<hwm_preserve_focus_until) || !view || view->layout!=VIEW_STRIP || hwm_close_target || hwm_plane_pointer_owned() ||
        hwm_camera_animating || __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) || hwm_now()-hwm_last_input<.15) return;
    CGRect bounds=hwm_bounds(view); HWMPlaneCamera current={view->strip_target_offset,hwm_plane_camera_y(hwm_now()),hwm_plane_scale}, next;
    HWMPlaneRect world=hwm_plane_frame_rect(view,window);
    if(hwm_plane_reveal(current,world,(HWMPlaneRect){0,0,bounds.size.width,bounds.size.height},&next))
        hwm_plane_set_camera(view,next.x,next.y,true);
}
static void horizontal_unmanaging(struct window *window)
{
    if(hwm_ready && window) hwm_plane_abort_interaction(window,HWM_PLANE_INTERRUPT_UNMANAGE);
    hwm_snap_index_invalidate();
}
#include "plane_close.m"
static int hwm_underlap_count; // Defined with the rest of menu_bar_underlap.m.
static void horizontal_removing(struct window *window, bool whole_app)
{
    if (!hwm_ready || !window) return;
    hwm_snap_index_invalidate();
    hwm_plane_abort_interaction(window,HWM_PLANE_INTERRUPT_DESTROY);
    if(hwm_paused) return;
    if(hwm_nav_window==window->id) hwm_focus_queue_clear(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic);
    hwm_close_prepare(window,whole_app);
}

static struct window_node *hwm_focused_node(struct view *view)
{
    return view ? view_find_window_node(view, g_window_manager.focused_window_id) : NULL;
}
static uint64_t hwm_column_of(struct window *w) { return w->strip_full_width ? ((uint64_t)w->id<<32)|w->id : (w->strip_column ? w->strip_column : w->id); }
/* Camera offset that centres a tile; one wider than the viewport shows its left edge. */
static double hwm_center_target(struct view *view,struct window *w)
{
    double viewport=hwm_bounds(view).size.width/hwm_plane_scale;
    HWMPlaneRect r=hwm_plane_frame_rect(view,w);
    return r.width>=viewport ? r.x : hstrip_center_offset(r.x,r.width,viewport);
}
/* The visible window of the column one step left (-1) or right (+1). */
static struct window *hwm_neighbor_column(struct view *view,struct window *from,int direction)
{
    uint64_t own=hwm_column_of(from), found=0; bool seen=false;
    struct window *result=NULL;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=hwm_tile(n->window_list[i]); if(!w || w->strip_close_ghost) continue;
        uint64_t column=hwm_column_of(w);
        if(column==own) { seen=true; if(direction<0) return result; continue; }
        if(direction<0) {
            // Remember the latest column to the left, preferring its shown tab / top row.
            if(column!=found) { found=column; result=w; }
            else if(hwm_workflow_tab_hidden(result) && !hwm_workflow_tab_hidden(w)) result=w;
        } else if(seen) {
            if(!found) { found=column; result=w; }
            else if(column!=found) return result;
            else if(hwm_workflow_tab_hidden(result) && !hwm_workflow_tab_hidden(w)) result=w;
        }
    }
    return direction>0 ? result : NULL;
}
/* Keyboard navigation aims the camera and the border immediately and applies
 * the real focus once the keys rest. Activating every window passed on the way
 * is what made quick presses stutter. */
static void hwm_nav_flush(void)
{
    if(hwm_plane_pointer_owned()) { hwm_focus_queue_clear(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic); return; }
    if(!hwm_nav_pending) return;
    bool suppressed = hwm_nav_automatic && (menu_focus_suppressed() || popup_focus_suppressed());
    uint32_t target = hwm_nav_window;
    if(!hwm_focus_queue_take(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic, suppressed)) {
        // A strip motion may have queued focus before the user opened a menu.
        // Drop it instead of firing after dismissal; the next real hover can
        // choose a target normally.
        return;
    }
    struct window *w=window_manager_find_window(&g_window_manager,target);
    if(!w) return;
    hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=hwm_now()+.6;
    hwm_workflow_note_explicit_focus(w,hwm_view());
    window_manager_focus_window_with_raise(&w->application->psn,w->id,w->ref);
}
static struct window *hwm_nav_base(struct view *view)
{
    if(!view) return window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
    struct window *w=hwm_nav_window && hwm_now()-hwm_nav_time<.6 ? window_manager_find_window(&g_window_manager,hwm_nav_window) : NULL;
    if(w && view && view_find_window_node(view,w->id)) return w;
    return window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
}
/* The window a command should act on: the navigation cursor while it leads
 * the reported focus, otherwise the focused window. */
static struct window *hwm_action_window(void)
{
    struct view *view=hwm_view(); struct window *w=hwm_nav_base(view);
    // A tile of a strip that is out of view is not something a command should reach.
    return w && view && hwm_shelf_of(w)!=hwm_shelf && view_find_window_node(view,w->id) ? NULL : w;
}
static void hwm_nav_to(struct view *view,struct window *target)
{
    if(hwm_plane_pointer_owned()) return;
    double now=hwm_now();
    hwm_focus_queue_enqueue(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic, target->id, false); hwm_nav_time=now; hwm_last_input=now;
    hwm_hold_focus();
    // Chosen: the window under a still pointer does not take focus as the camera rests.
    hwm_preserve_focus_window=target->id; hwm_preserve_focus_until=now+.8;
    HWMPlaneRect frame=hwm_plane_frame_rect(view,target);
    // Taller than the screen: its top in view, so the title bar is not under the menu bar.
    double visible=hwm_bounds(view).size.height/hwm_plane_scale;
    hwm_plane_set_camera(view,hwm_center_target(view,target),frame.height>visible ? frame.y : frame.y+frame.height*.5-visible*.5,true);
    hwm_feedback_focus(NULL,target);
}

#include "plane_selection.m"
/* When the strip is moved under a still pointer, the window that ends up
 * beneath it takes focus without the pointer having to move. Which window
 * that will be is known the moment the camera is given its destination
 * `offset`, so focus does not wait for the strip to arrive. (In centre mode
 * the window brought to the middle of the screen is chosen instead.) Empty
 * desktop under the pointer changes nothing. This reuses the navigation
 * cursor: the border leads and activation follows once the gesture is over. */
static void hwm_focus_follow_to(struct view *view,double offset)
{
    if(!hwm_focus_follow || !view || hwm_drag_window || hwm_overview_active) return;
    CGRect bounds=hwm_bounds(view);
    CGPoint pointer=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
    if(hwm_focus_follow==2) {
        if(SLSGetCurrentCursorLocation(g_connection,&pointer)!=kCGErrorSuccess) return;
        // A floating window under the pointer stays in charge: it does not move with the strip.
        bool covered=false;
        table_for(struct window *f,g_window_manager.window, {
            CGRect frame=CGRectNull;
            if(!covered && f->is_root && window_check_flag(f,WINDOW_FLOAT) && !window_check_flag(f,WINDOW_MINIMIZE) && !f->application->is_hidden &&
               window_manager_is_window_eligible(f) && SLSGetWindowBounds(g_connection,f->id,&frame)==kCGErrorSuccess && CGRectContainsPoint(frame,pointer)) covered=true;
        })
        if(covered) return;
    }
    double x=offset+(pointer.x-bounds.origin.x)/hwm_plane_scale, y=hwm_plane_y_target+(pointer.y-bounds.origin.y)/hwm_plane_scale, gap=view->window_gap*.5;
    struct window *target=NULL;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n && !target;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=hwm_tile(n->window_list[i]);
        if(!w || w->strip_close_ghost || !w->strip_initialized || hwm_workflow_tab_hidden(w)) continue;
        // Half the gap on each side belongs to the nearer window, so the pointer is rarely over nothing.
        if(x<w->strip_world_x-gap || x>w->strip_world_x+w->strip_width+gap) continue;
        if(y<w->strip_world_y-gap || y>w->strip_world_y+w->strip_height+gap) continue;
        target=w; break;
    }
    struct window *current=hwm_action_window();
    if(!target || target==current) return;
    // In centre mode, staying within the focused column keeps the row already in use.
    if(hwm_focus_follow==1 && current && view_find_window_node(view,current->id) && hwm_column_of(current)==hwm_column_of(target)) return;
    // Do this only after finding a possible target.  Native menu notification
    // state is cheap to check; popup enumeration is then avoided for empty
    // canvas movement and neither automatic border nor queue changes occur.
    if(menu_focus_suppressed() || popup_focus_suppressed()) return;
    hwm_focus_queue_enqueue(&hwm_nav_window, &hwm_nav_pending, &hwm_nav_automatic, target->id, true); hwm_nav_time=hwm_now();
    hwm_hold_focus();
    hwm_feedback_focus(NULL,target);
}
static void hwm_commit_order(struct view *view,HStripColumnItem *items,size_t count)
{
    struct window_node *slot=hwm_slot(window_node_find_first_leaf(view->root));
    for(size_t i=0;i<count && slot;i++) {
        struct window_node *found=view_find_window_node(view,(uint32_t)items[i].id);
        if(!found) continue;
        if(found!=slot) window_node_swap_window_list(found,slot);
        slot=hwm_slot(window_node_find_next_leaf(slot));
    }
}
/* Move the focused window's whole column: -1/+1 swap it with the neighbouring
 * column, -2/+2 send it to the start or end of the strip. Stacks travel intact. */
static bool hwm_move_column(struct view *view,struct window *window,int mode)
{
    CGRect bounds=hwm_bounds(view); HStripColumnItem *items=NULL;
    size_t count=hwm_items(view,bounds,&items); if(!items) return false;
    HStripColumnItem *mine=calloc(count?count:1,sizeof(*mine)),*rest=calloc(count?count:1,sizeof(*rest));
    size_t mine_count=0,rest_count=0,position=0; uint64_t own=hwm_column_of(window); bool ok=mine && rest;
    for(size_t i=0;ok && i<count;i++) {
        if(hstrip_columns_key(&items[i])==own) { if(!mine_count) position=rest_count; mine[mine_count++]=items[i]; }
        else rest[rest_count++]=items[i];
    }
    size_t insert=position;
    if(ok && mine_count) {
        if(mode==-2) insert=0;
        else if(mode==2) insert=rest_count;
        else if(mode<0 && position>0) {
            uint64_t key=hstrip_columns_key(&rest[position-1]); insert=position-1;
            while(insert>0 && hstrip_columns_key(&rest[insert-1])==key) --insert;
        } else if(mode>0 && position<rest_count) {
            uint64_t key=hstrip_columns_key(&rest[position]); insert=position+1;
            while(insert<rest_count && hstrip_columns_key(&rest[insert])==key) ++insert;
        }
    }
    ok=ok && mine_count && insert!=position;
    if(ok) {
        hwm_undo_capture();
        memcpy(items,rest,insert*sizeof(*items));
        memcpy(items+insert,mine,mine_count*sizeof(*items));
        memcpy(items+insert+mine_count,rest+insert,(rest_count-insert)*sizeof(*items));
        hwm_commit_order(view,items,count);
        hwm_layout(view,true);
        // Follow the window: it stays under the user's eyes while the strip rearranges.
        hwm_scroll(view,hwm_center_target(view,window),true);
        hwm_hold_focus();
    }
    free(items); free(mine); free(rest);
    return ok;
}
static void hwm_spawn(NSString *command)
{
    if(!command.length) return;
    hwm_hold_focus();
    NSString *copy=[command copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSTask *task=[[[NSTask alloc] init] autorelease]; task.launchPath=@"/bin/sh";
        task.arguments=@[@"-c",copy];
        NSError *error=nil;
        if(![task launchAndReturnError:&error]) { warn("Tana2D: launch failed: %s\n",error.localizedDescription.UTF8String); hwm_hud([NSString stringWithFormat:@"Could not run: %@",copy]); }
        [copy release];
    });
}
#include "overview_runtime.m"

static bool hwm_bundle_safe(NSString *bundle);
/* Opens (or brings forward) the browser macOS opens web links with. Asked
 * each time, so a new default browser applies at once. */
static NSString *hwm_default_browser_command(void)
{
    NSURL *app=[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
    NSString *bundle=app ? [NSBundle bundleWithURL:app].bundleIdentifier : nil;
    return hwm_bundle_safe(bundle) ? [NSString stringWithFormat:@"open -b '%@'",bundle] : @"open -b com.apple.Safari";
}

static void hwm_action(int action)
{
    if(action==HWM_CANCEL_DRAG) { hwm_cancel_drag(); return; }
    if(action==HWM_OVERVIEW) {
        if(atomic_load(&hwm_workspace_browsing)) hwm_browse_return(hwm_view());
        else hwm_plane_fit_all(hwm_view());
        return;
    }
    if(action==HWM_OVERVIEW_CANCEL) { hwm_browse_return(hwm_view()); return; }
    if (action==HWM_TERMINAL || action==HWM_BROWSER) {
        hwm_spawn(action==HWM_TERMINAL ? (hwm_terminal_command ?: @"open -na Ghostty")
                                       : (hwm_browser_command ?: hwm_default_browser_command()));
        return;
    }
    if (action == HWM_QUIT) { hwm_shutdown(); return; }
    struct view *view = hwm_view();
    struct window *window = hwm_action_window();
    struct window_node *node = view && window ? view_find_window_node(view, window->id) : NULL;
    if (action == HWM_PAUSE) {
        horizontal_overview_done();
        hwm_cancel_closing();
        hwm_paused = !hwm_paused;
        if(hwm_paused) {
            hwm_plane_abort_interaction(NULL,HWM_PLANE_INTERRUPT_PAUSE); hwm_plane_reset_all_transforms(); hwm_visibility_restore_all();
            /* No frame runs while paused, and frames are what hide the
             * outline, the window names and the other overlays: they stayed
             * where the windows had been drawn. */
            hwm_guides_hide(); hwm_feedback_hide(); hwm_preview_hide_immediately();
            (void)hwm_plane_labels_present(NULL,0,CGRectNull,0,hwm_now());
        }
        hwm_alpha_sync(hwm_paused);
        hwm_hud(hwm_paused ? @"Tana2D paused. Windows stay where they are." : @"Tana2D resumed");
        hwm_menu_status();
        __atomic_store_n(&hwm_active,false,__ATOMIC_RELEASE);
        if (!hwm_paused) {
            table_for (struct window *w, g_window_manager.window, { w->strip_last_frame = CGRectNull; })
            hwm_layout(view,true);
        }
        return;
    }
    if (hwm_paused || !view) return;
    if (action == HWM_HOME) { hwm_plane_set_camera(view,0,0,true); hwm_focus_follow_to(view,0); return; }
    if (action == HWM_REFLOW) {
        table_for (struct window *w, g_window_manager.window, { w->strip_last_frame = CGRectNull; })
        hwm_layout(view,true); return;
    }
    if (!window) return;
    if((!window->ref || window->application->firefox_ax_unavailable) &&
       (action==HWM_CLOSE || action==HWM_FLOAT || action==HWM_FULL)) {
        hwm_hud(@"Firefox Accessibility is unavailable · use the app’s window controls");
        return;
    }
    if(action==HWM_CLOSE) {
        if(node && !window->strip_close_pending && !window->strip_close_ghost) {
            // Give up the window's place now: its neighbours close in while it
            // fades, instead of waiting for the application to finish closing.
            window->strip_close_ghost=true; window->strip_ghost_time=hwm_now();
            hwm_layout(view,true);
        }
        hwm_close_animated(window); return;
    }
    if (action == HWM_FLOAT) {
        bool should_float = !window_check_flag(window, WINDOW_FLOAT);
        if (should_float) {
            CGRect bounds = hwm_bounds(view);
            if(!hwm_plane_reset_transform(window)) return;
            window_manager_make_window_floating(&g_space_manager,&g_window_manager,window,true,true);
            double width = fmin(window->strip_width > 0 ? window->strip_width : 800,bounds.size.width*.8);
            CGRect target=CGRectMake(bounds.origin.x+(bounds.size.width-width)/2,bounds.origin.y+bounds.size.height*.12,width,bounds.size.height*.76);
            // A window that has floated before returns to where it floated.
            CGRect saved=window->strip_float_saved;
            if(saved.size.width>=200 && saved.size.height>=160 && CGRectIntersectsRect(saved,CGRectInset(bounds,40,40))) target=saved;
            hwm_float_to(window,target);
            scripting_addition_set_layer(window->id,LAYER_ABOVE);
        } else {
            CGRect current=window->strip_float_animating ? window->strip_float_target : CGRectNull;
            if(!CGRectIsNull(current) || SLSGetWindowBounds(g_connection,window->id,&current)==kCGErrorSuccess) window->strip_float_saved=current;
            window->strip_float_animating=false; window->strip_float_full=false;
            window_manager_make_window_floating(&g_space_manager,&g_window_manager,window,false,true);
            hwm_layout(view,true);
            horizontal_focused(window,view);
        }
        return;
    }
    if (!node) {
        if (action == HWM_FULL) {
            CGRect bounds = hwm_bounds(view);
            if (!window->strip_float_full) {
                SLSGetWindowBounds(g_connection,window->id,&window->strip_float_restore);
                hwm_float_to(window,bounds);
            } else {
                CGRect f=window->strip_float_restore;
                hwm_float_to(window,f);
            }
            window->strip_float_full=!window->strip_float_full;
        }
        return;
    }
    if (action == HWM_FULL) {
        if (!window->strip_full_width) window->strip_saved_width = window->strip_width;
        window->strip_full_width = !window->strip_full_width;
        if (!window->strip_full_width) window->strip_width = window->strip_saved_width;
        hwm_layout(view,true);
        hwm_scroll(view, window->strip_world_x, true);
    } else if (action == HWM_CENTER) {
        CGRect bounds = hwm_bounds(view);
        HWMPlaneRect frame = hwm_plane_frame_rect(view,window);
        hwm_plane_set_camera(view,frame.x+(frame.width-bounds.size.width/hwm_plane_scale)*.5,
                             frame.y+(frame.height-bounds.size.height/hwm_plane_scale)*.5,true);
    } else if (action == HWM_LEFT || action == HWM_RIGHT) {
        struct window *base=hwm_nav_base(view);
        struct window *next=base && view_find_window_node(view,base->id) ? hwm_neighbor_column(view,base,action==HWM_LEFT?-1:1) : NULL;
        if (next) hwm_nav_to(view,next);
        else if (base && view_find_window_node(view,base->id)) hwm_scroll(view,hwm_center_target(view,base),true);
    } else if (action == HWM_MOVE_LEFT || action == HWM_MOVE_RIGHT || action == HWM_MOVE_FIRST || action == HWM_MOVE_LAST) {
        double step=fmax(80,view->window_gap+80);
        if(action==HWM_MOVE_LEFT) window->strip_world_x-=step;
        else if(action==HWM_MOVE_RIGHT) window->strip_world_x+=step;
        else if(action==HWM_MOVE_FIRST) window->strip_world_x=view->strip_target_offset;
        else window->strip_world_x=view->strip_target_offset+hwm_bounds(view).size.width-window->strip_width;
        hwm_layout(view,true);
    }
}

/* The action bound to a key press, if any. */
static bool hwm_key_carries_function(int code)
{
    static const int keys[]={123,124,125,126, // arrows
        122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90}; // F1-F20
    for(size_t i=0;i<sizeof keys/sizeof *keys;i++) if(keys[i]==code) return true;
    return false;
}
static NSString *hwm_shortcut_action(CGEventRef event,int code)
{
    CGEventFlags flags=CGEventGetFlags(event);
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    NSString *name=[snapshot actionForKeyCode:(unsigned short)code modifiers:(NSUInteger)flags];
    // macOS tags physical arrow and function keys with Function even without
    // an Fn chord (a laptop's top row needs Fn held to send F11 at all).
    if(!name && hwm_key_carries_function(code)) name=[snapshot actionForKeyCode:(unsigned short)code modifiers:((NSUInteger)flags&~NSEventModifierFlagFunction)];
    name=[[name retain] autorelease];
    [snapshot release];
    return name;
}
typedef struct { CGEventType type; CGPoint event,cursor; double dx,dy; uint64_t time; } HWMInputTrace;
static HWMInputTrace hwm_input_trace[1024];
static size_t hwm_input_trace_count;
static pthread_mutex_t hwm_input_trace_lock=PTHREAD_MUTEX_INITIALIZER;
static _Atomic bool hwm_input_trace_enabled;
static void horizontal_input_trace(CGEventType type,CGEventRef event)
{
    if(!atomic_load(&hwm_input_trace_enabled) || (type!=kCGEventLeftMouseDown && type!=kCGEventLeftMouseDragged && type!=kCGEventLeftMouseUp)) return;
    HWMInputTrace row={.type=type,.event=CGEventGetLocation(event),.time=CGEventGetTimestamp(event),
        .dx=CGEventGetDoubleValueField(event,kCGMouseEventDeltaX),.dy=CGEventGetDoubleValueField(event,kCGMouseEventDeltaY)};
    SLSGetCurrentCursorLocation(g_connection,&row.cursor);
    pthread_mutex_lock(&hwm_input_trace_lock);
    hwm_input_trace[hwm_input_trace_count++%1024]=row;
    pthread_mutex_unlock(&hwm_input_trace_lock);
}
static void hwm_drag_decline_docking(void);
#include "plane_mouse_pan.m"
static bool horizontal_event(CGEventType type, CGEventRef event)
{
    if (!hwm_ready) return false;
    if(!hwm_paused && !hwm_suspended && (type==kCGEventMouseMoved || type==kCGEventLeftMouseDragged))
        tana_locator_sample(CGEventGetLocation(event));
    if(type==kCGEventMouseMoved && atomic_load(&hwm_input_guard.down) &&
       !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft))
        hwm_guard_up(&hwm_input_guard,hwm_now()); // macOS sometimes takes the final up of a drag.
    if(type==kCGEventLeftMouseDown || type==kCGEventRightMouseDown || type==kCGEventOtherMouseDown ||
       type==kCGEventKeyDown || type==kCGEventScrollWheel)
        atomic_fetch_add(&hwm_close_input,1);
    if(type==kCGEventLeftMouseDown) hwm_guard_down(&hwm_input_guard);
    if(type==kCGEventLeftMouseDragged) hwm_guard_drag(&hwm_input_guard);
    if(type==kCGEventLeftMouseUp || type==kCGEventTapDisabledByTimeout || type==kCGEventTapDisabledByUserInput)
        hwm_guard_up(&hwm_input_guard,hwm_now());
    if(type==kCGEventKeyDown && !(CGEventGetFlags(event)&(kCGEventFlagMaskCommand|kCGEventFlagMaskControl)))
        atomic_store(&hwm_input_guard.typed_until,hwm_now()+.42);
    if(type==kCGEventLeftMouseDown || type==kCGEventTapDisabledByTimeout || type==kCGEventTapDisabledByUserInput)
        hwm_click_native_cancel(false);
    if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53)
        hwm_click_native_cancel(true);
    if(type==kCGEventLeftMouseUp) hwm_plane_native_click_finish();
    if(type==kCGEventLeftMouseDown || type==kCGEventRightMouseDown || type==kCGEventOtherMouseDown ||
       type==kCGEventLeftMouseDragged || type==kCGEventRightMouseDragged || type==kCGEventOtherMouseDragged) {
        atomic_store(&hwm_pinch_interrupt_timestamp,CGEventGetTimestamp(event));
        atomic_fetch_add(&hwm_pinch_interrupt_generation,1);
        atomic_store(&hwm_contact_pinch_system,0);
    }
    // Complete a held application down before forwarding a chorded button.
    if(hwm_plane_content_down && (type==kCGEventRightMouseDown || type==kCGEventOtherMouseDown)) {
        if(hwm_plane_pick_event(type,event)) return true;
        atomic_store(&hwm_plane_tap_captured,false);
        atomic_store(&hwm_plane_tap_aborted_up_pending,false);
        return false;
    }
    // Finish an owned press even if the cursor leaves the display or the
    // manager is paused. A fresh down also retires a lost release.
    if(type==kCGEventMouseMoved && hwm_middle.down &&
       !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonCenter))
        hwm_middle_clear();
    if((type==kCGEventOtherMouseDown || type==kCGEventOtherMouseDragged || type==kCGEventOtherMouseUp) &&
       CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber)==kCGMouseButtonCenter) {
        if(type==kCGEventOtherMouseDown) hwm_middle_clear();
        else if(hwm_middle.down) {
            return hwm_middle_update(CGEventGetLocation(event),type==kCGEventOtherMouseUp);
        }
    }
    if(atomic_load(&hwm_resize_captured) && hwm_plane_resize_event(type,event)) {
        hwm_plane_interaction_tap_note_plane_event(type); return true;
    }
    if(hwm_plane_interaction_tap_consume_aborted_up(type)) return true;
    if (type == kCGEventKeyUp) {
        int code = (int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if (code >= 0 && code < 128 && hwm_keys[code]) {
            hwm_keys[code] = false;
            if(code==hwm_spring_key) {
                hwm_spring_key=-1;
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_SPRING_END);
            } else if(code==49) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("drag-overview-end"),HWM_NAMED_ACTION);
            return true;
        }
    }
    if(type==kCGEventRightMouseUp || type==kCGEventOtherMouseUp || type==kCGEventRightMouseDragged || type==kCGEventOtherMouseDragged) {
        unsigned button=(unsigned)CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
        if(button<32 && (hwm_zoom_buttons&(1u<<button))) {
            if(type==kCGEventRightMouseUp || type==kCGEventOtherMouseUp) hwm_zoom_buttons&=~(1u<<button);
            return true;
        }
    }
    // Finish our own stream before allowing unrelated events to pass through.
    static HWMPlaneScrollOwnership ownership;
    bool editing=NSApp.keyWindow && (NSApp.keyWindow==[TanaSetup shared].window || NSApp.keyWindow==[TanaPalette shared].panel);
    if(type==kCGEventScrollWheel) {
        int phase=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase);
        int momentum=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase);
        bool blocked=editing || hwm_paused || hwm_suspended || atomic_load(&hwm_plane_hidden) ||
            hwm_overview_active || mission_control_is_active() ||
            (!hwm_plane_select_click && [NSRunLoop.currentRunLoop.currentMode isEqualToString:NSEventTrackingRunLoopMode]);
        bool interrupted=atomic_exchange(&hwm_scroll_interrupt,false) || blocked ||
            (atomic_load(&hwm_contact_pinch_state)==2 && !hwm_pinch_button_down());
        HWMScrollRetirement retired=hwm_scroll_retire(&ownership,phase,momentum,interrupted);
        if(retired.abort) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_PAN_ABORT);
        if(retired.consume) return true;
        if(blocked) return false;
    }
    if(editing && type!=kCGEventTapDisabledByTimeout && type!=kCGEventTapDisabledByUserInput) return false;
    if(hwm_overview_active && (type==kCGEventKeyDown || type==kCGEventKeyUp) &&
       (CGEventGetFlags(event)&(kCGEventFlagMaskControl|kCGEventFlagMaskAlternate))==(kCGEventFlagMaskControl|kCGEventFlagMaskAlternate)) return false;
    // Let the engine's own Space-recovery gesture reach Dock.
    if ((type == 29 || type == 30) && CGEventGetIntegerValueField(event,kCGEventSourceUnixProcessID) == getpid()) return false;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        hwm_spring_key=-1;
        hwm_plane_content_discard();
        hwm_workspace_cancel();
        (void)hwm_plane_interaction_tap_abort();
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_PLANE_INTERRUPT);
        hwm_swiping = false;
        if(hwm_overview_active) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_OVERVIEW_CANCEL);
        __atomic_store_n(&__pending_gesture,false,__ATOMIC_RELEASE);
        return false;
    }
    /* A fullscreen application covers the plane: clicks, drags, scrolling
     * and gestures are its own and must never pick, resize or pan tiles that
     * are not on screen. Keys still reach the shortcuts (F11 leaves
     * fullscreen). Interactions in progress were retired when it came
     * forward, and their releases were consumed above. */
    if(atomic_load(&hwm_plane_hidden) && type!=kCGEventKeyDown) return false;
    if(hwm_paused) {
        // Keep the configured ways to resume reachable without a status menu.
        if(type!=kCGEventKeyDown) return false;
        int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if(code<0 || code>=128) return false;
        if(CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat)) return hwm_keys[code];
        NSString *name=hwm_shortcut_action(event,code);
        if(![name isEqual:@"pause"] && ![name isEqual:@"commands"] && ![name isEqual:@"palette"]) return false;
        hwm_keys[code]=true;
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(name.UTF8String),HWM_NAMED_ACTION);
        return true;
    }
    if(!hwm_plane_select_click && [NSRunLoop.currentRunLoop.currentMode isEqualToString:NSEventTrackingRunLoopMode]) return false;
    if((hwm_plane_selecting || atomic_load(&hwm_workspace_browsing)) && !hwm_plane_select_click &&
       (type==kCGEventLeftMouseDown || type==kCGEventLeftMouseUp || type==kCGEventRightMouseDown || type==kCGEventRightMouseUp) &&
       !hwm_zoom_workspace_contains(CGEventGetLocation(event))) return false;
    // Never take over a press which began in an application.
    if(type==kCGEventOtherMouseUp || type==kCGEventOtherMouseDragged) return false;
    if(type==kCGEventOtherMouseDown) {
        unsigned button=(unsigned)CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
        if(button==kCGMouseButtonCenter)
            return hwm_mouse_direct_allowed(event) &&
                !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonRight) &&
                hwm_middle_begin(event);
        int direction=hwm_mouse_history_direction(button);
        if(!direction || hwm_overview_active || hwm_plane_select_click ||
           !hwm_zoom_workspace_contains(CGEventGetLocation(event)) ||
           (CGEventGetFlags(event)&(kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|kCGEventFlagMaskCommand|kCGEventFlagMaskShift)))
            return false;
        hwm_zoom_buttons|=1u<<button;
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,direction<0 ? HWM_BROWSE_BACK : HWM_BROWSE_FORWARD);
        return true;
    }
    if(atomic_load(&hwm_workspace_browsing) && hwm_plane_resize_event(type,event)) {
        if(type==kCGEventLeftMouseDown) hwm_click_native_pending=0;
        hwm_plane_interaction_tap_note_plane_event(type); return true;
    }
    // Shift-click marks only in explicit workspace browsing. Keep its
    // complete stream separate from the app and from plane dragging.
    static bool marking;
    if(type==kCGEventLeftMouseDown) {
        marking=false;
        if(atomic_load(&hwm_workspace_browsing) &&
           (CGEventGetFlags(event)&(kCGEventFlagMaskCommand|kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|kCGEventFlagMaskShift))==kCGEventFlagMaskShift) {
            marking=true;
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_MARK_CLICK);
            return true;
        }
    }
    if(marking && (type==kCGEventLeftMouseDragged || type==kCGEventLeftMouseUp)) {
        if(type==kCGEventLeftMouseUp) marking=false;
        return true;
    }
    if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==49 &&
       hwm_drag_window && (!hwm_drag_native || hwm_drag_native_moved) && !hwm_drag_native_finishing) {
        if(!hwm_keys[49]) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("drag-overview"),HWM_NAMED_ACTION);
        hwm_keys[49]=true; return true;
    }
    if(hwm_plane_pick_event(type,event)) { hwm_plane_interaction_tap_note_plane_event(type); return true; }
    if(hwm_plane_replay_down) {
        atomic_store(&hwm_plane_tap_captured,false);
        atomic_store(&hwm_plane_tap_aborted_up_pending,false);
    }
    if(hwm_plane_resize_event(type,event)) {
        if(type==kCGEventLeftMouseDown) hwm_click_native_pending=0;
        hwm_plane_interaction_tap_note_plane_event(type); return true;
    }
    if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53 &&
       !hwm_edge_window && (!hwm_drag_window || (hwm_drag_native && !hwm_drag_native_moved))) {
        uint64_t generation=hwm_pointer_sample_generation_for_event(kCGEventLeftMouseDragged);
        if(hwm_pointer_sample_generation_is_active(generation)) {
            atomic_store(&hwm_item_cancelled,generation);
            return false; // The application owns Escape during drag-and-drop.
        }
    }
    if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53 && hwm_drag_window && hwm_drag_native) {
        hwm_keys[53]=true; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("decline-tiling"),HWM_NAMED_ACTION); return true;
    }
    if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53 && hwm_drag_window && !hwm_drag_native) {
        hwm_keys[53]=true; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_CANCEL_DRAG); return true;
    }
    if(hwm_spring_key>=0 && type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53) {
        hwm_keys[53]=true;
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_SPRING_CANCEL);
        return true;
    }
    // Only bare Return confirms a selection. Let modified Return reach
    // its configured shortcut or the app, including page breaks in Docs.
    if((hwm_plane_selecting || atomic_load(&hwm_workspace_browsing)) && type==kCGEventKeyDown &&
       (CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==53 ||
        (CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==36 && !(CGEventGetFlags(event)&TanaShortcutModifiers) && !hwm_shortcut_action(event,36)))) {
        int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        hwm_keys[code]=true;
        if(code==53 && hwm_mouse_browsing()) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_OVERVIEW_CANCEL);
        else event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("actual-size"),HWM_NAMED_ACTION);
        return true;
    }
    if(hwm_tab_click && type==kCGEventLeftMouseUp) { hwm_tab_click=false; return true; }
    if(!hwm_overview_active && type==kCGEventLeftMouseDown) {
        NSDictionary *tab=[[TanaFeedback shared] tabAt:CGEventGetLocation(event)];
        if(tab) { hwm_tab_click=true; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,[tab retain],HWM_TAB_SELECT); return true; }
    }
    if(type==kCGEventKeyDown && hwm_key_capture) {
        int mode=atomic_exchange(&hwm_key_capture,0), code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        // Asked for and never answered: after a few seconds the key is an ordinary key again.
        if(mode && code>=0 && code<128 && (double)(read_os_timer()-hwm_key_capture_time)/(double)read_os_freq()<4) {
            hwm_keys[code]=true;
            if(code!=53) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(uintptr_t)(code|(mode<<8)),HWM_MARK_KEY);
            return true;
        }
    }
    if(hwm_overview_active && (type==kCGEventLeftMouseDown || type==kCGEventMouseMoved ||
       type==kCGEventLeftMouseDragged || type==kCGEventLeftMouseUp)) {
        // Fully transparent AppKit pixels are click-through. Route the global
        // pointer stream to the selector before ordinary app/drag handling.
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_OVERVIEW_POINTER);
        return true;
    }
    if(hwm_overview_active && type==30 && CGEventGetIntegerValueField(event,110)==23) return true;
    if(hwm_overview_active && type==kCGEventKeyDown) {
        int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if(code>=0 && code<128) hwm_keys[code]=true;
        // The shortcuts that open the overview also close it; every other key belongs to the overview itself.
        NSString *bound=hwm_shortcut_action(event,code);
        if([bound hasPrefix:@"overview"]) {
            if(!CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat)) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(bound.UTF8String),HWM_NAMED_ACTION);
            return true;
        }
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_OVERVIEW_KEY);
        return true;
    }
    if (type == kCGEventKeyDown) {
        int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if(code==53 && hwm_drag_window && !hwm_drag_native) {
            hwm_keys[code]=true;
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_CANCEL_DRAG); return true;
        }
        bool repeated=CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat);
        bool owned=code>=0 && code<128 && hwm_keys[code];
        if(repeated && !owned) return false;
        if(repeated && code==hwm_spring_key) return true;
        NSString *name=hwm_shortcut_action(event,code);
        if(repeated && owned && !name) return true;
        // With no overview to close, the key keeps its usual meaning.
        if([name isEqualToString:@"overview-close"]) name=nil;
        if([name isEqual:@"spring-browse"]) {
            if(code<0 || code>=128 || repeated || atomic_load(&hwm_plane_hidden) ||
               atomic_load(&hwm_workspace_browsing) || hwm_plane_selecting || hwm_pinch_button_down()) return false;
            hwm_keys[code]=true; hwm_spring_key=code;
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_SPRING_BEGIN);
            return true;
        }
        if(name) {
            bool repeat=CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat);
            bool allow=[@[@"left",@"right",@"up",@"down",@"move-left",@"move-right",@"swap-left",@"swap-right"] containsObject:name];
            if(!repeat || allow) event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(name.UTF8String),HWM_NAMED_ACTION);
            ++hwm_key_actions; if(code>=0 && code<128) hwm_keys[code]=true;
            return true;
        }
        hwm_click_interaction(atomic_load(&hwm_click_published_focus),hwm_now());
    }
    /* A pinch read from the contacts that the system's recogniser took for
     * a scroll: its scroll events would scroll the application under the
     * pointer (or pan the zoomed plane) while the plane zooms, and its
     * momentum would carry on after the fingers lift. The scroll stream is
     * dropped from the moment the zoom engages until that stream ends. The
     * pair is undecided for its first few millimetres, so the application
     * may already be mid-gesture: the first event taken from it is turned
     * into the gesture's end, with no movement, rather than leaving the
     * application waiting for one (a stretched rubber band, say). */
    if(type==kCGEventScrollWheel) {
        static bool swallowing;
        int64_t scroll_phase=CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase);
        int64_t momentum=CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase);
        if(atomic_load(&hwm_contact_pinch_state)==2 && !hwm_pinch_button_down() && (scroll_phase || momentum)) {
            bool first=!swallowing; swallowing=true;
            if(!first || momentum || scroll_phase==kCGScrollPhaseBegan) return true;
            static const CGEventField deltas[]={kCGScrollWheelEventDeltaAxis1,kCGScrollWheelEventDeltaAxis2,kCGScrollWheelEventDeltaAxis3,
                kCGScrollWheelEventPointDeltaAxis1,kCGScrollWheelEventPointDeltaAxis2,kCGScrollWheelEventPointDeltaAxis3,
                kCGScrollWheelEventFixedPtDeltaAxis1,kCGScrollWheelEventFixedPtDeltaAxis2,kCGScrollWheelEventFixedPtDeltaAxis3};
            for(size_t i=0;i<sizeof deltas/sizeof *deltas;i++) CGEventSetDoubleValueField(event,deltas[i],0);
            if(scroll_phase!=kCGScrollPhaseCancelled) CGEventSetIntegerValueField(event,kCGScrollWheelEventScrollPhase,kCGScrollPhaseEnded);
            return false;
        }
        if(swallowing) {
            if(momentum || scroll_phase==kCGScrollPhaseEnded || scroll_phase==kCGScrollPhaseCancelled) return true;
            swallowing=false;
        }
    }
    if(type==kCGEventScrollWheel) {
        int phase=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase);
        int momentum=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase);
        CGEventFlags flags=CGEventGetFlags(event);
        if((flags&kCGEventFlagMaskCommand) && hwm_mouse_wheel_steps(event) &&
           !hwm_pinch_button_down() && hwm_mouse_direct_allowed(event)) {
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_EVENT);
            return true;
        }
        bool eligible=!hwm_pinch_button_down() && !atomic_load(&hwm_native_touch_active) &&
            (atomic_load(&hwm_workspace_browsing) || (flags&kCGEventFlagMaskSecondaryFn)) &&
            !(flags&(kCGEventFlagMaskAlternate|kCGEventFlagMaskCommand|kCGEventFlagMaskControl)) &&
            hwm_zoom_workspace_contains(CGEventGetLocation(event));
        HWMScrollRoute route=hwm_scroll_route(&ownership,phase,momentum,eligible);
        if(route!=HWM_SCROLL_PASS) {
            if(route==HWM_SCROLL_DELIVER)
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_EVENT);
            else if(route==HWM_SCROLL_LIFT || route==HWM_SCROLL_ABORT)
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,route==HWM_SCROLL_LIFT ? HWM_PAN_LIFT : HWM_PAN_ABORT);
            return true;
        }
        // Actual app scrolling is deliberate interaction; hover is not.
        hwm_plane_click_native_scroll(event);
        if(((phase&(1|2)) || momentum) &&
           (CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1)!=0 ||
            CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2)!=0))
            atomic_store(&hwm_native_scroll_seen,hwm_now());
        // A scroll that began in an app remains there, including when the
        // workspace menu is opened or Fn is pressed halfway through it.
        return false;
    }
    if((hwm_plane_selecting || atomic_load(&hwm_workspace_browsing)) && !hwm_overview_active) {
        if(type==kCGEventRightMouseDown) {
            unsigned button=(unsigned)CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_OVERVIEW_CANCEL);
            if(button<32) hwm_zoom_buttons|=1u<<button;
        }
        if(type==kCGEventKeyDown && atomic_load(&hwm_workspace_browsing)) {
            // Unbound typing and app/system shortcuts return to app input.
            // A browsing mode must never trap Command-Tab or silently eat text.
            atomic_store(&hwm_workspace_browsing,false); hwm_menu_status();
            return false;
        }
        if(type==kCGEventKeyDown) {
            int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
            if(code>=0 && code<128) hwm_keys[code]=true;
        }
        if(type==kCGEventRightMouseDown || type==kCGEventRightMouseUp ||
           type==kCGEventRightMouseDragged || type==kCGEventKeyDown || type==kCGEventKeyUp) return true;
    }
    /* GestureKit/LinearMouse forwards a real trackpad pinch as a type-29
     * gesture: field 110 is IOHID zoom (8), field 113 is an incremental
     * magnification. Claim it so the focused application does not zoom too. */
    if(type==29 && CGEventGetIntegerValueField(event,110)==8) {
        if(atomic_load(&hwm_native_touch_active)) return false;
        // The application's own pinch: over its content at 100%.
        if(atomic_load(&hwm_pinch_app_pair) || hwm_now()-atomic_load(&hwm_pinch_app_seen)<.3) return false;
        /* No trackpad's contacts are read (none was found, or it stopped
         * reporting): the system's pinch is the only one, and whose it is is
         * decided as it begins, by the same rules (settings.pinchApps). */
        static bool system_pinch_app;
        if(!atomic_load(&hwm_mt_available)) {
            int system_phase=(int)CGEventGetIntegerValueField(event,132);
            if(system_phase&1) system_pinch_app=hwm_pinch_pointer_app();
            if(system_pinch_app) { if(system_phase&(4|8)) system_pinch_app=false; return false; }
        } else system_pinch_app=false;
        bool eligible=hwm_workspace_gesture_allowed() && !hwm_pinch_button_down() &&
            atomic_load(&hwm_contact_pinch_state)!=4;
        static HWMPlaneScrollOwnership magnifyOwnership;
        if(!atomic_load(&hwm_workspace_touch_owned) && hwm_now()-atomic_load(&hwm_contact_pinch_seen)>=.3) {
            int phase=(int)CGEventGetIntegerValueField(event,132);
            if(!hwm_plane_scroll_claim(&magnifyOwnership,phase,0,eligible)) return false;
            if(!eligible) return true; // Finish our own stream without moving.
        } else if(!eligible) return false;
        /* While two fingers are on the trackpad the pinch is read from the
         * contacts; the recogniser's own magnify events for the same fingers
         * (and the tail it reports after they lift) would zoom twice, and a
         * pair the contacts decided was a scroll stays one. Magnify events
         * with no fingers down, such as a replayed pinch, still zoom. An
         * undecided pair the system calls a pinch is told so. */
        if(atomic_load(&hwm_contact_pinch_state)==1) {
            double magnification=CGEventGetDoubleValueField(event,113);
            if(isfinite(magnification) && magnification!=0) atomic_store(&hwm_contact_pinch_system,hwm_now());
        }
        if(atomic_load(&hwm_contact_pinch_state) || hwm_now()-atomic_load(&hwm_contact_pinch_seen)<.3) return true;
        double delta=CGEventGetDoubleValueField(event,113),now=hwm_now();
        if(isfinite(delta) && fabs(delta)<4) {
            HWMPlanePinchFrame *frame=malloc(sizeof(*frame));
            if(frame) {
                *frame=(HWMPlanePinchFrame){.time=hwm_event_time(event,now),.delta=delta,
                    .phase=(int)CGEventGetIntegerValueField(event,132),
                    .generation=atomic_load(&hwm_pinch_interrupt_generation),
                    .pointer=CGEventGetLocation(event),.has_pointer=true};
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,frame,HWM_PINCH_FRAME);
            }
        }
        return true;
    }
    if (type == 30 && CGEventGetIntegerValueField(event,110) == 23 &&
        (CGEventGetIntegerValueField(event,123) == 1 || CGEventGetIntegerValueField(event,123) == 2)) {
        int phase = (int)CGEventGetIntegerValueField(event,132);
        if (phase == 1) hwm_swiping = atomic_load(&hwm_workspace_touch_owned) && hwm_workspace_gesture_allowed();
        if (!hwm_swiping) return false;
        hwm_swipe_time = read_os_timer();
        // Raw contacts own three-finger pan and four-finger selection.
        if (phase == 4 || phase == 8) hwm_swiping = false;
        return true;
    }
    // Dock emits a companion gesture stream. Only swallow it during the claimed
    // horizontal gesture, never pinch, rotate, or ordinary two-finger scrolling.
    if (type == 29 && hwm_swiping) {
        if(!hwm_workspace_gesture_allowed()) hwm_swiping=false;
        if ((double)(read_os_timer()-hwm_swipe_time)/read_os_freq() > 1) hwm_swiping = false;
        return hwm_swiping;
    }
    return false;
}

static void hwm_scroll_pan_finish(bool cancelled)
{
    if(cancelled) {
        hwm_settle_pending=hwm_scroll_pan_held=false;
        hwm_scroll_pan_until=0;
        return;
    }
    if(!hwm_scroll_pan_held) return;
    hwm_scroll_pan_held=false;
    hwm_scroll_pan_until=hwm_now()+.09;
    hwm_settle_pending=hwm_auto_center && hwm_plane_scale==1 && !hwm_paused && !hwm_suspended;
    hwm_wake();
}

static void horizontal_input(void *context, int action)
{
    if(action==HWM_PAN_LIFT || action==HWM_PAN_ABORT) { hwm_scroll_pan_finish(action==HWM_PAN_ABORT); return; }
    if(action==HWM_MIDDLE_PAN) { hwm_middle_apply(context); return; }
    if(action==HWM_FIND_MATCHES) {
        [hwm_guide_matches release]; hwm_guide_matches=context;
        hwm_guide_dirty=true; hwm_wake(); return;
    }
    if(action==HWM_SPRING_BEGIN) {
        if(mission_control_is_active()) return;
        hwm_planes_follow_cursor(true);
        struct view *view=hwm_view();
        if(!view || !hwm_ready || hwm_paused || hwm_suspended || hwm_overview_active || atomic_load(&hwm_plane_hidden) ||
           hwm_plane_pointer_owned() || g_mouse_state.window || atomic_load(&hwm_workspace_browsing)) return;
        hwm_spring_began=hwm_now();
        atomic_store(&hwm_spring_active,true);
        hwm_hold_focus(); hwm_plane_fit_all(view);
        return;
    }
    if(action==HWM_SPRING_END || action==HWM_SPRING_CANCEL) {
        if(!atomic_load(&hwm_spring_active)) return;
        struct view *view=hwm_view();
        if(atomic_load(&hwm_workspace_browsing) && view && view->sid==hwm_mouse_return_space &&
           !hwm_paused && !hwm_suspended && !hwm_plane_pointer_owned()) {
            CGPoint cursor;
            struct window *target=action==HWM_SPRING_END && hwm_now()-hwm_spring_began>=.15 &&
                SLSGetCurrentCursorLocation(g_connection,&cursor)==kCGErrorSuccess &&
                CGRectContainsPoint(hwm_bounds(view),cursor) ? hwm_plane_window_at(view,cursor) : NULL;
            if(target) hwm_plane_choose_window(view,target);
            else hwm_browse_return(view);
        }
        atomic_store(&hwm_spring_active,false);
        return;
    }
    if(action==HWM_BROWSE_BACK || action==HWM_BROWSE_FORWARD) {
        struct view *view=hwm_view(); HWMPlaneCamera goal;
        if(view && view->sid==hwm_mouse_return_space && hwm_mouse_browsing() && !hwm_plane_pointer_owned() &&
           !hwm_paused && !hwm_suspended && hwm_history_step(&hwm_browse_history,action==HWM_BROWSE_FORWARD,&goal)) {
            hwm_hold_focus(); hwm_plane_transition_to(view,goal.x,goal.y,goal.scale,true);
            hwm_zoom_workspace=true;
        }
        return;
    }
    if(action==HWM_POPUP_READY) { hwm_hover_popup_ready(context); return; }
    if(action==HWM_TAB_SELECT) {
        NSDictionary *tab=context; struct window *w=window_manager_find_window(&g_window_manager,[tab[@"id"] unsignedIntValue]);
        if(!hwm_plane_pointer_owned() && w && w->application->pid==[tab[@"pid"] intValue]) window_manager_focus_window_with_raise(&w->application->psn,w->id,w->ref);
        [tab release]; return;
    }
    if(action==HWM_FIREFOX_UNAVAILABLE) {
        struct application *app=window_manager_find_application(&g_window_manager,(pid_t)(intptr_t)context);
        if(app && !strcasecmp(app->name,"Firefox")) app->firefox_ax_unavailable=true;
        return;
    }
    if(action==HWM_MARK_KEY) { hwm_mark_apply((int)((uintptr_t)context&0xff),(int)((uintptr_t)context>>8)); hwm_wake(); return; }
    if(action==HWM_ATTENTION) { NSArray *pids=context; hwm_attention_apps(pids); [pids release]; return; }
    if(action==HWM_APPLY_RULE) { hwm_apply_app_rule_now(window_manager_find_window(&g_window_manager,(uint32_t)(uintptr_t)context)); return; }
    if(action==HWM_APPLY_RULE_LATE) {
        struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)(uintptr_t)context);
        if(w && !w->strip_ruled && w->strip_added>0 && hwm_now()-w->strip_added<4) hwm_apply_rule(w,true,true);
        return;
    }
    if(action==HWM_NAMED_ACTION && context && !strcmp(context,"decline-tiling")) {
        hwm_drag_decline_docking(); hwm_tile_reset(); hwm_preview_hide(); free(context); return;
    }
    if(action==HWM_NAMED_ACTION) { hwm_named_action(context); free(context); return; }
    if(action==HWM_OVERVIEW_KEY) {
        CGEventRef event=context; uint64_t generation=hwm_overview_generation;
        dispatch_async(dispatch_get_main_queue(),^{
            if(hwm_overview_active && generation==hwm_overview_generation)
                [[HorizontalWindowOverview sharedOverview] keyEvent:[NSEvent eventWithCGEvent:event]];
            CFRelease(event);
        }); return;
    }
    if(action==HWM_OVERVIEW_HIGHLIGHT) { hwm_overview_highlight((uint32_t)(uintptr_t)context); return; }
    if(action==HWM_OVERVIEW_FILTER) { NSArray *dimmed=context; hwm_overview_filter(dimmed); [dimmed release]; return; }
    if(action==HWM_OVERVIEW_DRAG) {
        NSArray *drag=context;
        hwm_overview_drag([drag[0] unsignedIntValue],[drag[1] intValue],CGPointMake([drag[2] doubleValue],[drag[3] doubleValue]));
        [drag release]; return;
    }
    if(action==HWM_OVERVIEW_POINTER) {
        CGEventRef event=context;
        CGPoint point=CGEventGetLocation(event);
        CGEventType kind=CGEventGetType(event);
        uint64_t generation=hwm_overview_generation;
        NSPoint local=NSMakePoint(point.x-hwm_overview_screen.origin.x,point.y-hwm_overview_screen.origin.y);
        dispatch_async(dispatch_get_main_queue(), ^{
            if(hwm_overview_active && generation==hwm_overview_generation) {
                HorizontalWindowOverview *overview=[HorizontalWindowOverview sharedOverview];
                if(kind==kCGEventLeftMouseDown) [overview pressAt:local];
                else if(kind==kCGEventLeftMouseDragged) [overview dragAt:local];
                else if(kind==kCGEventLeftMouseUp) [overview releaseAt:local];
                else [overview mouseAt:local];
            }
        });
        CFRelease(event); return;
    }
    if(action==HWM_OVERVIEW_GESTURE) {
        hwm_overview_gesture((CGEventRef)context);
        CFRelease(context); return;
    }
    if(action==HWM_PLANE_INTERRUPT) { hwm_plane_abort_interaction(NULL,(HWMPlaneInterruptReason)(intptr_t)context); return; }
    if(action==HWM_PLANE_RESIZE) { hwm_plane_resize_input(context); return; }
    if(action==HWM_MARK_CLICK) {
        struct view *view=hwm_view();
        if(view && !hwm_paused && !hwm_suspended) {
            struct window *w=hwm_plane_window_at(view,CGEventGetLocation(context));
            if(w && hwm_group_toggle_window(view,w->id)) hwm_wake();
        }
        CFRelease(context); return;
    }
    if(action==HWM_PLANE_PICK) {
        HWMPlanePickInput *input=context;
        if(!hwm_paused && !hwm_suspended) hwm_plane_pick_dispatch(input);
        free(input); return;
    }
    if(action==HWM_PINCH_FRAME) {
        HWMPlanePinchFrame *frame=context;
        if(!hwm_pinch_raw_valid && !hwm_plane_gesture.active) hwm_planes_gesture_begins();
        struct view *view=hwm_view();
        /* The pointer does not move during a two-finger gesture; it is asked
         * of WindowServer once, when the zoom engages. */
        static CGPoint pointer;
        if(!hwm_selection_gesture.engaged && hwm_workspace_gesture_allowed() && frame->generation==atomic_load(&hwm_pinch_interrupt_generation) &&
           atomic_load(&hwm_contact_pinch_state)!=4 && !hwm_pinch_button_down() &&
           view && !hwm_paused && !hwm_suspended && !hwm_resize_owned && !hwm_drag_window && !g_mouse_state.window &&
           !mission_control_is_active() && !hwm_plane_gesture.active) {
            if(frame->has_pointer) pointer=frame->pointer;
            else if((frame->phase&1) || !CGRectContainsPoint(hwm_bounds(view),pointer)) {
                CGRect bounds=hwm_bounds(view);
                if(SLSGetCurrentCursorLocation(g_connection,&pointer)!=kCGErrorSuccess) pointer=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
            }
            hwm_pinch_input(view,frame->delta,pointer,frame->phase,frame->time,hwm_now());
        }
        free(frame); return;
    }
    if(action==HWM_TOUCH_FRAME) {
        HWMPlaneTouchFrame *sample=context;
        if(!hwm_pinch_raw_valid && !hwm_plane_gesture.active && !hwm_selection_gesture.engaged) hwm_planes_gesture_begins();
        struct view *view=hwm_view();
        if(sample->allowed && sample->generation==atomic_load(&hwm_pinch_interrupt_generation) &&
           hwm_workspace_gesture_allowed() && !hwm_pinch_button_down() &&
           view && !hwm_paused && !hwm_suspended && !hwm_resize_owned && !hwm_drag_window && !g_mouse_state.window && !mission_control_is_active()) {
            int select=hwm_plane_selection_gesture_sample(&hwm_selection_gesture,sample->device,sample->contacts,sample->count,sample->time);
            /* A four-finger gesture owns the partial lift as well. Letting
             * the remaining three fingers start a pinch could interrupt the
             * fit partway through. No contact report needs a helper reply:
             * fit and choose both use the plane's world rectangles. */
            if(hwm_selection_gesture.engaged || sample->count>=4) {
                hwm_plane_gesture.active=false; hwm_pan_raw_valid=false;
                hwm_tri_pinch=(HWMPlaneTriPinch){0};
                hwm_pinch_reset(); hwm_zoom_detent_armed=false;
                __atomic_store_n(&__pending_gesture,false,__ATOMIC_RELEASE);
                if(select) {
                    hwm_plane_pointer_finish(false);
                    if(select>0) { hwm_hold_focus(); hwm_plane_fit_all(view); }
                    else hwm_plane_choose_window(view,hwm_action_window());
                }
                free(sample); return;
            }
            /* Three fingers closing or parting zoom the plane wherever the
             * pointer is. The gesture pans until it is known to be a zoom;
             * from then on it only zooms, about the pointer, until the
             * fingers lift. */
            static CGPoint tri_pointer;
            double tri_delta=0;
            int tri=hwm_plane_tri_pinch_sample(&hwm_tri_pinch,sample->device,sample->contacts,sample->count,sample->time,sample->aspect,
                                               !(hwm_plane_scale<1),&tri_delta);
            if(tri==HWM_TRI_BEGIN) {
                // The pan made so far stays where it is; it does not glide on.
                hwm_plane_gesture.active=false; hwm_pan_raw_valid=false;
                hwm_pan_resample_reset(&hwm_pan_resampler); hwm_pan_present_reset(&hwm_pan_presenter);
                __atomic_store_n(&__pending_gesture,false,__ATOMIC_RELEASE);
                CGRect area=hwm_bounds(view);
                if(SLSGetCurrentCursorLocation(g_connection,&tri_pointer)!=kCGErrorSuccess) tri_pointer=CGPointMake(CGRectGetMidX(area),CGRectGetMidY(area));
                hwm_zoom_cancel_native();
            }
            if(tri!=HWM_TRI_NONE) {
                if(tri!=HWM_TRI_HOLD)
                    hwm_pinch_input(view,tri_delta,tri_pointer,tri==HWM_TRI_BEGIN ? 1 : tri==HWM_TRI_CHANGE ? 2 : 4,sample->time,hwm_now());
                view->strip_last_time=hwm_now(); // On the frame clock: see the stale-gesture check in the tick.
                free(sample); return;
            }
            double now=hwm_now(); CGRect bounds=hwm_bounds(view);
            if(sample->count==3 && !hwm_plane_gesture.active) {
                // Take the painted position now, before the gesture threshold.
                hwm_plane_camera_stop(view,now);
                hwm_plane_set_camera(view,hwm_offset(view,now),hwm_plane_camera_y(now),false);
                // Panning at 100% browses native windows; it never enters
                // card selection, which would consume Return, Escape and clicks.
                if(hwm_plane_scale<1) hwm_zoom_workspace=true;
                hwm_zoom_cancel_native();
            }
            HWMPlaneCamera camera={hwm_offset(view,now),hwm_plane_camera_y(now),hwm_plane_scale},target;
            if(!hwm_plane_gesture.active && sample->count==3) { hwm_plane_pan_origin=camera; hwm_plane_pan_velocity=(HWMPlaneVelocity){0}; hwm_pan_resample_reset(&hwm_pan_resampler); hwm_pan_present_reset(&hwm_pan_presenter); hwm_pan_raw_valid=false; }
            // Integrate reports onto the last report, never onto a resampled frame.
            if(hwm_plane_gesture.active && hwm_pan_raw_valid) { camera.x=hwm_pan_raw_x; camera.y=hwm_pan_raw_y; }
            if(hwm_plane_gesture_sample(&hwm_plane_gesture,sample->device,sample->contacts,sample->count,
                                        sample->time,bounds.size.width,sample->aspect,hwm_swipe_gain,camera,&target)) {
                if(hwm_plane_gesture.active && hwm_plane_gesture.committed) hwm_click_navigation(now);
                hwm_rubber=0;
                hwm_scroll_current_velocity=0; hwm_plane_y_current_velocity=0; hwm_release_velocity=false;
                /* Lifting: the frame on screen was drawn where the fingers
                 * would be at its vsync, a little ahead of the last report.
                 * Releasing from the report itself stepped the plane back by
                 * that lead, up to a frame or two of travel at speed, before
                 * the glide set off. The glide starts from what is drawn.
                 * That holds only for a frame drawn since the last report was
                 * taken in. When this thread has been held up, reports and
                 * the lift arrive together with no frame between them, and
                 * the frame on screen predates them: releasing from it threw
                 * away everything the fingers did during the stall, so a
                 * swipe moved the plane less, or not at all, and landed short
                 * of the window it would have centered. Then the glide
                 * starts from the last report. */
                if(!hwm_plane_gesture.active && hwm_pan_raw_valid && hwm_drawn_time>=hwm_pan_raw_handled) { target.x=hwm_rendered_offset; target.y=hwm_rendered_camera_y; }
                else if(!hwm_plane_gesture.active && hwm_pan_raw_valid) { target.x=hwm_pan_raw_x; target.y=hwm_pan_raw_y; }
                hwm_plane_set_camera(view,target.x,target.y,false);
                if(hwm_plane_gesture.active) {
                    hwm_plane_velocity_add(&hwm_plane_pan_velocity,sample->time,target.x,target.y);
                    hwm_pan_raw_x=target.x; hwm_pan_raw_y=target.y; hwm_pan_raw_valid=true; hwm_pan_raw_handled=now;
                    hwm_pan_note(sample->time,target.x,target.y);
                } else { hwm_pan_raw_valid=false; hwm_pan_resample_reset(&hwm_pan_resampler); hwm_pan_present_reset(&hwm_pan_presenter); }
                view->strip_last_time=now; hwm_last_input=now;
                __atomic_store_n(&__pending_gesture,hwm_plane_gesture.active,__ATOMIC_RELEASE);
                if(!hwm_plane_gesture.active) {
                    horizontal_event_settle(); // The release may look up windows.
                    hwm_focus_after_scroll=false;
                    __atomic_store_n(&__last_gesture_time,read_os_timer(),__ATOMIC_RELEASE);
                    CGPoint pointer;
                    HWMPlanePoint velocity=hwm_plane_velocity_release(&hwm_plane_pan_velocity,sample->time,
                                                                        hwm_scroll_omega/fmax(.15,hwm_motion_scale));
                    if(!hwm_plane_pan_release(view,hwm_plane_pan_origin,velocity) &&
                       SLSGetCurrentCursorLocation(g_connection,&pointer)==kCGErrorSuccess) hwm_plane_magnet_at(view,pointer,hwm_plane_pan_origin);
                    // A pan released without a glide stays where the fingers
                    // left it; at 100%, ease the last fraction of a point onto
                    // the whole-point grid native frames use.
                    double rest_x=hwm_offset(view,now),rest_y=hwm_plane_camera_y(now);
                    if(hwm_plane_scale==1 && !view->strip_scrolling && !hwm_plane_y_scrolling && !hwm_camera_animating &&
                       (rest_x!=round(rest_x) || rest_y!=round(rest_y))) hwm_plane_set_camera(view,rest_x,rest_y,true);
                }
                uint64_t log_index=hwm_input_log_count++%HWM_FRAME_LOG;
                hwm_input_log[log_index].time=sample->time;
                hwm_input_log[log_index].offset=target.x;
                hwm_input_log[log_index].arrival_time=sample->arrival_time;
                hwm_input_log[log_index].handled_time=now;
            }
        } else {
            /* The contacts turned out to be an application's scroll beside a
             * resting thumb: what they panned so far was never meant, so it
             * eases back rather than staying shifted under the scroll. */
            if(sample->native_scroll && view && hwm_plane_gesture.active && !(hwm_tri_pinch.tracking && hwm_tri_pinch.mode==HWM_TRI_ZOOMING) &&
               hwm_plane_pan_origin.scale==hwm_plane_scale)
                hwm_plane_set_camera(view,hwm_plane_pan_origin.x,hwm_plane_pan_origin.y,true);
            hwm_plane_gesture.active=false; hwm_selection_gesture=(HWMPlaneSelectionGesture){0}; hwm_tri_pinch=(HWMPlaneTriPinch){0}; __atomic_store_n(&__pending_gesture,false,__ATOMIC_RELEASE);
            hwm_pan_raw_valid=false; hwm_pan_resample_reset(&hwm_pan_resampler); hwm_pan_present_reset(&hwm_pan_presenter);
        }
        free(sample); return;
    }
    if (action != HWM_EVENT) { hwm_action(action); return; }
    CGEventRef event = context;
    struct view *view = hwm_view();
    if (!view || hwm_paused) { CFRelease(event); return; }
    double now = hwm_now();
    if(CGEventGetType(event)==29 && CGEventGetIntegerValueField(event,110)==8) {
        double delta=CGEventGetDoubleValueField(event,113);
        if(isfinite(delta) && fabs(delta)<4 && !hwm_pinch_button_down() &&
           atomic_load(&hwm_contact_pinch_state)!=4 &&
           CGEventGetTimestamp(event)>atomic_load(&hwm_pinch_interrupt_timestamp))
            hwm_pinch_input(view,delta,CGEventGetLocation(event),(int)CGEventGetIntegerValueField(event,132),hwm_event_time(event,now),now);
        hwm_last_input=now; CFRelease(event); return;
    }
    if (CGEventGetType(event) == kCGEventScrollWheel) {
        if(hwm_suspended || hwm_overview_active || atomic_load(&hwm_plane_hidden) || mission_control_is_active()) {
            hwm_scroll_pan_finish(true);
            CFRelease(event); return;
        }
        double dx = CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2);
        double dy = CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1);
        double steps=hwm_mouse_zoom_steps(event);
        if(steps || (CGEventGetFlags(event)&kCGEventFlagMaskCommand)) {
            CGPoint pointer=CGEventGetLocation(event);
            if(steps && !hwm_overview_active && !hwm_planes_drag_elsewhere(pointer))
                hwm_mouse_wheel_zoom(view,steps,pointer);
            CFRelease(event); return;
        }
        int phase=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase);
        int momentum=(int)CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase);
        HWMScrollPanPhase state=hwm_scroll_pan_phase(phase,momentum);
        if(state==HWM_SCROLL_CANCEL || (phase&1)) hwm_scroll_pan_finish(true);
        if(hwm_plane_selecting || atomic_load(&hwm_workspace_browsing) ||
           (CGEventGetFlags(event)&kCGEventFlagMaskSecondaryFn)) {
            if(!isfinite(dx) || !isfinite(dy) || hwm_plane_pointer_owned() ||
               hwm_planes_drag_elsewhere(CGEventGetLocation(event))) {
                hwm_scroll_pan_finish(true); CFRelease(event); return;
            }
            if(state==HWM_SCROLL_CANCEL || (!dx && !dy)) {
                if(state==HWM_SCROLL_END) hwm_scroll_pan_finish(false);
                CFRelease(event); return;
            }
            bool continuing=hwm_scroll_pan_held || (hwm_settle_pending && now<hwm_scroll_pan_until);
            if(!continuing || (phase&1) || (state==HWM_SCROLL_WHEEL && hwm_scroll_pan_held))
                hwm_scroll_pan_origin=hwm_place_now(view);
            hwm_click_navigation(now); hwm_scroll_pan_until=now+.09;
            hwm_zoom_workspace=true;
            double gain=hwm_plane_scroll_pan_speed(hwm_plane_scale);
            /* Scrolls integrate onto the last one; the first during a glide
             * or transition starts from what is drawn, not from where that
             * motion was headed. */
            double base_x=view->strip_target_offset,base_y=hwm_plane_y_target;
            if(view->strip_scrolling || hwm_plane_y_scrolling || hwm_camera_animating) {
                hwm_plane_camera_stop(view,now); base_x=hwm_offset(view,now); base_y=hwm_plane_camera_y(now);
            }
            hwm_plane_set_camera(view,base_x+dx*gain/hwm_plane_scale,base_y+dy*gain/hwm_plane_scale,false);
            // Never infer a release during a stationary finger hold. A
            // momentum tail arriving after lift cancels the tentative settle.
            hwm_scroll_pan_held=state==HWM_SCROLL_HELD;
            hwm_settle_pending=hwm_auto_center && hwm_plane_scale==1 && !hwm_scroll_pan_held;
            hwm_last_input=now; CFRelease(event); return;
        }
        hwm_scroll_pan_finish(true);
        // Browsing closed while this scroll was queued. Its original
        // owner is gone. Never reinterpret the tail as a window resize.
    }
    CFRelease(event);
}

#include "plane_preview.m"
static void hwm_preview_set(CGRect target,CGRect start) { hwm_preview_show(target,start,true); }
static bool hwm_place(struct view *view,uint32_t source,uint32_t target,HStripPlacement placement,bool commit,CGRect *preview)
{
    if(!view) return false;
    CGRect bounds=hwm_bounds(view);
    HStripColumnItem *items; size_t count=hwm_items(view,bounds,&items),from=count,to=count;
    if(!items) return false;
    for(size_t i=0;i<count;i++) { if(items[i].id==source) from=i; if(items[i].id==target) to=i; }
    bool valid=hstrip_columns_place(items,count,from,to,placement);
    if(valid && preview) {
        HStripColumnFrame *frames=calloc(count,sizeof(*frames));
        if(!frames) { free(items); return false; }
        hstrip_columns_layout(items,count,view->window_gap,bounds.size.height,frames);
        for(size_t i=0;i<count;i++) if(frames[i].id==source)
            *preview=CGRectMake(bounds.origin.x+frames[i].x-view->strip_offset,bounds.origin.y+frames[i].y,frames[i].width,frames[i].height);
        free(frames);
    }
    if(valid && commit) {
        struct window_node *slot=hwm_slot(window_node_find_first_leaf(view->root));
        for(size_t i=0;i<count;i++) {
            struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)items[i].id);
            if(!w->strip_full_width || w->id==source || w->id==target) w->strip_column=items[i].column;
            w->strip_weight=items[i].weight;
            w->strip_width=items[i].width;
            if(w->id==source || w->id==target) w->strip_full_width=false;
            struct window_node *found=view_find_window_node(view,w->id);
            if(found && slot) { if(found!=slot) window_node_swap_window_list(found,slot); slot=hwm_slot(window_node_find_next_leaf(slot)); }
        }
        hwm_layout(view,true);
    }
    free(items); return valid;
}
#include "strip_workflow.m"
/* Close requests can be refused and ordering out can be temporary. Only a
 * confirmed destroy or app exit retires identity-based window state. */
static void horizontal_destroying(struct window *window,bool whole_app)
{
    if(!window) return;
    /* A window whose document tag Tana2D held is gone with it: left counted,
     * the housekeeping sweep kept scanning the window table at rest. */
    if(window->strip_undocumented) { window->strip_undocumented=false; if(hwm_underlap_count>0) --hwm_underlap_count; }
    hwm_group_forget(window->id);
    hwm_workflow_window_removed(window);
    horizontal_removing(window,whole_app);
}
#include "strip_extras.m"

/* A title-bar drag is reported in display points while a zoomed tile lives in
 * world points. Convert through the scale captured at drag start, then add
 * any camera travel caused by edge autoscroll so the tile remains under the
 * pointer. The real window retains its unscaled size; only its compositor
 * transform changes. */
#include "plane_snap.m"
#include "plane_drag.m"
#include "plane_tile_commit.m"
#include "plane_pointer.m"
static bool horizontal_owns_native_drag(void)
{
    return hwm_ready && !hwm_paused && hwm_drag_window!=0 && !hwm_drag_native;
}
#include "plane_motion.m"
#include "plane_tile_screen.m"
#include "plane_groups.m"
static void hwm_cancel_drag(void)
{
    struct window *w=window_manager_find_window(&g_window_manager,hwm_drag_window);
    if(!w) return;
    bool committed=hwm_drag_committed;
    hwm_pointer_sample_abort_left_press();
    hwm_drag_force_finalize(hwm_view(),false);
    hwm_plane_pick_window=0; hwm_plane_pick_automatic=false;
    hwm_drag_cancelled=true;
    if(committed) hwm_undo_cancel_drag();
    hwm_hold_focus();
}

/* Every window on an ordinary desktop joins a plane: a new one the live
 * plane, one already placed its own display's (hwm_planes_destination). */
static uint64_t horizontal_destination(struct window *window, uint64_t sid)
{
    if (!hwm_ready || !hwm_space || !space_is_user(sid) || !space_is_user(hwm_space)) return sid;
    uint64_t target = hwm_planes_destination(window, sid);
    if (!target || !space_is_user(target)) target = hwm_space;
    if (sid != target && !scripting_addition_move_window_to_space(target,window->id)) return sid;
    return target;
}
static void horizontal_space_changed(void)
{
    if (!hwm_ready || hwm_paused || !hwm_space) return;
    hwm_planes_refresh(); // A plane's desktop may be gone, or a display changed.
    if (!space_is_user(hwm_space)) hwm_space = space_manager_active_space();
    /* Native fullscreen is a temporary OS mode: when it exits, each display
     * returns to its plane, not to another desktop. */
    uint64_t current = g_space_manager.current_space_id;
    if (space_is_user(current) && !hwm_planes_is_plane_space(current)) {
        int plane = hwm_display_planes_for_display(&hwm_planes, space_display_id(current));
        uint64_t target = plane>=0 ? hwm_planes.plane[plane].space : hwm_space;
        if (target && target != current) space_manager_focus_space(target);
    }
    hwm_fullscreen_space_changed();
    hwm_planes_follow_cursor(false);
    hwm_wake();
}

static bool hwm_number(struct token token, double *out)
{
    if (token.length < 1 || token.length > 63) return false;
    char text[64]; memcpy(text,token.text,token.length); text[token.length] = 0;
    char *end = NULL; *out = strtod(text,&end);
    return end && *end == 0 && isfinite(*out);
}
#include "plane_fixture_input.m"
static void horizontal_command(FILE *rsp, char *message)
{
    struct token command = get_token(&message);
    if(token_equals(command,"fixture-only")) {
#ifdef HWM_TEST_FIXTURE_ONLY
        fprintf(rsp,"true\n");
#else
        fprintf(rsp,"false\n");
#endif
        return;
    }
    if(token_equals(command,"windows")) { hwm_agent_list(rsp); return; }
    if(token_equals(command,"reveal")) {
        double id;
        if(!hwm_number(get_token(&message),&id) || id<1 || id>UINT32_MAX || id!=floor(id)) { daemon_fail(rsp,"expected window id\n"); return; }
        struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)id);
        if(!w || !w->application || !w->is_root || w->strip_close_ghost) { daemon_fail(rsp,"window unavailable\n"); return; }
        struct token owner=get_token(&message);
        double pid=0;
        if(owner.length && (!hwm_number(owner,&pid) || pid!=w->application->pid)) { daemon_fail(rsp,"window owner changed\n"); return; }
        if(hwm_paused || hwm_suspended || hwm_plane_pointer_owned() || atomic_load(&hwm_input_guard.down)) { daemon_fail(rsp,"workspace busy or paused\n"); return; }
        hwm_go_to_window(w->id);
        fprintf(rsp,"{\"requested\":%u}\n",w->id); return;
    }
    if(token_equals(command,"zoom-status")) {
        NSData *data=[NSJSONSerialization dataWithJSONObject:hwm_zoom_native_diagnostics() options:0 error:NULL];
        fwrite(data.bytes,1,data.length,rsp);fputc('\n',rsp);return;
    }
    if(token_equals(command,"planes")) {
        // One plane per display (plane_displays.m): which is live, and each one's camera.
        HWMDisplayPlane *live=hwm_planes_live();
        if(live) hwm_planes_save_live();
        fprintf(rsp,"{\"live\":%llu,\"hidden\":%s,\"pointer_hidden\":%s,\"displays\":%d,\"planes\":[",
                (unsigned long long)hwm_space,atomic_load(&hwm_plane_hidden)?"true":"false",hwm_planes_pointer_hidden?"true":"false",hwm_planes.display_count);
        for(int i=0;i<hwm_planes.count;i++) {
            HWMDisplayPlane *p=&hwm_planes.plane[i];
            struct view *v=table_find(&g_space_manager.view,&p->space);
            int windows=0;
            for(struct window_node *n=v?window_node_find_first_leaf(v->root):NULL;n;n=window_node_find_next_leaf(n)) windows+=n->window_count;
            fprintf(rsp,"%s{\"display\":%u,\"space\":%llu,\"live\":%s,\"visible\":%s,\"frame\":[%.0f,%.0f,%.0f,%.0f],\"camera\":{\"x\":%.3f,\"y\":%.3f,\"scale\":%.5f},\"kept\":%s,\"windows\":%d}",
                    i?",":"",p->display,(unsigned long long)p->space,p->space==hwm_space?"true":"false",space_is_visible(p->space)?"true":"false",
                    p->frame.x,p->frame.y,p->frame.width,p->frame.height,p->camera.x,p->camera.y,p->camera.scale,p->kept?"true":"false",windows);
        }
        fprintf(rsp,"]}\n"); return;
    }
    if(token_equals(command,"hover-status")) {
        NSMutableArray *rows=[NSMutableArray array];
        unsigned count=MIN(hwm_hover_timing_count,128);
        for(unsigned i=0;i<count;i++) {
            HWMHoverTiming t=hwm_hover_timings[(hwm_hover_timing_count-count+i)%128];
            [rows addObject:@{@"id":@(t.wid),@"started":@(t.started),@"issued":@(t.issued),@"ms":@((t.issued-t.started)*1000),@"workspace":@(t.workspace)}];
        }
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"samples":rows,@"shield":@NO,@"inputWindow":@(hwm_zoom_input_window)} options:0 error:NULL];
        fwrite(data.bytes,1,data.length,rsp);fputc('\n',rsp);return;
    }
    if(token_equals(command,"fixture-hover")) {
        double id,x,y;
        if(!hwm_number(get_token(&message),&id) || !hwm_number(get_token(&message),&x) || !hwm_number(get_token(&message),&y) || id<1 || id>UINT32_MAX) { daemon_fail(rsp,"expected fixture id x y\n");return; }
        struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)id);
        if(!w || !w->application->name || strcmp(w->application->name,"Tana2DFixture")) { daemon_fail(rsp,"hover replay requires a managed Tana2DFixture window\n");return; }
        horizontal_native_hover(CGPointMake(x,y),(uint64_t)(hwm_now()*1e9));fprintf(rsp,"{}\n");return;
    }
    if(token_equals(command,"fixture-pointer")) { hwm_fixture_pointer(rsp,message); return; }
#if defined(HWM_TEST_FIXTURE_ONLY) || defined(HWM_TEST_INPUT_REPLAY)
    if(token_equals(command,"fixture-swipe")) { hwm_fixture_swipe(rsp,message); return; }
#endif
    if(token_equals(command,"subscribe")) {
        if(!hwm_ipc_subscribe(rsp)) { daemon_fail(rsp,"too many subscribers\n"); return; }
        fprintf(rsp,"{\"event\":\"subscribed\",\"version\":\"0.7.0\",\"strip\":%d}\n",hwm_shelf+1); fflush(rsp);
        hwm_ipc_layout(hwm_view()); return;
    }
    if(token_equals(command,"mark") || token_equals(command,"jump-mark")) {
        // With a key named the mark is used at once; without one the next key press names it.
        struct token key=get_token(&message);
        if(key.length>0 && key.length<16) {
            char text[16]; memcpy(text,key.text,key.length); text[key.length]=0;
            int code=hwm_key_code(@(text));
            if(code<0 || !hwm_mark_apply(code,token_equals(command,"mark")?1:2)) daemon_fail(rsp,"no such mark\n");
            return;
        }
    }
    if(token_equals(command,"jump")) {
        struct token app=get_token(&message);
        if(app.length<1 || app.length>199) { daemon_fail(rsp,"expected an application bundle identifier\n"); return; }
        NSString *bundle=[[[NSString alloc] initWithBytes:app.text length:app.length encoding:NSUTF8StringEncoding] autorelease];
        struct token launch=get_token(&message);
        NSString *command_text=launch.length ? [[[NSString alloc] initWithBytes:launch.text length:launch.length encoding:NSUTF8StringEncoding] autorelease] : nil;
        if(bundle) hwm_jump(bundle,command_text);
        return;
    }
    if(token_equals(command,"layout-list")) {
        NSData *json=[NSJSONSerialization dataWithJSONObject:hwm_arrangement_names() options:0 error:NULL];
        fwrite(json.bytes,1,json.length,rsp); fputc('\n',rsp); return;
    }
    if(token_equals(command,"layout-save") || token_equals(command,"layout-load")) {
        struct token label=get_token(&message);
        NSString *name=label.length ? [[[NSString alloc] initWithBytes:label.text length:label.length encoding:NSUTF8StringEncoding] autorelease] : nil;
        bool ok=name && (token_equals(command,"layout-save") ? hwm_arrangement_save(name) : hwm_arrangement_load(name));
        if(!ok) daemon_fail(rsp,token_equals(command,"layout-save") ? "layout names use letters, digits, spaces, - and _\n" : "no such layout\n");
        else if(token_equals(command,"layout-save")) hwm_hud([NSString stringWithFormat:@"Layout saved as “%@”",name]);
        return;
    }
    if(token_equals(command,"camera") || token_equals(command,"pan")) {
        if(hwm_plane_pointer_owned()) { daemon_fail(rsp,"finish the active pointer interaction before moving the camera\n"); return; }
        double x,y;
        if(!hwm_number(get_token(&message),&x) || !hwm_number(get_token(&message),&y)) { daemon_fail(rsp,"expected x y\n"); return; }
        struct view *view=hwm_view();
        if(!view) { daemon_fail(rsp,"plane unavailable\n"); return; }
        if(token_equals(command,"pan")) { x+=view->strip_target_offset; y+=hwm_plane_y_target; }
        hwm_plane_set_camera(view,x,y,true); return;
    }
    if(token_equals(command,"zoom")) {
        if(hwm_plane_pointer_owned()) { daemon_fail(rsp,"finish the active pointer interaction before zooming\n"); return; }
        double scale; if(!hwm_number(get_token(&message),&scale) || scale<HWM_PLANE_MIN_SCALE || scale>HWM_PLANE_MAX_SCALE) { daemon_fail(rsp,"zoom must be between 0.001 and 1 (100%%)\n"); return; }
        struct view *view=hwm_view(); if(!view) return;
        if(scale==1) { hwm_plane_actual_size(view); return; }
        hwm_zoom_cancel_native(); hwm_zoom_workspace=true;
        /* Finish sampling the previous zoom before assigning the new scale.
         * Otherwise hwm_scroll's camera stop restores the old animated scale. */
        hwm_plane_camera_stop(view,hwm_now());
        CGRect b=hwm_bounds(view); double old=hwm_plane_scale;
        double cx=view->strip_target_offset+b.size.width/(2*old), cy=hwm_plane_y_target+b.size.height/(2*old);
        hwm_plane_scale=scale; hwm_plane_fit_active=fabs(scale-1)>.001;
        hwm_plane_set_camera(view,cx-b.size.width/(2*scale),cy-b.size.height/(2*scale),true); return;
    }
    if(token_equals(command,"place")) {
        double id,x,y,width=NAN,height=NAN;
        if(!hwm_number(get_token(&message),&id) || !hwm_number(get_token(&message),&x) || !hwm_number(get_token(&message),&y)) { daemon_fail(rsp,"expected id x y [width height]\n"); return; }
        if(id<1 || id>UINT32_MAX || floor(id)!=id) { daemon_fail(rsp,"invalid window ID\n"); return; }
        struct token maybe_width=get_token(&message);
        if(maybe_width.length && (!hwm_number(maybe_width,&width) || !hwm_number(get_token(&message),&height))) { daemon_fail(rsp,"width and height must be supplied together\n"); return; }
        if(maybe_width.length && (width<160 || height<100 || width>20000 || height>20000)) { daemon_fail(rsp,"window size out of range\n"); return; }
        struct view *view=hwm_view(); struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)id);
        if(!view || !w || !view_find_window_node(view,w->id)) { daemon_fail(rsp,"unknown plane window\n"); return; }
        hwm_reconnect_forget(w->id); hwm_undo_capture(); w->strip_world_x=x; w->strip_world_y=y;
        if(isfinite(width) && width>=160 && height>=100) { w->strip_width=width; w->strip_height=height; }
        hwm_layout(view,true); return;
    }
    if(command.length>0 && command.length<80) {
        char name[80]; memcpy(name,command.text,command.length); name[command.length]=0;
        if(hwm_named_action(name)) return;
    }
    if(token_equals(command,"input-trace-start") || token_equals(command,"input-trace")) {
        bool start=token_equals(command,"input-trace-start");
        atomic_store(&hwm_input_trace_enabled,false);
        pthread_mutex_lock(&hwm_input_trace_lock);
        if(start) hwm_input_trace_count=0;
        fprintf(rsp,"[");
        for(size_t i=hwm_input_trace_count>1024?hwm_input_trace_count-1024:0;i<hwm_input_trace_count;i++) {
            HWMInputTrace r=hwm_input_trace[i%1024];
            fprintf(rsp,"%s{\"type\":%u,\"time\":%llu,\"event\":[%.4f,%.4f],\"cursor\":[%.4f,%.4f],\"delta\":[%.4f,%.4f]}",i==(hwm_input_trace_count>1024?hwm_input_trace_count-1024:0)?"":",",r.type,(unsigned long long)r.time,r.event.x,r.event.y,r.cursor.x,r.cursor.y,r.dx,r.dy);
        }
        fprintf(rsp,"]\n"); pthread_mutex_unlock(&hwm_input_trace_lock);
        atomic_store(&hwm_input_trace_enabled,start); return;
    }
    if(token_equals(command,"focus-status")) {
        CGPoint cursor=CGPointZero; SLSGetCurrentCursorLocation(g_connection,&cursor);
        NSMutableArray *menus=[NSMutableArray array];
        if(ffm_menus) for(id item in (NSArray *)ffm_menus) {
            AXUIElementRef menu=(AXUIElementRef)item; pid_t owner=0;
            AXError owner_error=AXUIElementGetPid(menu,&owner);
            uint32_t wid=ax_window_id(menu); uint8_t ordered=0;
            CGError error=wid?SLSWindowIsOrderedIn(g_connection,wid,&ordered):kCGErrorFailure;
            [menus addObject:@{@"pid":@(owner),@"pidError":@(owner_error),@"window":@(wid),@"ordered":@(ordered),@"orderError":@(error)}];
        }
        NSDictionary *state=@{@"focusedWindow":@(g_window_manager.focused_window_id),@"frontPid":@(g_process_manager.front_pid),
            @"hoverFocusPending":@(g_mouse_state.ffm_window_id),@"focusGuard":@(hwm_focus_guard),
            @"focusGuardAge":@(hwm_now()-hwm_focus_guard_time),@"focusGuardPoint":@[@(hwm_focus_guard_point.x),@(hwm_focus_guard_point.y)],
            @"cursor":@[@(cursor.x),@(cursor.y)],@"menus":menus,
            @"menuSuppressed":@(menu_focus_suppressed()),@"popupSuppressed":@(popup_focus_suppressed()),
            @"hoverRechecks":@(hwm_hover_rechecks),@"hoverRechecksReached":@(hwm_hover_recheck_reached),@"hoverRechecksLost":@(hwm_hover_recheck_lost),
            @"hoverFocusPaths":@[@(hwm_hover_focus_paths[0]),@(hwm_hover_focus_paths[1]),@(hwm_hover_focus_paths[2]),@(hwm_hover_focus_paths[3])],@"frontSwitches":@(hwm_event_prof[APPLICATION_FRONT_SWITCHED].count)};
        NSData *data=[NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
        fwrite(data.bytes,1,data.length,rsp); fputc('\n',rsp); return;
    }
    if(token_equals(command,"presentation-status")) {
        double identifier;
        if(!hwm_number(get_token(&message),&identifier) || identifier<1 || identifier>UINT32_MAX) { daemon_fail(rsp,"expected window id\n"); return; }
        struct window *w=window_manager_find_window(&g_window_manager,(uint32_t)identifier);
        if(!w) { daemon_fail(rsp,"window not found\n"); return; }
        CGRect actual=CGRectNull; SLSGetWindowBounds(g_connection,w->id,&actual);
        CGRect displayed=CGRectZero,border=CGRectZero;
        bool displayedValid=hwm_plane_displayed_frame(w->id,&displayed);
        bool borderVisible=hwm_plane_border_visible && hwm_plane_border_focus==w->id;
        bool borderValid=borderVisible && hwm_plane_border_check_space(false) && hwm_plane_displayed_frame(hwm_plane_border_id,&border);
        if(borderValid) border=hwm_plane_border_frame; // The ring is several strips; report the whole.
        struct view *view=window_manager_find_managed_window(&g_window_manager,w);
        // Where the preview surface is shown; JSON has no infinity for a null rectangle.
        CGRect preview=hwm_preview_visible && !CGRectIsNull(hwm_preview_target) ? hwm_preview_target : CGRectZero;
        NSDictionary *state=@{@"id":@(w->id),@"displayedValid":@(displayedValid),@"borderValid":@(borderValid),@"borderVisible":@(borderVisible),
            @"displayedX":@(displayed.origin.x),@"displayedY":@(displayed.origin.y),@"displayedWidth":@(displayed.size.width),@"displayedHeight":@(displayed.size.height),
            @"borderX":@(border.origin.x),@"borderY":@(border.origin.y),@"borderWidth":@(border.size.width),@"borderHeight":@(border.size.height),
            @"borderWindow":@(hwm_plane_border_id),
            @"borderPad":@(fmax(2,hwm_border_width)),@"cameraX":@(view?hwm_offset(view,hwm_now()):0),@"cameraY":@(hwm_plane_camera_y(hwm_now())),@"cameraScale":@(hwm_plane_scale),
            @"navigationPending":@(hwm_nav_pending),@"navigationWindow":@(hwm_nav_window),@"focusedWindow":@(g_window_manager.focused_window_id),
            @"nativeX":@(actual.origin.x),@"nativeY":@(actual.origin.y),@"nativeWidth":@(actual.size.width),@"nativeHeight":@(actual.size.height),
            @"tileReason":[NSString stringWithUTF8String:hwm_tile_reason],@"minimumWidthHint":@(w->strip_min_width),@"tileColumns":@(hwm_tile_offer.armed ? hwm_tile_offer.plan.count : 0),@"tileOffer":@(hwm_tile_offer.armed && hwm_tile_offer.moving==w->id),@"tileTarget":@(hwm_tile_offer.target&~HWM_TILE_GROUP_KEY),@"tileIndex":@(hwm_tile_offer.index),@"tileSplitColumns":@(hwm_tile_split.active ? hwm_tile_split.plan.count : 0),
            @"worldWidth":@(w->strip_width),@"worldHeight":@(w->strip_height),@"nativeResizeEvents":@(w->strip_native_resize_events),
            @"worldX":@(w->strip_world_x),@"worldY":@(w->strip_world_y),@"cachedX":@(w->strip_last_frame.origin.x),@"cachedY":@(w->strip_last_frame.origin.y),
            @"nativeResizePending":@(w->strip_native_resize_pending),@"nativeMovePending":@(w->strip_native_move_pending),@"sizePending":@(w->strip_size_pending),@"resizeBusy":@(hwm_resize_busy(w)),
            @"snapActive":@(hwm_snap_window==w->id && hwm_snap_neighbor!=0),@"snapNeighbor":@(hwm_snap_window==w->id?hwm_snap_neighbor:0),
            @"snapEdge":@(hwm_snap_axis*2+hwm_snap_side),@"snapX":@(hwm_snap_point.x),@"snapY":@(hwm_snap_point.y),@"snapContacts":@(hwm_snap_contact_count),
            @"snapEngagements":@(hwm_snap_engagements),@"snapCommits":@(hwm_snap_commits),@"hapticsEnabled":@(hwm_haptics),
            @"snapPreviewVisible":@(hwm_preview_visible && hwm_preview_ordered && !hwm_preview_hiding),@"snapPreviewWindow":@(hwm_preview_id),
            @"snapSeams":@(hwm_preview_snap_mode?hwm_preview_seam_count:0),@"snapPreviewFrame":@[@(preview.origin.x),@(preview.origin.y),@(preview.size.width),@(preview.size.height)],@"snapFree":@(hwm_snap_free),@"previewDraws":@(hwm_preview_draws),@"previewMoves":@(hwm_preview_moves),
            @"transformDirty":@(w->strip_transform_dirty),@"scale":@(w->strip_last_plane_scale),@"edge":@(hwm_edge_window==w->id),
            @"drag":@(hwm_drag_window==w->id),@"nativeDrag":@(hwm_drag_window==w->id && hwm_drag_native),@"hiddenTab":@(hwm_workflow_tab_hidden(w)),@"layout":@(view?view->layout:0)};
        NSData *data=[NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
        fwrite(data.bytes,1,data.length,rsp); fputc('\n',rsp); return;
    }
    if(token_equals(command,"config-status")) {
        TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
        NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"path":hwm_config.path,@"motionStrength":@(snapshot.motionStrength),@"effectiveMotionStrength":@(hwm_motion_scale),@"showStripMap":@(snapshot.showStripMap),@"autofocus":g_window_manager.ffm_mode==FFM_DISABLED?@"off":hwm_pointer_focus?@"pointer-movement":@"after-scroll",@"workspaceBrowsing":@(atomic_load(&hwm_workspace_browsing)),@"mouseMode":@(atomic_load(&hwm_mouse_mode)),@"wheelGain":@(hwm_wheel_gain),@"wheelZoomDirection":hwm_wheel_direction==HWM_WHEEL_REVERSE ? @"reverse" : hwm_wheel_direction==HWM_WHEEL_FOLLOW ? @"follow" : @"device",@"edgePanDelay":@(hwm_edge_pan_delay),@"edgePanSensitivity":@(hwm_edge_pan_sensitivity),@"gestureActivation":atomic_load(&hwm_gesture_requires_fn)?@"fn":@"unmodified",@"shortcutConflicts":snapshot.shortcutConflicts,@"error":hwm_config.lastError ?: @"",@"problems":hwm_config_problems ?: @[],@"hotReload":@(hwm_hot_reload),@"snap":@(hwm_snap),@"border":@(hwm_border_on()),@"inactiveOpacity":@(hwm_inactive_alpha),@"windowDuration":@(hwm_duration)} options:0 error:NULL];
        fwrite(json.bytes,1,json.length,rsp); fputc('\n',rsp); [snapshot release]; return;
    }
    if(token_equals(command,"profile") || token_equals(command,"profile-reset")) {
        fprintf(rsp,"{\"ax_resizes\":%llu,\"ax_resizes_coalesced\":%llu,\"ax_resize_max_ms\":%.3f,\"drag_presentations\":%llu,\"drag_present_avg_ms\":%.3f,\"drag_present_max_ms\":%.3f,\"drag_ms\":%.3f,\"render_ms\":%.3f,\"extras_ms\":%.3f,\"preview_ms\":%.3f,\"feedback_ms\":%.3f,\"tick_while_dragging_ms\":%.3f,\"drag_ticks\":%llu,\"drag_events\":%llu,\"overlay_refreshes\":%llu,\"overlay_refresh_max_ms\":%.3f,\"max_frame_ms\":%.3f,\"border_window\":%u,\"display_hz\":%.2f,\"border_ms\":%.3f,\"release_ms\":%.3f,\"hover_ms\":%.3f,\"border_paint_ms\":%.3f,\"border_shape_ms\":%.3f,\"border_atomic\":%s,\"tick_reason\":\"%s\"}\n",
                (unsigned long long)hwm_ax_resizes_sent,(unsigned long long)hwm_ax_resizes_coalesced,(double)hwm_ax_resize_max_ms,(unsigned long long)hwm_drag_present_count,hwm_drag_present_count?hwm_drag_present_total_ms/hwm_drag_present_count:0,hwm_drag_present_max_ms,hwm_prof[HWM_PROF_DRAG],hwm_prof[HWM_PROF_RENDER],hwm_prof[HWM_PROF_EXTRAS],hwm_prof[HWM_PROF_PREVIEW],hwm_prof[HWM_PROF_FEEDBACK],hwm_prof[HWM_PROF_TICK_DRAGGING],
                (unsigned long long)hwm_prof_drag_ticks,(unsigned long long)hwm_prof_drag_events,(unsigned long long)hwm_feedback_shows,(double)hwm_feedback_show_max_ms,hwm_max_frame_ms,hwm_plane_border_id,(double)hwm_display_hz,hwm_prof[HWM_PROF_BORDER],hwm_prof[HWM_PROF_RELEASE],hwm_prof[HWM_PROF_HOVER],hwm_prof[HWM_PROF_BORDER_PAINT],hwm_prof[HWM_PROF_BORDER_SHAPE],hwm_plane_border_atomic()?"true":"false",hwm_tick_reason);
        if(token_equals(command,"profile-reset")) { memset(hwm_prof,0,sizeof(hwm_prof)); hwm_drag_present_count=0; hwm_drag_present_total_ms=hwm_drag_present_max_ms=0; hwm_prof_drag_ticks=0; hwm_prof_drag_events=0; hwm_feedback_shows=0; hwm_feedback_show_max_ms=0; hwm_ax_resizes_sent=0; hwm_ax_resizes_coalesced=0; hwm_ax_resize_max_ms=0; hwm_max_frame_ms=0; hwm_slow_frames=0; hwm_frames=0; }
        return;
    }
    if(token_equals(command,"transport") || token_equals(command,"transport-reset")) {
        fprintf(rsp,"{\"packets_sent\":%llu,\"frames_held\":%llu,\"replies_collected\":%llu,\"pending\":%d,\"ack_wait_total_ms\":%lld,\"ack_wait_max_ms\":%lld,\"command_wait_total_ms\":%lld,\"command_wait_max_ms\":%lld,\"ack_is_presentation\":false}\n",
            (unsigned long long)hwm_sa_frames_sent,(unsigned long long)hwm_sa_frames_held,
            (unsigned long long)hwm_sa_replies,hwm_sa_plane_pending_count,hwm_sa_ack_wait_total_ms,hwm_sa_ack_wait_max_ms,
            hwm_sa_command_wait_total_ms,hwm_sa_command_wait_max_ms);
        if(token_equals(command,"transport-reset")) {
            hwm_sa_frames_sent=hwm_sa_frames_held=hwm_sa_replies=0;
            hwm_sa_ack_wait_total_ms=hwm_sa_ack_wait_max_ms=0;
            hwm_sa_command_wait_total_ms=hwm_sa_command_wait_max_ms=0;
        }
        return;
    }
    if(token_equals(command,"pacing") || token_equals(command,"pacing-reset")) {
        fprintf(rsp,"{\"frames\":%llu,\"frames_over_8ms\":%llu,\"max_frame_ms\":%.3f,\"tick_latency_avg_ms\":%.3f,\"tick_latency_max_ms\":%.3f,\"ticks_late_over_4ms\":%llu,\"frames_dropped\":%llu,\"frame_gap_max_ms\":%.3f,\"stalls_over_2ms\":%llu,\"stall_max_ms\":%.3f,\"stall_event\":\"%s\",\"stall_section\":\"%s\",\"stall_section_ms\":%.3f,\"tick_section\":\"%s\",\"tick_section_ms\":%.3f,\"events\":{",
                (unsigned long long)hwm_frames,(unsigned long long)hwm_slow_frames,hwm_max_frame_ms,hwm_event_prof[HORIZONTAL_TICK].count?hwm_tick_latency_total_ms/(double)hwm_event_prof[HORIZONTAL_TICK].count:0,hwm_tick_latency_max_ms,
                (unsigned long long)hwm_tick_late,(unsigned long long)hwm_frames_dropped,hwm_frame_gap_max_ms,(unsigned long long)hwm_stalls,hwm_stall_max_ms,hwm_stall_type>=0?hwm_event_names[hwm_stall_type]:"",hwm_stall_section?hwm_stall_section:"",
                hwm_stall_section?hwm_stall_section_ms:0,hwm_event_prof[HORIZONTAL_TICK].max_section?hwm_event_prof[HORIZONTAL_TICK].max_section:"",
                hwm_event_prof[HORIZONTAL_TICK].max_section?hwm_event_prof[HORIZONTAL_TICK].max_section_ms:0);
        bool first=true;
        for(int i=0;i<(int)(sizeof(hwm_event_names)/sizeof(*hwm_event_names)) && i<64;i++) if(hwm_event_prof[i].count) {
            fprintf(rsp,"%s\"%s\":{\"count\":%llu,\"avg_ms\":%.3f,\"max_ms\":%.3f",first?"":",",hwm_event_names[i],(unsigned long long)hwm_event_prof[i].count,hwm_event_prof[i].total_ms/(double)hwm_event_prof[i].count,hwm_event_prof[i].max_ms);
            if(hwm_event_prof[i].max_section) fprintf(rsp,",\"max_section\":\"%s\",\"max_section_ms\":%.3f",hwm_event_prof[i].max_section,hwm_event_prof[i].max_section_ms);
            fprintf(rsp,"}");
            first=false;
        }
        fprintf(rsp,"}}\n");
        if(token_equals(command,"pacing-reset")) {
            memset(hwm_event_prof,0,sizeof(hwm_event_prof)); hwm_tick_late=0; hwm_frames_dropped=0; hwm_stalls=0; hwm_stall_type=-1; hwm_stall_section=NULL;
            hwm_tick_latency_max_ms=0; hwm_tick_latency_total_ms=0; hwm_frame_gap_max_ms=0; hwm_stall_max_ms=0;
            hwm_frames=0; hwm_slow_frames=0; hwm_max_frame_ms=0; hwm_frame_log_count=0; hwm_input_log_count=0;
        }
        return;
    }
    if(token_equals(command,"frame-log")) {
        // The most recent frames and held-swipe samples, oldest first.
        uint64_t frames=hwm_frame_log_count<HWM_FRAME_LOG?hwm_frame_log_count:HWM_FRAME_LOG, inputs=hwm_input_log_count<HWM_FRAME_LOG?hwm_input_log_count:HWM_FRAME_LOG;
        fprintf(rsp,"{\"frames\":[");
        for(uint64_t i=0;i<frames;i++) { uint64_t k=(hwm_frame_log_count-frames+i)%HWM_FRAME_LOG;
            // Camera y and zoom come last, so readers of the first four fields are unchanged.
            fprintf(rsp,"%s[%.5f,%.2f,%.3f,%.3f,%.2f,%.5f]",i?",":"",hwm_frame_log[k].time,hwm_frame_log[k].offset,hwm_frame_log[k].tick_ms,hwm_frame_log[k].latency_ms,
                    hwm_frame_log[k].camera_y,hwm_frame_log[k].scale); }
        fprintf(rsp,"],\"inputs\":[");
        for(uint64_t i=0;i<inputs;i++) { uint64_t k=(hwm_input_log_count-inputs+i)%HWM_FRAME_LOG;
            fprintf(rsp,"%s[%.5f,%.2f]",i?",":"",hwm_input_log[k].time,hwm_input_log[k].offset); }
        fprintf(rsp,"],\"touch_timing\":[");
        for(uint64_t i=0;i<inputs;i++) { uint64_t k=(hwm_input_log_count-inputs+i)%HWM_FRAME_LOG;
            fprintf(rsp,"%s[%.6f,%.6f,%.6f]",i?",":"",hwm_input_log[k].time,hwm_input_log[k].arrival_time,hwm_input_log[k].handled_time); }
        fprintf(rsp,"],\"raw_touch_available\":%s,\"raw_touch_frames\":%llu}\n",hwm_mt_available?"true":"false",(unsigned long long)__atomic_load_n(&hwm_mt_frames,__ATOMIC_RELAXED)); return;
    }
    if(token_equals(command,"overview")) { hwm_action(HWM_OVERVIEW); return; }
    if(token_equals(command,"overview-cancel")) { hwm_action(HWM_OVERVIEW_CANCEL); return; }
    if(token_equals(command,"overview-progress")) {
        daemon_fail(rsp,"overview-progress was replaced by workspace zoom; use zoom, fit-all, or actual-size\n");
        return;
    }
    if (token_equals(command,"close")) { hwm_action(HWM_CLOSE); return; }
    if (token_equals(command,"quit")) { hwm_stop_requested = 1; hwm_wake(); return; }
    struct view *view = hwm_view();
    if (token_equals(command,"input-status")) {
        CFMachPortRef tap=__atomic_load_n(&g_mouse_state.handle,__ATOMIC_RELAXED);
        fprintf(rsp,"{\"tap_enabled\":%s,\"key_actions\":%llu,\"suspended\":%s,\"selecting\":%s,\"overview\":%s,\"overview_renderer\":\"native\",\"overview_windows\":%u,\"overview_frames\":%llu,\"overview_frames_over_8ms\":%llu,\"overview_max_frame_ms\":%.3f,\"overview_queue_max_ms\":%.3f,\"overview_flush_max_ms\":%.3f,\"overview_present_max_ms\":%.3f,\"overview_begin_ms\":%.3f,\"vertical_progress\":%.4f,\"overview_closing\":%s,\"overview_animating\":%s,\"overview_gesture_active\":%s,\"mission_control\":%s}\n",tap&&CGEventTapIsEnabled(tap)?"true":"false",(unsigned long long)hwm_key_actions,hwm_suspended?"true":"false",hwm_plane_selecting?"true":"false",hwm_overview_active?"true":"false",(unsigned)hwm_overview_window_count,(unsigned long long)hwm_overview_frames,(unsigned long long)hwm_overview_slow_frames,hwm_overview_max_frame_ms,hwm_overview_queue_max_ms,hwm_overview_flush_max_ms,hwm_overview_present_max_ms,hwm_overview_begin_ms,hwm_vertical_last_progress,hwm_overview_closing?"true":"false",hwm_overview_animating?"true":"false",hwm_overview_gesture_active?"true":"false",mission_control_is_active()?"true":"false"); return;
    }
    if (token_equals(command,"status")) {
        CGRect viewport=view?hwm_bounds(view):CGRectZero;
        fprintf(rsp,"{\"version\":\"0.7.0\",\"zoom_mode\":\"%s\",\"plane\":true,\"ready\":%s,\"paused\":%s,\"backend\":%s,\"space\":%llu,\"camera\":{\"x\":%.3f,\"y\":%.3f,\"scale\":%.5f},\"viewport\":{\"x\":%.2f,\"y\":%.2f,\"width\":%.2f,\"height\":%.2f},\"autofocus\":%s,\"frames\":%llu,\"frames_over_8ms\":%llu,\"max_frame_ms\":%.3f,\"move_failures\":%llu,\"resize_operations\":%llu,\"drag_takeovers\":%llu,\"housekeeping\":{\"adopt_asks\":%llu,\"adopted_in_place\":%llu,\"alpha_repairs\":%llu,\"reveal_repairs\":%llu,\"alpha_resyncs\":%llu,\"tidy_runs\":%llu,\"find_jumps\":%llu},\"windows\":[",hwm_zoom_workspace?"workspace":hwm_plane_selecting?"preparing":"native",hwm_ready?"true":"false",hwm_paused?"true":"false",hwm_backend_ok?"true":"false",(unsigned long long)hwm_space,view?view->strip_target_offset:0,hwm_plane_y_target,hwm_plane_scale,viewport.origin.x,viewport.origin.y,viewport.size.width,viewport.size.height,g_window_manager.ffm_mode==FFM_AUTOFOCUS?"true":"false",(unsigned long long)hwm_frames,(unsigned long long)hwm_slow_frames,hwm_max_frame_ms,(unsigned long long)hwm_move_failures,(unsigned long long)hwm_resize_operations,(unsigned long long)hwm_drag_takeovers,
                (unsigned long long)hwm_adopt_asks,(unsigned long long)hwm_adopt_late_placed,(unsigned long long)hwm_alpha_repairs,(unsigned long long)hwm_reveal_repairs,
                (unsigned long long)hwm_alpha_resyncs,(unsigned long long)hwm_tidy_runs,(unsigned long long)hwm_find_jumps);
        bool comma = false;
        if (view) for (struct window_node *n = window_node_find_first_leaf(view->root); n; n = window_node_find_next_leaf(n)) {
            for (int i=0;i<n->window_count;++i) {
                struct window *w = window_manager_find_window(&g_window_manager,n->window_list[i]);
                if (!w) continue;
                fprintf(rsp,"%s{\"id\":%u,\"world\":{\"x\":%.2f,\"y\":%.2f,\"width\":%.2f,\"height\":%.2f}}",comma?",":"",w->id,w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height); comma=true;
            }
        }
        fprintf(rsp,"]}\n"); return;
    }
    if(token_equals(command,"preview-off")) { hwm_preview_hide(); return; }
    if(token_equals(command,"place") || token_equals(command,"preview")) {
        double source,target; struct token position;
        if(!hwm_number(get_token(&message),&source) || !hwm_number(get_token(&message),&target) || source<1 || source>UINT32_MAX || target<1 || target>UINT32_MAX) { daemon_fail(rsp,"expected source and target window IDs\n"); return; }
        position=get_token(&message); int placement=-1;
        if(token_equals(position,"left")) placement=HSTRIP_BEFORE_COLUMN;
        if(token_equals(position,"right")) placement=HSTRIP_AFTER_COLUMN;
        if(token_equals(position,"above")) placement=HSTRIP_ABOVE;
        if(token_equals(position,"below")) placement=HSTRIP_BELOW;
        bool commit=token_equals(command,"place"); CGRect preview=CGRectNull;
        if(commit) hwm_undo_capture();
        if(placement<0 || !hwm_place(view,(uint32_t)source,(uint32_t)target,placement,commit,commit?NULL:&preview)) daemon_fail(rsp,"invalid placement\n");
        else if(!commit) {
            CGRect actual=CGRectNull; SLSGetWindowBounds(g_connection,(uint32_t)source,&actual);
            hwm_preview_set(preview,actual);
        }
        return;
    }
    if (token_equals(command,"scroll") || token_equals(command,"width")) {
        double value;
        if (!hwm_number(get_token(&message),&value)) { daemon_fail(rsp,"expected a finite number\n"); return; }
        if (token_equals(command,"scroll")) { hwm_scroll(view,value,true); hwm_focus_follow_to(view,view->strip_target_offset); }
        else {
            struct window *w = window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
            if (!w || !hwm_focused_node(view)) { daemon_fail(rsp,"focus a tiled window first\n"); return; }
            if (value<240 || value>hwm_bounds(view).size.width) { daemon_fail(rsp,"width must be between 240 and the viewport width\n"); return; }
            hwm_reconnect_forget(w->id); hwm_undo_capture(); hwm_column_width(view,w,value); hwm_layout(view,true);
        }
        return;
    }
    char *names[] = {"left","right","move-left","move-right","float","full","center","home","pause","reflow"};
    int actions[] = {HWM_LEFT,HWM_RIGHT,HWM_MOVE_LEFT,HWM_MOVE_RIGHT,HWM_FLOAT,HWM_FULL,HWM_CENTER,HWM_HOME,HWM_PAUSE,HWM_REFLOW};
    for (int i=0;i<10;++i) if (token_equals(command,names[i])) { hwm_action(actions[i]); return; }
    daemon_fail(rsp,"strip commands: status, config-status, subscribe, left, right, move-left, move-right, move-first, move-last, float, sticky, full, center, home, scroll <offset>, width <points>, fit-visible, equalize, strip-up, strip-down, strip-<1-9>, send-strip-up, send-strip-down, send-strip-<1-9>, mark [key], jump-mark [key], jump <bundle id> [launch command], layout-save <name>, layout-load <name>, layout-list, overview, commands, reload-config, pause, reflow, quit\n");
}

void horizontal_plane_action(const char *name)
{
    if(!name || (strcmp(name,"fit-all") && strcmp(name,"fit-focused") && strcmp(name,"actual-size"))) return;
    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(name),HWM_NAMED_ACTION);
}

static NSArray *hwm_command_sections(void)
{
    if(hwm_paused) return @[@[@"Tana2D",@[@[@"pause",@"Resume Tana2D"],@[@"setup",@"Setup & Settings…"]]]];
    return @[
      @[@"Workspace",@[@[@"select-window",@"Show workspace"],@[@"mouse-mode",@"Mouse Mode"],@[@"actual-size",@"Return to window (100%)"],@[@"home",@"Return to origin"]]],
      @[@"Navigate",@[@[@"find-window",@"Find window…"],@[@"view-back",@"Back to previous view"],@[@"view-forward",@"Forward to next view"],@[@"save-view",@"Save named view…"],@[@"recall-view",@"Recall named view…"],@[@"return-window",@"Return summoned window"],@[@"left",@"Focus left"],@[@"right",@"Focus right"],@[@"up",@"Focus above"],@[@"down",@"Focus below"],@[@"previous",@"Previous window"],@[@"center",@"Center window"]]],
      @[@"Selection",@[@[@"mark-window",@"Select or deselect window"],@[@"group-windows",@"Group or ungroup windows"],@[@"clear-marks",@"Clear selection"],@[@"tile-marked",@"Tile selected windows"]]],
      @[@"Arrange",@[@[@"move-left",@"Move left"],@[@"move-right",@"Move right"],@[@"move-up",@"Move up"],@[@"move-down",@"Move down"],@[@"tile-screen",@"Tile windows on screen"],@[@"tidy",@"Tidy up windows"],@[@"arrange-grid",@"Arrange in grid"],@[@"preset-width",@"Cycle window width"],@[@"undo",@"Undo arrangement"],@[@"redo",@"Redo arrangement"]]],
      @[@"Window",@[@[@"fullscreen",@"Enter / exit full screen"],@[@"maximize",@"Fill screen at 100%"],@[@"float",@"Float / tile"],@[@"pinch-app",@"Two-finger pinch: this app / the workspace"],@[@"close",@"Close window"],@[@"terminal",@"New terminal"],@[@"browser",@"Open browser"]]],
      @[@"Tana2D",@[@[@"setup",@"Setup & Settings…"],@[@"reload-config",@"Reload config file"],@[@"pause",@"Pause / resume"]]]];
}
static NSArray *hwm_palette_commands(void)
{
    NSMutableArray *commands=[NSMutableArray array];
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    for(NSArray *section in hwm_command_sections()) for(NSArray *entry in section[1])
        [commands addObject:@[entry[0],[NSString stringWithFormat:@"%@: %@",section[0],entry[1]],TanaBindingDescription(snapshot.shortcuts[entry[0]])]];
    [commands addObject:@[@"quit",@"Tana2D: Quit and restore windows",@""]];
    [snapshot release];
    return commands;
}
@interface TanaApplicationDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, retain) NSStatusItem *mouseItem;
@end
@implementation TanaApplicationDelegate
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible
{ (void)app; (void)visible; [[TanaSetup shared] showForStartup:NO preview:NO]; return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app
{ (void)app; if(!hwm_ready) return NSTerminateNow; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("quit"),HWM_NAMED_ACTION); return NSTerminateCancel; }
- (void)browse:(id)sender
{
    (void)sender;
    if(NSApp.currentEvent.type==NSEventTypeRightMouseUp ||
       (NSApp.currentEvent.modifierFlags & NSEventModifierFlagControl)) {
        [[TanaSetup shared] showForStartup:NO preview:NO];
        return;
    }
    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("select-window"),HWM_NAMED_ACTION);
}
@end
static TanaApplicationDelegate *tana_application_delegate;

/* Only Mouse Mode adds a status item. Commands live in the palette. */
static void hwm_mouse_button(bool enabled,bool browsing,bool paused,bool lost)
{
    if(!enabled) {
        if(tana_application_delegate.mouseItem) [NSStatusBar.systemStatusBar removeStatusItem:tana_application_delegate.mouseItem];
        tana_application_delegate.mouseItem=nil;
        return;
    }
    if(!tana_application_delegate.mouseItem) {
        tana_application_delegate.mouseItem=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        tana_application_delegate.mouseItem.button.target=tana_application_delegate;
        tana_application_delegate.mouseItem.button.action=@selector(browse:);
        [tana_application_delegate.mouseItem.button sendActionOn:NSEventMaskLeftMouseUp|NSEventMaskRightMouseUp];
    }
    NSStatusBarButton *button=tana_application_delegate.mouseItem.button;
    NSString *label=browsing ? @"Return to previous view" : @"Browse workspace with mouse";
    NSImage *icon=[NSImage imageWithSystemSymbolName:browsing ? @"computermouse.fill" : @"computermouse"
                            accessibilityDescription:label];
    icon.template=YES;
    button.image=icon; button.title=icon ? @"" : browsing ? @"Return" : @"Browse";
    button.enabled=!paused && !lost;
    button.accessibilityLabel=label;
    button.toolTip=lost ? @"Open Tana2D to reconnect the window helper." :
                   paused ? @"Tana2D is paused. Choose Resume Tana2D in the command palette." :
                   browsing ? @"Drag to pan, wheel to zoom, click a window to enter. Click here to return."
                            : @"⌘ + wheel to zoom. Middle-drag to pan. Click to browse or right-click for Settings.";
}
static void hwm_menu_status(void)
{
    bool paused=hwm_paused,lost=hwm_helper_lost_shown,browsing=atomic_load(&hwm_workspace_browsing);
    if(!browsing) atomic_store(&hwm_spring_active,false);
    dispatch_async(dispatch_get_main_queue(),^{
        if(tana_application_delegate) hwm_mouse_button(horizontal_mouse_mode(),browsing,paused,lost);
    });
}
static void hwm_menu_begin(void)
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    tana_application_delegate=[TanaApplicationDelegate new]; NSApp.delegate=tana_application_delegate;
    hwm_menu_status();
    [NSNotificationCenter.defaultCenter addObserverForName:@"TanaSettingsSaved" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        (void)note;
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("reload-config"),HWM_NAMED_ACTION);
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        atomic_store(&hwm_native_input_active,note.object==[TanaSetup shared].window || note.object==[TanaPalette shared].panel);
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidResignKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if(note.object==[TanaSetup shared].window || note.object==[TanaPalette shared].panel)
            atomic_store(&hwm_native_input_active,false);
    }];
    [[NSDistributedNotificationCenter defaultCenter] addObserverForName:@"com.apple.screenIsLocked" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        (void)n; hwm_suspended=true;
        (void)hwm_plane_interaction_tap_abort();
        event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(intptr_t)HWM_PLANE_INTERRUPT_SUSPEND,HWM_PLANE_INTERRUPT);
        [[HorizontalWindowOverview sharedOverview] dismissImmediately];
        event_loop_post(&g_event_loop,HORIZONTAL_OVERVIEW_DONE,NULL,0);
    }];
    [[NSWorkspace sharedWorkspace].notificationCenter addObserverForName:NSWorkspaceSessionDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        (void)n; event_loop_post(&g_event_loop,HORIZONTAL_RESUME,NULL,0);
    }];
    [[NSDistributedNotificationCenter defaultCenter] addObserverForName:@"com.apple.screenIsUnlocked" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        (void)n;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ event_loop_post(&g_event_loop,HORIZONTAL_RESUME,NULL,0); });
    }];
}

/* Bring every window's opacity in line with the dim setting, or (restore) hand
 * back full opacity to those Tana2D changed. Untouched windows are left alone. */
static void hwm_alpha_sync(bool restore)
{
    table_for(struct window *w,g_window_manager.window, {
        if(!w->is_root || w->strip_close_pending || !window_manager_is_window_eligible(w) || !window_manager_is_plane_window(w)) continue;
        float current=w->strip_alpha>0 ? w->strip_alpha : 1;
        float target=restore ? 1 : hwm_window_alpha(w);
        if(fabsf(current-target)<.001f) continue;
        scripting_addition_set_opacity(w->id,target,.16f);
        w->strip_alpha=target;
    })
}

static NSString *hwm_state_path(void)
{
#ifdef HWM_TEST_FIXTURE_ONLY
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"tana2d-fixture-only-layout.json"];
#endif
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Tana2D/layout.json"];
}
static long long hwm_boot_time(void)
{
    struct timeval boot = {0}; size_t length = sizeof(boot);
    sysctlbyname("kern.boottime",&boot,&length,NULL,0);
    return boot.tv_sec;
}
#include "plane_late_restore.m"
#include "plane_saved_display.m"
static void hwm_save_state_now(bool wait)
{
    struct view *view = hwm_view(); if (!view || hwm_resume_load_state) return;
    NSMutableArray *order = [NSMutableArray array];
    for (struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n))
        for (int i=0;i<n->window_count;++i) [order addObject:@(n->window_list[i])];
    NSMutableArray *windows = [NSMutableArray array];
    /* With several planes, each window's plane, by display. Quitting puts
     * every window back on the desktop it had before Tana2D, so the desktop a
     * window is on when Tana2D starts again does not say which plane it was
     * on; its world position means something only on that plane. */
    NSMutableDictionary *plane_uuids=[NSMutableDictionary dictionary];
    for(int i=0;i<hwm_planes.count;i++) {
        HWMDisplayPlane *p=&hwm_planes.plane[i];
        if(p->uuid[0]) plane_uuids[@(p->display)]=[NSString stringWithUTF8String:p->uuid];
        else {
            CFStringRef uuid=display_uuid(p->display);
            if(uuid) { plane_uuids[@(p->display)]=(__bridge NSString *)uuid; CFRelease(uuid); }
        }
    }
    /* The plane-window test without its live level read: that was a
     * WindowServer round trip per window, on the frame thread, at the end of
     * every animation (6 ms measured). Loading checks the level itself. */
    table_for (struct window *w,g_window_manager.window, {
        if (!w->application || !window_manager_is_window_eligible(w) || !w->is_root || !window_can_move(w) ||
            window_manager_is_secondary_window(w) || window_manager_is_transient_window(w)) continue;
        NSDictionary *entry=(@{@"id":@(w->id),@"pid":@(w->application->pid),@"x":@(w->strip_world_x),@"y":@(w->strip_world_y),@"width":@(w->strip_width),@"height":@(w->strip_height),@"restore_width":@(w->strip_saved_width),@"floating":@(window_check_flag(w,WINDOW_FLOAT)),@"sticky":@(w->strip_sticky)});
        struct view *home=window_manager_find_managed_window(&g_window_manager,w);
        NSString *display=home && home->layout==VIEW_STRIP ? plane_uuids[@(hwm_planes_display_of(home->sid))] : nil;
        if(display) { NSMutableDictionary *with=[[entry mutableCopy] autorelease]; with[@"display"]=display; entry=with; }
        [windows addObject:hwm_saved_window_home(w,home,entry)];
    })
    if(hwm_late_tiles.count && hwm_now()<=hwm_late_deadline) {
        for(NSNumber *wid in hwm_late_tiles)
            if(!window_manager_find_window(&g_window_manager,wid.unsignedIntValue))
                [windows addObject:hwm_late_tiles[wid]];
    }
    NSMutableArray *offsets=[NSMutableArray array]; NSMutableDictionary *marks=[NSMutableDictionary dictionary];
    for(int i=0;i<HWM_SHELVES;i++) [offsets addObject:@(i==hwm_shelf ? view->strip_target_offset : hwm_shelf_offsets[i])];
    for(int i=0;i<128;i++) if(hwm_workflow_live(hwm_marks[i])) marks[@(i).stringValue]=@{@"id":@(hwm_marks[i].id),@"pid":@(hwm_marks[i].pid)};
    /* Each display's plane keeps its own camera, by display; "camera" is the
     * live plane's, as before. */
    NSMutableArray *planes=[NSMutableArray array];
    hwm_planes_save_live();
    for(int i=0;i<hwm_planes.count;i++) {
        HWMDisplayPlane *p=&hwm_planes.plane[i];
        NSString *uuid=plane_uuids[@(p->display)];
        if(!uuid || !p->kept) continue;
        [planes addObject:@{@"display":uuid,@"space":@(p->space),@"x":@(p->camera.x),@"y":@(p->camera.y),@"scale":@(p->camera.scale)}];
    }
    hwm_saved_cameras_append(planes);
    NSDictionary *state=@{@"version":@3,@"boot":@(hwm_boot_time()),@"camera":@{@"x":@(view->strip_target_offset),@"y":@(hwm_plane_y_target),@"scale":@(hwm_plane_scale)},@"planes":planes,@"order":order,@"windows":windows,@"marks":marks,@"groups":hwm_group_export()};
    NSString *path=hwm_state_path();
    NSData *data=[NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
    if(!data) { warn("Tana2D: layout could not be saved.\n"); return; }
    hwm_state_pending=false;
    // The snapshot is taken here; the disk is touched on its own queue, in
    // order, so a save after every settled animation never costs a frame.
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("tana2d.state",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0)); });
    void (^write)(void)=^{
        NSError *error=nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error];
        if ([data writeToFile:path options:NSDataWritingAtomic error:&error])
            [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:path error:nil];
        else warn("Tana2D: layout could not be saved: %s\n",error.localizedDescription.UTF8String);
    };
    if(wait) dispatch_sync(queue,write); else dispatch_async(queue,write);
}
static void hwm_save_state(void) { hwm_save_state_now(false); }
/* True when the saved layout was this boot's and was applied. */
static bool hwm_load_state(void)
{
    NSData *data=[NSData dataWithContentsOfFile:hwm_state_path()];
    if (!data) return false;
    id state=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![state isKindOfClass:[NSDictionary class]] || ![state[@"version"] isKindOfClass:[NSNumber class]] || ![state[@"boot"] isKindOfClass:[NSNumber class]] || ([state[@"version"] intValue]!=2 && [state[@"version"] intValue]!=3) || [state[@"boot"] longLongValue]!=hwm_boot_time()) return false;
    if (![state[@"windows"] isKindOfClass:[NSArray class]] || ![state[@"order"] isKindOfClass:[NSArray class]]) return false;
    hwm_late_reset(hwm_now());
    NSMutableSet *matched=[NSMutableSet set];
    NSMutableArray *homes=[NSMutableArray array]; // [window id, display UUID] for windows saved on a plane.
    for (id entry in state[@"windows"]) {
        if (![entry isKindOfClass:[NSDictionary class]] || ![entry[@"id"] isKindOfClass:[NSNumber class]] || ![entry[@"pid"] isKindOfClass:[NSNumber class]]) continue;
        struct window *w=window_manager_find_window(&g_window_manager,[entry[@"id"] unsignedIntValue]);
        if(!w && [state[@"version"] intValue]==3) {
            int cid=0; pid_t owner=0;
            if(SLSGetWindowOwner(g_connection,[entry[@"id"] unsignedIntValue],&cid)==kCGErrorSuccess &&
               SLSConnectionGetPID(cid,&owner)==kCGErrorSuccess) hwm_late_remember(entry,owner);
        }
        if (!w || !w->application || w->application->pid != [entry[@"pid"] intValue] || !window_manager_is_plane_window(w)) continue;
        if ([entry[@"display"] isKindOfClass:[NSString class]]) [homes addObject:@[entry[@"id"],entry[@"display"]]];
        double width=[entry[@"width"] isKindOfClass:[NSNumber class]] ? [entry[@"width"] doubleValue] : 0;
        if ([state[@"version"] intValue]>=3 && isfinite(width) && width>=160 && width<=20000) w->strip_width=width;
        double height=[entry[@"height"] isKindOfClass:[NSNumber class]] ? [entry[@"height"] doubleValue] : 0;
        if ([state[@"version"] intValue]>=3 && isfinite(height) && height>=100 && height<=20000) w->strip_height=height;
        if(!hwm_zoom_restore_sizes) hwm_zoom_restore_sizes=[NSMutableSet new];
        [hwm_zoom_restore_sizes addObject:@(w->id)];
        double x=[entry[@"x"] isKindOfClass:[NSNumber class]] ? [entry[@"x"] doubleValue] : NAN;
        double y=[entry[@"y"] isKindOfClass:[NSNumber class]] ? [entry[@"y"] doubleValue] : NAN;
        if(isfinite(x) && isfinite(y)) { w->strip_world_x=x; w->strip_world_y=y; w->strip_initialized=true; }
        double saved=[entry[@"restore_width"] isKindOfClass:[NSNumber class]] ? [entry[@"restore_width"] doubleValue] : 0;
        w->strip_column=w->id;
        w->strip_saved_width=isfinite(saved) && saved>=240 && saved<=20000 ? saved : 800;
        w->strip_full_width=false; w->strip_weight=1; w->strip_shelf=0;
        w->strip_sticky=[entry[@"sticky"] isKindOfClass:[NSNumber class]] && [entry[@"sticky"] boolValue];
        if ([entry[@"floating"] isKindOfClass:[NSNumber class]])
            window_manager_make_window_floating(&g_space_manager,&g_window_manager,w,[entry[@"floating"] boolValue],true);
        [matched addObject:entry[@"id"]];
    }
    struct view *view=hwm_view();
    if(!view) return false;
    struct window_node *slot=window_node_find_first_leaf(view->root);
    for (id identifier in state[@"order"]) {
        if (![identifier isKindOfClass:[NSNumber class]] || ![matched containsObject:identifier] || !slot) continue;
        struct window_node *found=view_find_window_node(view,[identifier unsignedIntValue]);
        if (!found) continue;
        // Bubble instead of swap to preserve the order of newly created windows.
        while (found != slot) {
            struct window_node *previous=window_node_find_prev_leaf(found);
            if (!previous) break;
            window_node_swap_window_list(previous,found); found=previous;
        }
        // Stacked windows share a leaf. Do not advance again for a second
        // ID in the leaf that has just been put into place.
        for(int i=0;i<slot->window_count;i++) [matched removeObject:@(slot->window_list[i])];
        slot=window_node_find_next_leaf(slot);
    }
    if ([state[@"marks"] isKindOfClass:[NSDictionary class]]) for (NSString *key in state[@"marks"]) {
        NSDictionary *mark=state[@"marks"][key]; int code=[key isKindOfClass:[NSString class]] ? key.intValue : -1;
        if (code<0 || code>=128 || ![mark isKindOfClass:[NSDictionary class]] || ![mark[@"id"] isKindOfClass:[NSNumber class]] || ![mark[@"pid"] isKindOfClass:[NSNumber class]]) continue;
        hwm_marks[code]=(HWMWorkflowIdentity){[mark[@"id"] unsignedIntValue],[mark[@"pid"] intValue]};
    }
    NSDictionary *camera=[state[@"camera"] isKindOfClass:[NSDictionary class]] ? state[@"camera"] : nil;
    /* Saved with several displays: every plane's camera, found by display.
     * The live plane may be another display's than when it was saved. */
    NSArray *planes=[state[@"planes"] isKindOfClass:[NSArray class]] ? state[@"planes"] : nil;
    // A live camera saved on another display is not a fallback for a new one.
    if(planes.count) camera=nil;
    for(NSDictionary *entry in planes) {
        if(![entry isKindOfClass:[NSDictionary class]] || ![entry[@"display"] isKindOfClass:[NSString class]]) continue;
        int index=hwm_planes_for_display_uuid(entry[@"display"]);
        double px=[entry[@"x"] isKindOfClass:[NSNumber class]] ? [entry[@"x"] doubleValue] : NAN;
        double py=[entry[@"y"] isKindOfClass:[NSNumber class]] ? [entry[@"y"] doubleValue] : NAN;
        double ps=[entry[@"scale"] isKindOfClass:[NSNumber class]] ? [entry[@"scale"] doubleValue] : NAN;
        if(!isfinite(px) || !isfinite(py) || !isfinite(ps) || ps<=0) continue;
        if(index<0) {
            uint64_t space=[entry[@"space"] isKindOfClass:NSNumber.class] ? [entry[@"space"] unsignedLongLongValue] : 0;
            hwm_saved_camera(entry[@"display"],space,(HWMPlaneCamera){px,py,hwm_plane_zoom_clamp(ps)});
            continue;
        }
        if(hwm_planes.plane[index].space==hwm_space) { camera=entry; continue; }
        HWMDisplayPlane *p=&hwm_planes.plane[index];
        p->camera=(HWMPlaneCamera){px,py,hwm_plane_zoom_clamp(ps)}; p->kept=true;
        p->fit=p->workspace=p->camera.scale<1;
        struct view *other=space_manager_find_view(&g_space_manager,p->space);
        if(other && other->layout==VIEW_STRIP)
            other->strip_offset=other->strip_target_offset=px;
    }
    double x=[camera[@"x"] isKindOfClass:[NSNumber class]] ? [camera[@"x"] doubleValue] : 0;
    double y=[camera[@"y"] isKindOfClass:[NSNumber class]] ? [camera[@"y"] doubleValue] : 0;
    double scale=[camera[@"scale"] isKindOfClass:[NSNumber class]] ? [camera[@"scale"] doubleValue] : 1;
    if(isfinite(scale) && scale>0) { hwm_plane_scale=hwm_plane_zoom_clamp(scale); hwm_plane_fit_active=fabs(hwm_plane_scale-1)>.001; }
    if([state[@"groups"] isKindOfClass:[NSArray class]]) hwm_group_restore(state[@"groups"]);
    hwm_zoom_workspace=hwm_plane_scale<1; hwm_plane_selecting=false;
    hwm_plane_set_camera(view,isfinite(x)?x:0,isfinite(y)?y:0,false);
    /* Each window back on the plane it was saved on. Started from the desktop
     * that quitting gave back to it, a window could take another display's
     * plane with its own world position and be drawn far out of sight there
     * (2026-11-28). A window whose display is gone joins the plane it is on
     * now, from where it is on screen. Floating windows are left as they are. */
    for(NSArray *home in homes) {
        struct window *w=window_manager_find_window(&g_window_manager,[home[0] unsignedIntValue]);
        struct view *from=w ? window_manager_find_managed_window(&g_window_manager,w) : NULL;
        if(!from || from->layout!=VIEW_STRIP) continue;
        int index=hwm_planes_for_display_uuid(home[1]);
        if(index>=0 && hwm_planes.plane[index].space==from->sid) continue;
        HWMPlaneRect saved={w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height};
        if(index>=0 && hwm_planes.plane[index].visible) {
            struct view *dest=space_manager_find_view(&g_space_manager,hwm_planes.plane[index].space);
            if(dest && dest->layout==VIEW_STRIP && hwm_planes_place(w,dest,(HWMPlanePoint){saved.x,saved.y})) continue;
        }
        // A missing display or a failed transfer must not strand a window at
        // the other plane's coordinates. The saved home survives a restart.
        struct view *local=window_manager_find_managed_window(&g_window_manager,w);
        if(!local || local->layout!=VIEW_STRIP) continue;
        HWMPlanePoint fallback=hwm_saved_fallback(hwm_view_camera(local,hwm_now()),hwm_bounds(local),w->frame,w->strip_width,w->strip_height);
        w->strip_world_x=w->strip_from_x=fallback.x; w->strip_world_y=w->strip_from_y=fallback.y;
        w->strip_initialized=w->strip_placed=w->strip_transform_dirty=true;
        hwm_saved_transfer(w,local,home[1],saved,index>=0);
    }
    /* Windows the file does not know (opened since it was saved) are
     * already somewhere: they take their place from where they are on
     * screen at the restored camera, clear of the restored windows. Left
     * uninitialised they all sat at the world origin. */
    CGRect bounds=hwm_bounds(view);
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=hwm_tile(n->window_list[i]);
        if(!w || w->strip_initialized || w->strip_close_ghost) continue;
        CGRect f=w->frame;
        if(SLSGetWindowBounds(g_connection,w->id,&f)!=kCGErrorSuccess || f.size.width<=0 || f.size.height<=0) f=w->frame;
        w->strip_width=fmax(160,f.size.width); w->strip_height=fmax(100,f.size.height);
        double wx=(f.origin.x-bounds.origin.x)/hwm_plane_scale+view->strip_offset;
        double wy=(f.origin.y-bounds.origin.y)/hwm_plane_scale+hwm_plane_y_target;
        hwm_plane_find_free(view,w,&wx,&wy,w->strip_width,w->strip_height);
        w->strip_world_x=wx; w->strip_world_y=wy; w->strip_column=w->id; w->strip_initialized=true;
    }
    return true;
}
static void hwm_signal_stop(int signal_number) { (void)signal_number; hwm_stop_requested = 1; }
static void hwm_remember(struct window *window)
{
    if (window->strip_remembered) return;
    window->strip_remembered = true;
    window->strip_original_frame = window->frame;
    window->strip_original_space = window_space(window->id);
    int raw_layer = window_sub_level(window->id);
    window->strip_original_layer = LAYER_NORMAL;
    for (int key=0;key<kCGNumberOfWindowLevelKeys;++key) {
        if (CGWindowLevelForKey((CGWindowLevelKey)key)==raw_layer) {
            window->strip_original_layer=key; break;
        }
    }
}
static bool horizontal_fullscreen_exit_owned(void) { return hwm_ready && !hwm_paused; }
/* A child attached after it was announced follows its parent from now on,
 * rather than from the next housekeeping sweep (up to half a second later). */
static void horizontal_window_settled_float(struct window *window)
{
    if(!hwm_ready || !window || window->strip_owner) return;
    if(hwm_satellite_valid(window)) hwm_satellite_adopt(window);
}
static void horizontal_window_added(struct window *window)
{
    hwm_snap_index_invalidate();
    if (!window->is_root || !window_manager_is_window_eligible(window)) return;
    hwm_remember(window);
    if (!hwm_ready) return;
    window->strip_added=hwm_now(); window->strip_shelf=hwm_shelf;
    horizontal_destination(window,window_space(window->id));
    hwm_apply_app_rule(window);
    if (window_check_flag(window,WINDOW_FLOAT)) scripting_addition_set_layer(window->id,LAYER_ABOVE);
}
/* Added as if new, but seen since it appeared: if it then joins the plane
 * (horizontal_window_joins), it is placed where it has been shown. */
static void horizontal_window_identified(struct window *window,double shown)
{
    horizontal_window_added(window);
    if(window->strip_added>0 && shown>0) window->strip_added-=shown;
}
#include "menu_bar_underlap.m"
static void hwm_shutdown(void)
{
    if (!hwm_ready) return;
    hwm_plane_abort_interaction(NULL,HWM_PLANE_INTERRUPT_SHUTDOWN);
    if(hwm_zoom_group)dispatch_group_wait(hwm_zoom_group,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));
    dispatch_sync(dispatch_get_main_queue(), ^{ hwm_mt_end(); hwm_ca_stop(); });
    horizontal_overview_done();
    hwm_preview_hide_immediately();
    hwm_feedback_hide();
    hwm_cancel_closing();
    hwm_underlap_release_all(); // Every window leaves with its document tag.
    hwm_plane_reset_all_transforms();
    hwm_visibility_restore_all();
    hwm_alpha_sync(true);
    hwm_save_state_now(true); // On disk before the process goes away.
    window_manager_set_menubar_opacity(&g_window_manager,1.0f);
    hwm_ready = false;
    __atomic_store_n(&hwm_active,false,__ATOMIC_RELEASE);
    if(hwm_display_link) CVDisplayLinkStop(hwm_display_link);
    if(hwm_fallback_timer) dispatch_source_cancel(hwm_fallback_timer);
    // Restore geometry before releasing the lock. No window remains stranded
    // offscreen when the app quits normally or receives SIGTERM/SIGINT.
    table_for (struct window *window, g_window_manager.window, {
        if (!window->strip_remembered || !window_manager_is_window_eligible(window) || window_check_flag(window,WINDOW_FULLSCREEN) || !space_is_user(window->strip_original_space)) continue;
        CGRect f = window->strip_original_frame;
        if (space_is_user(window->strip_original_space))
            scripting_addition_move_window_to_space(window->strip_original_space,window->id);
        window_manager_set_window_frame(window,f.origin.x,f.origin.y,f.size.width,f.size.height);
        scripting_addition_move_window(window->id,f.origin.x,f.origin.y);
        // The helper accepts CGWindowLevelKey, not a raw WindowServer sublevel.
        scripting_addition_set_layer(window->id,window->strip_original_layer);
    })
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
}
static void horizontal_begin(void)
{
    hwm_space = space_manager_active_space();
    if (!space_is_user(hwm_space)) error("Tana2D: start from a normal desktop, not native fullscreen.\n");
    char helper_version[256] = {0}; uint32_t helper_attributes = 0;
    // Direct WindowServer placement does not depend on Dock's optional
    // set-front-window signature. AX supplies window activation separately.
    hwm_backend_ok = scripting_addition_request_handshake(helper_version,sizeof(helper_version),&helper_attributes) &&
                     OSAX_VERSION_COMPATIBLE(helper_version) && (helper_attributes & OSAX_ATTRIB_PLANE_TRANSFORM);
    if (!hwm_backend_ok) error("Tana2D: window helper is unavailable; no windows were moved. Open Tana2D Setup & Settings to reconnect.\n");
    hwm_config_begin();
    hwm_ready = true;
    hwm_planes_refresh(); // One plane per display, hwm_space's live.
    dispatch_async(dispatch_get_main_queue(), ^{ hwm_mt_begin(); });
    signal(SIGTERM, hwm_signal_stop);
    signal(SIGINT, hwm_signal_stop);
    /* Every window joins its display's plane, independent of its app's saved
     * Space (with one display, the one plane). */
    table_for (struct window *window, g_window_manager.window, {
        hwm_remember(window);
        window->strip_placed=true; // Already somewhere; only windows opened from now on are given a place.
        if (window->is_root && window_manager_is_window_eligible(window) && space_is_user(window_space(window->id))) {
            uint64_t home = hwm_planes_destination(window, window_space(window->id));
            if (window_space(window->id) != home) window_manager_send_window_to_space(&g_space_manager,&g_window_manager,window,home,false);
            if (window_check_flag(window,WINDOW_FLOAT)) scripting_addition_set_layer(window->id,LAYER_ABOVE);
            uint8_t ordered=0; SLSWindowIsOrderedIn(g_connection,window->id,&ordered);
            // A window closed but kept by its application (Slack, say) joins when shown again.
            if (!ordered) window->strip_ordered_out=true;
            if (ordered && window_manager_should_manage_window(window) && !window_manager_find_managed_window(&g_window_manager,window)) {
                struct view *view = space_manager_tile_window_on_space(&g_space_manager,window,home);
                window_manager_add_managed_window(&g_window_manager,window,view);
            }
        }
    })
    update_window_notifications();
    table_for(struct window *w,g_window_manager.window,{ horizontal_ordered(w->id); })
    CFDictionaryRef session=CGSessionCopyCurrentDictionary();
    if(session) { hwm_suspended=[((__bridge NSDictionary *)session)[@"CGSSessionScreenIsLocked"] boolValue]; CFRelease(session); }
    hwm_start_clock();
    int observed=0;
    table_for(struct application *a,g_window_manager.application,{ (void)a; ++observed; })
    hwm_resume_load_state=observed==0;
    if(!hwm_resume_load_state) {
        /* A layout saved in an earlier boot names windows that no longer
         * exist: arrange a grid then, as on a first launch. */
        if(!([[NSFileManager defaultManager] fileExistsAtPath:hwm_state_path()] && hwm_load_state())) { hwm_layout(hwm_view(),false); hwm_plane_arrange_grid(hwm_view()); }
    }
    hwm_layout(hwm_view(),true);
    /* Every display's plane is drawn once, then the one under the pointer is
     * live (hwm_planes_paint_step). With one plane, that one at once. */
    hwm_planes_paint_begin();
    if(!hwm_planes_painting()) hwm_planes_follow_cursor(true);
    hwm_external_borders_refresh();
    hwm_alpha_focus=hwm_feedback_focus_id=g_window_manager.focused_window_id;
    hwm_alpha_sync(false);
    dispatch_async(dispatch_get_main_queue(), ^{
        // An agent with no windows of its own is a candidate for App Nap,
        // which throttles exactly the timers and threads that draw frames.
        static id activity;
        if(!activity) activity=[[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Window management must respond to input without delay"] retain];
        hwm_menu_begin();
        [[HorizontalWindowOverview sharedOverview] prepareForScreenFrame:CGDisplayBounds(CGMainDisplayID())];
    });
}

static void horizontal_resume(void)
{
    hwm_plane_abort_interaction(NULL,HWM_PLANE_INTERRUPT_RESUME);
    if(!hwm_ready) return;
    hwm_plane_border_displays_changed();
    float menu_alpha=space_is_fullscreen(space_manager_active_space()) ? 1.0f : g_window_manager.menubar_opacity;
    SLSSetMenuBarInsetAndAlpha(g_connection,0,1,menu_alpha);
    hwm_cancel_closing();
    hwm_suspended=false;
    hwm_start_clock();
    dispatch_async(dispatch_get_main_queue(),^{ hwm_mt_refresh(true); });
    table_for(struct process *process,g_process_manager.process, {
        if (!window_manager_find_application(&g_window_manager,process->pid) && workspace_application_is_observable(process))
            EVENT_HANDLER_APPLICATION_LAUNCHED(process,hwm_resume_load_state);
    })
    space_manager_refresh_application_windows(&g_space_manager);
    table_for(struct window *w,g_window_manager.window, {
        if(w->is_root && window_manager_is_window_eligible(w) && space_is_user(window_space(w->id))) {
            uint64_t home=horizontal_destination(w,window_space(w->id));
            if(window_manager_should_manage_window(w) && !window_manager_find_managed_window(&g_window_manager,w)) {
                struct view *view=space_manager_tile_window_on_space(&g_space_manager,w,hwm_planes_is_plane_space(home) ? home : hwm_space);
                window_manager_add_managed_window(&g_window_manager,w,view);
            }
            w->strip_last_frame=CGRectNull;
        }
    })
    if(hwm_resume_load_state) { hwm_resume_load_state=false;
        /* A layout saved in an earlier boot names windows that no longer
         * exist: arrange a grid then, as on a first launch. */
        if(!([[NSFileManager defaultManager] fileExistsAtPath:hwm_state_path()] && hwm_load_state())) { hwm_layout(hwm_view(),false); hwm_plane_arrange_grid(hwm_view()); }
    }
    /* Each window animates from its native frame. Zoomed out that is not
     * where it is drawn, and every window flew in from far away. */
    hwm_layout(hwm_view(),!(hwm_plane_scale<1));
    struct window *focus=window_manager_focused_window(&g_window_manager);
    if(focus) horizontal_focused(focus,window_manager_find_managed_window(&g_window_manager,focus));
}

#include "plane_clock.m"
static void hwm_start_clock(void)
{
    if(!hwm_fallback_timer) {
        hwm_fallback_timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
        dispatch_source_set_timer(hwm_fallback_timer,dispatch_time(DISPATCH_TIME_NOW,0),NSEC_PER_SEC/10,10*NSEC_PER_MSEC);
        __block double last_reconcile=0,last_devices=0; __block int pace=1;
        dispatch_source_set_event_handler(hwm_fallback_timer,^{
            double now=hwm_now(); bool expected=false;
            if(now-last_reconcile>.095 && __atomic_compare_exchange_n(&hwm_reconcile_pending,&expected,true,false,__ATOMIC_ACQ_REL,__ATOMIC_RELAXED)) {
                last_reconcile=now; event_loop_post(&g_event_loop,HORIZONTAL_RECONCILE,NULL,0);
            }
            // With the display clock running this timer only paces the
            // housekeeping sweep. It becomes the frame clock, at frame rate,
            // only for as long as the display clock is not running. Long at
            // rest, nothing in the sweep is due more often than four times a
            // second (it ran ten, about 180,000 times in ten hours).
            bool stand_in=hwm_stop_requested || (!hwm_ca_clock_running && (!hwm_display_link || !CVDisplayLinkIsRunning(hwm_display_link)));
            bool resting=!stand_in && now-hwm_drawn_time>1.2 && !__atomic_load_n(&hwm_active,__ATOMIC_ACQUIRE);
            int wanted=stand_in ? 0 : resting ? 2 : 1;
            if(wanted!=pace) {
                pace=wanted;
                dispatch_source_set_timer(hwm_fallback_timer,dispatch_time(DISPATCH_TIME_NOW,0),
                                          pace==0 ? NSEC_PER_SEC/120 : pace==1 ? NSEC_PER_SEC/10 : NSEC_PER_SEC/4,(pace==0?1:10)*NSEC_PER_MSEC);
            }
            if(resting && now-last_devices>5) { last_devices=now; hwm_mt_refresh(false); }
            if(stand_in) hwm_display_tick(NULL,NULL,NULL,0,NULL,NULL);
            else if(hwm_ready && !hwm_backend_ok && !__atomic_load_n(&hwm_active,__ATOMIC_ACQUIRE)) {
                // Retry a helper that is not answering at the sweep's pace.
                bool idle=false;
                if(__atomic_compare_exchange_n(&hwm_tick_pending,&idle,true,false,__ATOMIC_ACQ_REL,__ATOMIC_RELAXED)) event_loop_post(&g_event_loop,HORIZONTAL_TICK,NULL,0);
            }
        });
        dispatch_resume(hwm_fallback_timer);
    }
    dispatch_async(dispatch_get_main_queue(), ^{ hwm_ca_start(); });
}

/* Acts on whether WindowServer has a window ordered in. */
static void horizontal_ordered_as(struct window *w,bool ordered)
{
    uint32_t wid=w->id;
    struct view *view=window_manager_find_managed_window(&g_window_manager,w);
    if(!ordered && view && view->layout==VIEW_STRIP) {
        if(!hwm_plane_reset_transform(w)) return;
        horizontal_removing(w,false);
        w->strip_ordered_out=true;
        space_manager_untile_window(view,w);
        window_manager_remove_managed_window(&g_window_manager,wid);
    } else if(!ordered && !view && w->is_root) {
        // Hidden while unmanaged (its app hidden, say): still adopt it when it returns.
        w->strip_ordered_out=true;
    } else if(ordered && w->strip_ordered_out) {
        w->strip_ordered_out=false;
        if(window_manager_should_manage_window(w) && !view) {
            /* Its own display's plane, not the live one: tiled there, it was
             * pinned to the live display at its old plane's coordinates,
             * usually out of sight, and never went back. */
            uint64_t sid=window_space(w->id);
            if(!hwm_planes_is_plane_space(sid)) {
                int plane=hwm_display_planes_for_display(&hwm_planes,w->strip_plane_display);
                sid=plane>=0 ? hwm_planes.plane[plane].space : hwm_space;
            }
            view=space_manager_tile_window_on_space(&g_space_manager,w,sid ? sid : hwm_space);
            window_manager_add_managed_window(&g_window_manager,w,view);
        }
    }
}
/* All bookkeeping stays on the event thread. The worker owns only a window
 * ID and a retained AX identity; it never reads the window manager. */
struct hwm_order_query {
    uint32_t wid;
    AXUIElementRef identity;
    uint64_t generation, submitted;
    uint8_t ordered;
    bool superseded; /* A newer complete window listing already answered. */
    CGError result;
    struct hwm_order_query *next;
};
static struct hwm_order_query *hwm_order_queries;
static dispatch_queue_t hwm_order_queue;
static void hwm_order_submit(struct hwm_order_query *query)
{
    query->submitted=query->generation;
    if(!hwm_order_queue) hwm_order_queue=dispatch_queue_create("org.tana.order-query", DISPATCH_QUEUE_SERIAL);
    dispatch_async(hwm_order_queue, ^{
        query->result=SLSWindowIsOrderedIn(g_connection,query->wid,&query->ordered);
        event_loop_post(&g_event_loop,HORIZONTAL_ORDER_RESULT,query,0);
    });
}
static void horizontal_order_result(void *context)
{
    struct hwm_order_query *query=context;
    struct window *w=window_manager_find_window(&g_window_manager,query->wid);
    enum hwm_order_action action=hwm_order_decide(query->submitted,query->generation,
        w && w->ref==query->identity,hwm_ready && !hwm_suspended,
        w && window_check_flag(w,WINDOW_FULLSCREEN),query->result==kCGErrorSuccess,query->superseded);
    if(action==HWM_ORDER_RETRY) { hwm_order_submit(query); return; }
    if(action==HWM_ORDER_APPLY) {
        horizontal_event_settle();
        EVENT_SECTION("order_apply", horizontal_ordered_as(w,query->ordered));
    }
    struct hwm_order_query **link=&hwm_order_queries;
    while(*link && *link!=query) link=&(*link)->next;
    if(*link) *link=query->next;
    CFRelease(query->identity);
    free(query);
}
static void horizontal_ordered(uint32_t wid)
{
    if(!hwm_ready || hwm_suspended) return;
    EVENT_SECTION("order_labels", hwm_plane_labels_ordered(wid));
    struct window *w=window_manager_find_window(&g_window_manager,wid);
    if(!w || !w->ref || window_check_flag(w,WINDOW_FULLSCREEN)) return;
    for(struct hwm_order_query *q=hwm_order_queries;q;q=q->next) {
        if(q->wid==wid && q->identity==w->ref) { q->superseded=false; ++q->generation; return; }
    }
    struct hwm_order_query *query=calloc(1,sizeof(*query));
    if(!query) return;
    query->wid=wid; query->identity=(AXUIElementRef)CFRetain(w->ref); query->generation=1;
    query->next=hwm_order_queries; hwm_order_queries=query;
    hwm_order_submit(query);
}

/* An application's window-created notification can be lost, or arrive before
 * the window answers Accessibility (Chrome, opening a window while busy). Such
 * a window is never tracked, so it stays where it opened while the plane moves
 * past it. WindowServer still lists it: ask its application again.
 *
 * Such a window is in plain sight, pinned to the screen while everything else
 * pans, so it is asked for again within a quarter of a second and then every
 * couple of seconds for its first half minute. The commonest case is a window
 * whose subrole was still AXUnknown when it was announced (the engine drops
 * those) and that settles moments later. Doubling from half a second to a
 * minute, as this did, left such windows pinned for 7, 15 or 31 seconds.
 * Only windows that never resolve (helper surfaces with no Accessibility)
 * back off further, to once a minute. */
static bool hwm_adopt_in_flight;
enum { HWM_ADOPT_LATE=16, HWM_ADOPT_URGENT=8 };
#define HWM_ADOPT_FIRST .25
#define HWM_ADOPT_STEADY 2.0
#define HWM_ADOPT_PATIENCE 30.0
/* An application that takes longer than this to list its windows is still
 * busy: adopted now, the frames would wait for it in window_create and
 * window_observe (up to WINDOW_CREATE_TIMEOUT each, every time the sweep
 * asked). It is asked again later, for up to HWM_ADOPT_BUSY_PATIENCE.
 * Measured on idle applications: 0.3-7 ms, and up to 24 ms the first time
 * a process asks one. */
#define HWM_ADOPT_BUSY_MS 50.0
#define HWM_ADOPT_BUSY_PATIENCE 10.0
/* Windows the sweep asked for: they were on screen before they joined the
 * plane, so they join it where they are (hwm_place_new). */
static struct { uint32_t wid; double time; } hwm_adopt_late[HWM_ADOPT_LATE];
static int hwm_adopt_late_next;
/* Windows a focus report named before they were tracked: asked for at once. */
static _Atomic uint32_t hwm_adopt_urgent[HWM_ADOPT_URGENT];
static void hwm_adopt_note_late(uint32_t wid,double now)
{
    for(int i=0;i<HWM_ADOPT_LATE;i++) if(hwm_adopt_late[i].wid==wid) { hwm_adopt_late[i].time=now; return; }
    hwm_adopt_late[hwm_adopt_late_next].wid=wid; hwm_adopt_late[hwm_adopt_late_next].time=now;
    hwm_adopt_late_next=(hwm_adopt_late_next+1)%HWM_ADOPT_LATE;
}
static bool hwm_adopt_was_late(uint32_t wid,double now)
{
    for(int i=0;i<HWM_ADOPT_LATE;i++) if(hwm_adopt_late[i].wid==wid && now-hwm_adopt_late[i].time<10) return true;
    return false;
}
/* WINDOW_FOCUSED named a window the engine does not track. Any thread. */
static void horizontal_window_unknown(uint32_t wid)
{
    if(!wid) return;
    for(int i=0;i<HWM_ADOPT_URGENT;i++) {
        uint32_t expected=0;
        if(atomic_load(&hwm_adopt_urgent[i])==wid) return;
        if(atomic_compare_exchange_strong(&hwm_adopt_urgent[i],&expected,wid)) return;
    }
}
static bool hwm_adopt_take_urgent(uint32_t wid)
{
    for(int i=0;i<HWM_ADOPT_URGENT;i++) {
        uint32_t expected=wid;
        if(atomic_compare_exchange_strong(&hwm_adopt_urgent[i],&expected,0)) return true;
    }
    return false;
}
/* A window on a plane whose application the engine does not track at all.
 * Launch handling can lose an application for good: it gives up after 32
 * passes in a second (a menu-bar app flipping its activation policy at
 * launch did that, then turned regular and opened a window that was never
 * tracked), a failed Accessibility subscription that did not time out is
 * not tried again, and a process whose name could not be read at launch is
 * never recorded. Seen: Tailscale's main window, on screen and never tiled.
 * Such an application is launched again (APPLICATION_LAUNCHED) once it is a
 * regular application that has finished launching: half a second after its
 * window is first asked about, then at a backed-off pace while the window
 * stays untracked. Menu-bar apps, agents and system UI are not regular and
 * keep their windows off the plane by design; they are never asked. */
enum { HWM_ADOPT_APPS=16 };
static struct { pid_t pid; double next, delay; } hwm_adopt_apps[HWM_ADOPT_APPS];
static void hwm_adopt_application(pid_t pid,double now)
{
    if(pid<=0 || pid==getpid()) return;
    int slot=-1,free_slot=-1;
    for(int i=0;i<HWM_ADOPT_APPS;i++) {
        if(hwm_adopt_apps[i].pid==pid) { slot=i; break; }
        // A slot not asked about for two minutes belongs to no window any more.
        if(free_slot<0 && (!hwm_adopt_apps[i].pid || now>hwm_adopt_apps[i].next+120)) free_slot=i;
    }
    if(slot<0) {
        if(free_slot<0) return;
        slot=free_slot; hwm_adopt_apps[slot].pid=pid; hwm_adopt_apps[slot].delay=.5; hwm_adopt_apps[slot].next=now+.5;
        return;
    }
    if(now<hwm_adopt_apps[slot].next) return;
    hwm_adopt_apps[slot].delay=fmin(hwm_adopt_apps[slot].delay*2,30);
    hwm_adopt_apps[slot].next=now+hwm_adopt_apps[slot].delay;
    // On the main thread, where the Carbon handler adds and removes processes.
    dispatch_async(dispatch_get_main_queue(),^{
        NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if(!app || app.terminated || !app.finishedLaunching || app.activationPolicy!=NSApplicationActivationPolicyRegular) return;
        struct process *process=NULL;
        table_for(struct process *p,g_process_manager.process,{ if(p->pid==pid && !p->terminated) process=p; })
        if(!process) {
            ProcessSerialNumber psn;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            if(GetProcessForPID(pid,&psn)!=noErr) return;
#pragma clang diagnostic pop
            if(!(process=process_create(psn,pid))) return;
            table_add(&g_process_manager.process,&process->psn,process);
        }
        debug("tana2d: %s (%d) has a window on the plane but is not tracked; launching it again\n",process->name,pid);
        event_loop_post(&g_event_loop,APPLICATION_LAUNCHED,process,0);
    });
}
/* `light`: called while frames are being drawn. Only windows missed in the
 * last few seconds, or named by a focus report, are asked for then: an answer
 * makes the frame thread create the window (a few Accessibility reads), and a
 * window the engine keeps declining must not cost a pan that repeatedly. */
static void hwm_adopt_missed_windows(double now,const uint32_t *list,int count,bool light)
{
    enum { MISSED = 64 };
    static struct { uint32_t wid; double first, next, delay; } missed[MISSED];
    if(!list) return;
    // Forget windows that closed or left this desktop.
    for(int j=0;j<MISSED;++j) {
        bool listed=false;
        for(int i=0;i<count && !listed;++i) listed=list[i]==missed[j].wid;
        if(!listed) missed[j].wid=0;
    }
    for(int i=0;i<HWM_ADOPT_URGENT;i++) {
        // An urgent window that is no longer listed, or is tracked now, is done.
        uint32_t wid=atomic_load(&hwm_adopt_urgent[i]); bool listed=false;
        for(int k=0;wid && k<count && !listed;++k) listed=list[k]==wid;
        if(wid && (!listed || window_manager_find_window(&g_window_manager,wid))) hwm_adopt_take_urgent(wid);
    }
    for(int i=0;i<count;++i) {
        uint32_t wid=list[i];
        if(window_manager_find_window(&g_window_manager,wid)) continue;
        int slot=-1,free_slot=-1;
        for(int j=0;j<MISSED;++j) {
            if(missed[j].wid==wid) { slot=j; break; }
            if(free_slot<0 && (!missed[j].wid || window_manager_find_window(&g_window_manager,missed[j].wid))) free_slot=j;
        }
        bool urgent=false;
        for(int k=0;k<HWM_ADOPT_URGENT && !urgent;k++) urgent=atomic_load(&hwm_adopt_urgent[k])==wid;
        if(slot<0) {
            if(free_slot<0) continue;
            slot=free_slot; missed[slot].wid=wid; missed[slot].first=now;
            missed[slot].delay=HWM_ADOPT_FIRST; missed[slot].next=now+HWM_ADOPT_FIRST;
            if(!urgent) continue;
        }
        if(now<missed[slot].next && !urgent) continue;
        if(light && !urgent && now-missed[slot].first>4) continue;
        /* One question at a time. A window that waits for it keeps its turn:
         * backing off windows that were never asked starved them. */
        if(__atomic_load_n(&hwm_adopt_in_flight,__ATOMIC_ACQUIRE)) break;
        int connection=0; pid_t pid=0;
        if(SLSGetWindowOwner(g_connection,wid,&connection)!=kCGErrorSuccess || SLSConnectionGetPID(connection,&pid)!=kCGErrorSuccess) continue;
        struct application *app=window_manager_find_application(&g_window_manager,pid);
        if(!app) { hwm_adopt_application(pid,now); continue; }
        if(app->firefox_ax_unavailable) {
            missed[slot].next=now+1;
            if(light && !urgent) continue;
            if(urgent) hwm_adopt_take_urgent(wid);
            struct window *w=window_manager_recover_firefox(&g_window_manager,app,wid);
            if(w && window_manager_should_manage_window(w)) {
                uint64_t sid=window_space(wid);
                struct view *v=space_manager_tile_window_on_space(&g_space_manager,w,hwm_planes_is_plane_space(sid)?sid:hwm_space);
                window_manager_add_managed_window(&g_window_manager,w,v);
                hwm_layout(v,true); hwm_wake();
            }
            continue;
        }
        double age=now-missed[slot].first;
        missed[slot].delay=age<HWM_ADOPT_PATIENCE ? fmin(missed[slot].delay*1.5,HWM_ADOPT_STEADY) : fmin(missed[slot].delay*2,60);
        missed[slot].next=now+missed[slot].delay;
        if(urgent) hwm_adopt_take_urgent(wid);
        /* The busy application this targets can hold an Accessibility query
         * for the full global timeout. Ask it off the event loop, which also
         * runs the frames, with a short timeout of its own. The slot keeps its
         * backoff: a window yabai then declines to manage is asked again
         * only at the backed-off pace, and the slot is reused once tracked. */
        if(__atomic_exchange_n(&hwm_adopt_in_flight,true,__ATOMIC_ACQ_REL)) break;
        ++hwm_adopt_asks;
        hwm_adopt_note_late(wid,now);
        bool patient=age<HWM_ADOPT_BUSY_PATIENCE;
        bool firefox=!strcasecmp(app->name,"Firefox");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            AXUIElementRef app=AXUIElementCreateApplication(pid);
            CFTypeRef windows=NULL;
            double ms=0;
            if(app) {
                AXUIElementSetMessagingTimeout(app,.25f);
                uint64_t began=read_os_timer();
                AXError result=AXUIElementCopyAttributeValue(app,kAXWindowsAttribute,&windows);
                if(firefox && result==kAXErrorAPIDisabled)
                    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(intptr_t)pid,HWM_FIREFOX_UNAVAILABLE);
                ms=(double)(read_os_timer()-began)*1000.0/(double)read_os_freq();
                CFRelease(app);
            }
            if(patient && ms>HWM_ADOPT_BUSY_MS && windows) { CFRelease(windows); windows=NULL; }
            if(windows && CFGetTypeID(windows)==CFArrayGetTypeID()) {
                for(CFIndex k=0;k<CFArrayGetCount(windows);++k) {
                    AXUIElementRef ref=CFArrayGetValueAtIndex(windows,k);
                    if(ax_window_id(ref)!=wid) continue;
                    event_loop_post(&g_event_loop,WINDOW_CREATED,(void *)CFRetain(ref),(int)wid);
                    break;
                }
            }
            if(windows) CFRelease(windows);
            __atomic_store_n(&hwm_adopt_in_flight,false,__ATOMIC_RELEASE);
        });
    }
}

extern CGRect SLSWindowIteratorGetBounds(CFTypeRef iterator);
extern float SLSWindowIteratorGetAlpha(CFTypeRef iterator);
/* The windows on the planes' desktops (one per display). WindowServer lists a
 * window there only while it is ordered in. */
enum { HWM_LISTED_MAX=1024 };
static uint32_t hwm_listed[HWM_LISTED_MAX]; static uint64_t hwm_listed_space[HWM_LISTED_MAX];
static int hwm_list_plane_windows(void)
{
    int listed_count=0;
    for(int p=0;p<(hwm_planes.count ? hwm_planes.count : 1);p++) {
        uint64_t sid=hwm_planes.count ? hwm_planes.plane[p].space : hwm_space;
        int n=0; uint32_t *list=space_window_list(sid,&n,false);
        for(int i=0;list && i<n && listed_count<HWM_LISTED_MAX;i++) { hwm_listed[listed_count]=list[i]; hwm_listed_space[listed_count++]=sid; }
    }
    return listed_count;
}
/* A tile that should be seen but has been left fully transparent: an alpha
 * record that never landed (a failed or dropped helper batch), or a fade
 * whose restore was lost. Nothing redraws a window at rest, so without this
 * it stayed invisible, an empty space where the window was, until something
 * happened to move it. Opening, closing and hidden-tab fades are left alone. */
static bool hwm_alpha_should_show(struct view *view,struct window *w,float alpha)
{
    if(!view || !w || alpha>.02f || w->strip_offscreen || w->strip_close_pending || w->strip_close_ghost ||
       w->strip_close_restore_at>0 || w->strip_ordered_out || hwm_workflow_tab_hidden(w) || window_check_flag(w,WINDOW_MINIMIZE) ||
       window_check_flag(w,WINDOW_FULLSCREEN) || w->application->is_hidden || CGRectIsNull(w->strip_last_frame)) return false;
    double scale=w->strip_last_plane_scale>0 ? w->strip_last_plane_scale : 1;
    CGRect shown=w->strip_last_frame; shown.size.width*=scale; shown.size.height*=scale;
    return hwm_window_alpha(w)>.05f && CGRectIntersectsRect(shown,hwm_display_surface(view));
}
/* At rest the sweep already has the displayed rectangle. Detect both
 * a missed reveal and a lost zoom transform without another server read.
 * A hidden window's last drawn frame belongs to an older camera. */
static double hwm_reveal_last;
static bool hwm_reveal_due(struct view *view,struct window *w,double now,CGRect shown)
{
    if(!view || !w || (!w->strip_offscreen && !hwm_plane_fit_active) || !w->strip_initialized || !hwm_view_live(view) || hwm_view_in_motion(view,now) ||
       w->strip_native_move_pending || w->strip_native_resize_pending || w->strip_close_pending || w->strip_close_ghost || w->strip_ordered_out ||
       hwm_workflow_tab_hidden(w) || window_check_flag(w,WINDOW_MINIMIZE) || window_check_flag(w,WINDOW_FULLSCREEN) ||
       w->strip_fullscreen_away || w->application->is_hidden || w->id==hwm_drag_window || w->id==hwm_edge_window ||
       now-w->strip_start<hwm_duration+.1) return false;
    double scale=hwm_plane_scale>0 ? hwm_plane_scale : 1;
    CGRect bounds=hwm_bounds(view);
    CGRect should=CGRectMake(bounds.origin.x+(w->strip_world_x-hwm_offset(view,now))*scale,
                             bounds.origin.y+(w->strip_world_y-hwm_plane_camera_y(now))*scale,
                             w->strip_width*scale,w->strip_height*scale);
    return hwm_projection_missing(should,shown,hwm_display_surface(view),w->strip_offscreen);
}
/* A window floated by default as it appeared is a main window after all
 * (WINDOW_ADMISSION_JOIN): what it had as a floating window is let go, and
 * it is placed like any new window. Seen floating for a while already, it
 * joins the plane where it is shown, as a window the engine missed does,
 * rather than flying off beside the focused window. */
static void horizontal_window_joins(struct window *window)
{
    if(!hwm_ready || !window) return;
    window->strip_float_homed=false; window->strip_float_animating=false;
    hwm_satellite_release(window);
    double now=hwm_now();
    if(window->strip_added>0 && now-window->strip_added>.25) hwm_adopt_note_late(window->id,now);
}
/* Windows floated by default as they appeared (admit_float) are looked at
 * again for their first WINDOW_ADMIT_FLOAT_MS: an application can keep a new
 * main window raised, on every Space, or attached for longer than admission
 * waits. Seen: Claude puts its window back on its Space after an update
 * relaunch. Only WindowServer is asked here; once nothing it knows keeps the
 * window off the plane, the application is asked (WINDOW_ADMIT), which
 * decides. A window it has made float on purpose is no longer looked at.
 * One whose application did not say what it was as it appeared
 * (admit_unread) is asked that again, one question at a time, for up to
 * WINDOW_ADMIT_UNREAD_MS: an application starting up can be busy for
 * seconds. Its WINDOW_ADMIT_FLOAT_MS start once it has answered. */
static void hwm_admit_floats_again(void)
{
    uint64_t now=read_os_timer(); double freq=(double)read_os_freq();
    table_for(struct window *w,g_window_manager.window, {
        if(!w->admit_float) continue;
        double waited=(double)(now-w->admit_since)*1000.0/freq;
        if(!w->admit_since || !window_check_flag(w,WINDOW_FLOAT) || waited>(w->admit_unread ? WINDOW_ADMIT_UNREAD_MS : WINDOW_ADMIT_FLOAT_MS)) {
            w->admit_float=false; continue;
        }
        if(w->admit_unread) {
            if(!w->admit_rereading) { w->admit_rereading=true; ax_window_reread(w->ref,w->id); }
            continue;
        }
        uint32_t parent=window_parent(w->id);
        if(parent) { if(!w->is_child) hwm_satellite_refresh_parent(w,parent); continue; }
        w->is_child=false;
        if(window_manager_float_was_premature(w)) ax_window_admit_after(w->ref,w->id,0);
    })
}
static bool horizontal_interacting(void)
{
    return hwm_ready && !hwm_paused && (hwm_plane_pointer_owned() || hwm_mouse_pan_active(hwm_now()) || hwm_camera_animating ||
        hwm_plane_gesture.active || hwm_pinch_raw_valid || hwm_plane_y_scrolling ||
        __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED) || event_loop_has_urgent_input());
}
static void horizontal_reconcile(void)
{
    __atomic_store_n(&hwm_reconcile_pending,false,__ATOMIC_RELEASE);
    /* Keep FIFO event ordering, but let already queued input reach the head
     * before the expensive sweep. Continuous input cannot postpone it forever. */
    static double reconcile_deferred_since;
    if(hwm_budget_defer(hwm_now(),&reconcile_deferred_since,event_loop_has_urgent_input(),.25)) return;
    if(hwm_ready && !hwm_suspended) {
        double time=hwm_now();
        hwm_helper_tick(time);
        // Give continuous input priority without starving preference or notification changes.
        static double background_deferred;
        if(!hwm_budget_defer(time,&background_deferred,horizontal_interacting(),.75)) {
            hwm_config_poll(); hwm_attention_poll(time); hwm_underlap_rest(time);
        }
    }
    if(!hwm_ready || hwm_suspended || hwm_paused || hwm_overview_active || mission_control_is_active()) return;
    // A switch of plane that waited for the live one to come to rest.
    hwm_planes_follow_cursor(false);
    double now=hwm_now();
    static double last_sweep,last_adopt;
    // This sweep asks WindowServer about every window. It waits while frames
    // are being drawn: the round trips come out of the same thread's time, and
    // WindowServer reports ordering changes as they happen in any case.
    if(now-hwm_drawn_time<.2) {
        /* Except for windows the engine missed: one listing a second. They
         * are what stays pinned to the screen while the plane pans, so a pan
         * (or anything else animating) must not put them off until it ends. */
        if(now-last_adopt>=1 && !hwm_drag_window && !hwm_plane_pointer_owned()) {
            last_adopt=now;
            hwm_adopt_missed_windows(now,hwm_listed,hwm_list_plane_windows(),true);
        }
        return;
    }
    // Promptly for a second after anything moved, which is when a correction
    // can be needed; twice a second while the desktop is at rest.
    if(now-hwm_drawn_time>1 && now-last_sweep<.5) return;
    last_sweep=last_adopt=now;
    horizontal_event_settle(); // Everything drawn has landed before WindowServer is asked.
    hwm_plane_border_check_space(true);
    hwm_fullscreen_sweep();
    if(hwm_planes_switchable(false)) hwm_reconnect_retry();
    table_for(struct window *w,g_window_manager.window, {
        if(!w->strip_owner && hwm_satellite_valid(w)) hwm_satellite_adopt(w);
    })
    hwm_admit_floats_again();
    /* Those listed need not be asked again below, one window and two round
     * trips at a time. */
    uint32_t *listed=hwm_listed; uint64_t *listed_space=hwm_listed_space;
    int listed_count=hwm_list_plane_windows();
    hwm_adopt_missed_windows(now,listed,listed_count,false);
    if(hwm_borders_external) hwm_visibility_prepare(hwm_view(),now);
    /* Settled tiles whose native frame is compared below. Their bounds come
     * from one WindowServer query rather than a round trip per window, which
     * was half of this sweep's cost twice a second at rest. */
    enum { HWM_SWEEP_MAX=256 };
    uint32_t sweep[HWM_SWEEP_MAX]; int swept=0;
    // Retained Cocoa windows can close without an AX destruction notification.
    // WindowServer ordering catches that case without polling Accessibility.
    table_for(struct window *w,g_window_manager.window, {
        if(w->strip_close_ghost && !w->strip_close_pending && now-w->strip_ghost_time>1.0) {
            // The application kept the window (a save prompt, say): give it its place back.
            w->strip_close_ghost=false;
            struct view *home=window_manager_find_managed_window(&g_window_manager,w);
            if(home && home->layout==VIEW_STRIP) hwm_layout(home,true);
        }
        int at=-1;
        for(int k=0;k<listed_count && at<0;k++) if(listed[k]==w->id) at=k;
        if(w->application && (!w->ref || w->application->firefox_ax_unavailable)) {
            struct application *app=w->application;
            if(!w->ref && at<0) {
                int cid=0; pid_t pid=0;
                if(SLSGetWindowOwner(g_connection,w->id,&cid)!=kCGErrorSuccess ||
                   SLSConnectionGetPID(cid,&pid)!=kCGErrorSuccess || pid!=app->pid) {
                    if(__sync_bool_compare_and_swap(&w->id_ptr,&w->id,NULL))
                        event_loop_post(&g_event_loop,WINDOW_DESTROYED,w,0);
                    continue;
                }
                if(!w->strip_ordered_out) horizontal_ordered_as(w,false);
            }
            if(now>=app->firefox_next_probe) {
                app->firefox_next_probe=now+3;
                pid_t pid=app->pid;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ firefox_discovery_scan(pid); });
            }
        }
        if(w->strip_initialized || w->strip_ordered_out) {
            // A later complete listing supersedes an outstanding older query.
            if(at>=0) for(struct hwm_order_query *q=hwm_order_queries;q;q=q->next)
                if(q->wid==w->id && q->identity==w->ref) q->superseded=true;
            // Listed, it is ordered in: only a window coming back has anything to do.
            if(at<0) {
                /* A periodic sweep is not a new ordering notification. Do
                 * not invalidate an in-flight query every sweep. */
                bool pending=false;
                for(struct hwm_order_query *q=hwm_order_queries;q;q=q->next)
                    if(q->wid==w->id && q->identity==w->ref) { pending=true; break; }
                if(!pending) horizontal_ordered(w->id);
            }
            else if(w->strip_ordered_out && !window_check_flag(w,WINDOW_FULLSCREEN)) horizontal_ordered_as(w,true);
        }
        struct view *view=window_manager_find_managed_window(&g_window_manager,w);
        /* A tile on a plane's desktop that no plane holds (it came back from
         * native fullscreen unseen, or its display's desktop went) returns to
         * that plane; one macOS gave to another display's desktop goes back. */
        if(at>=0 && !view && w->strip_initialized) { hwm_planes_readopt(w,listed_space[at]); view=window_manager_find_managed_window(&g_window_manager,w); }
        else if(at>=0 && view && view->layout==VIEW_STRIP) hwm_planes_pin(w,view,listed_space[at]);
        if(w->strip_offscreen && (!view || view->layout!=VIEW_STRIP) && !w->strip_float_homed)
            hwm_visibility_set(w,false,CGRectNull);
        /* Off the plane but still drawn through a plane transform (floated by
         * a rule or a workflow): it is shown where the plane last put it, out
         * of reach. Only satellites, which follow an owner, keep theirs; a
         * hidden or minimized window keeps its own until it returns. */
        if(!view && w->strip_plane_scaled && !w->strip_owner && w->is_root && !w->strip_ordered_out &&
           !w->application->is_hidden && !window_check_flag(w,WINDOW_MINIMIZE) && !window_check_flag(w,WINDOW_FULLSCREEN) &&
           !w->strip_fullscreen_away && !w->strip_float_animating && !w->strip_close_pending && !w->strip_close_ghost &&
           w->id!=hwm_drag_window && g_mouse_state.window!=w)
            (void)hwm_plane_reset_transform(w);
        if(view && view->layout==VIEW_STRIP && w->strip_initialized &&
           !w->strip_ordered_out && !hwm_workflow_tab_hidden(w) && w->id!=hwm_drag_window && g_mouse_state.window!=w &&
           !hwm_view_in_motion(view,now) && !w->strip_size_pending &&
           now-w->strip_start>hwm_duration+.1 && !CGRectIsNull(w->strip_last_frame)) {
            if(swept<HWM_SWEEP_MAX) sweep[swept++]=w->id;
        }
    })
    if(!swept) return;
    CFNumberRef numbers[HWM_SWEEP_MAX];
    for(int i=0;i<swept;i++) numbers[i]=CFNumberCreate(NULL,kCFNumberSInt32Type,&sweep[i]);
    CFArrayRef ids=CFArrayCreate(NULL,(const void **)numbers,swept,&kCFTypeArrayCallBacks);
    for(int i=0;i<swept;i++) CFRelease(numbers[i]);
    CFTypeRef query=ids ? SLSWindowQueryWindows(g_connection,ids,swept) : NULL;
    CFTypeRef iterator=query ? SLSWindowQueryResultCopyWindows(query) : NULL;
    while(iterator && SLSWindowIteratorAdvance(iterator)) {
        struct window *w=window_manager_find_window(&g_window_manager,SLSWindowIteratorGetWindowID(iterator));
        if(!w) continue;
        struct view *home=window_manager_find_managed_window(&g_window_manager,w);
        if(home && home->layout==VIEW_STRIP) {
            /* Transparent where it should show, on two sweeps in a row (so no
             * fade in progress is cut short): give it its opacity back. */
            if(hwm_alpha_should_show(home,w,SLSWindowIteratorGetAlpha(iterator))) {
                if(!(w->strip_alpha_suspect_at>0)) w->strip_alpha_suspect_at=now;
                else if(now-w->strip_alpha_suspect_at>=.4) {
                    w->strip_alpha_suspect_at=0;
                    if(scripting_addition_set_opacity(w->id,hwm_window_alpha(w),.12f)) {
                        ++hwm_alpha_repairs;
                        debug("tana2d: %d was transparent on screen; opacity restored\n",w->id);
                    }
                }
            } else w->strip_alpha_suspect_at=0;
            /* Two consecutive misses filter out late presentation. Repair
             * all affected tiles on one wake, then throttle further retries. */
            if(hwm_reveal_due(home,w,now,SLSWindowIteratorGetScreenRect(iterator))) {
                if(!(w->strip_reveal_suspect_at>0)) w->strip_reveal_suspect_at=now;
                else if(now-w->strip_reveal_suspect_at>=.1 && (now==hwm_reveal_last || now-hwm_reveal_last>=2)) {
                    w->strip_reveal_suspect_at=0; hwm_reveal_last=now;
                    w->strip_transform_dirty=true; ++hwm_reveal_repairs; hwm_wake();
                    debug("tana2d: %d was missing on screen; restoring presentation\n",w->id);
                }
            } else w->strip_reveal_suspect_at=0;
        }
        // AppKit can constrain an off-screen window after our final move.
        // A delayed notification may have been suppressed during animation;
        // compare settled WindowServer positions instead of trusting the cache.
        // These are the native bounds SLSGetWindowBounds reports, presentation
        // bounds notwithstanding.
        CGRect actual=SLSWindowIteratorGetBounds(iterator);
        if(!(actual.size.width>0) || !(actual.size.height>0)) continue;
        bool resized=actual.size.width>=100 && actual.size.height>=100 &&
            (fabs(actual.size.width-w->strip_width)>.5 || fabs(actual.size.height-w->strip_height)>.5);
        // Attached to a parent since it was first seen: it is a child window.
        uint32_t parent=SLSWindowIteratorGetParentID(iterator);
        if(parent && !w->is_child) { hwm_satellite_refresh_parent(w,parent); continue; }
        // A fullscreen frame is never the tile's new size.
        if((resized || hwm_frame_covers_display(actual)) && hwm_fullscreen_began(w,window_manager_find_managed_window(&g_window_manager,w))) continue;
        // Until a saved offscreen size has been placed, the native frame
        // can still be the application's pre-manager size.
        if(resized && w->strip_offscreen && hwm_zoom_size_restoring(w->id)) continue;
        if(resized || fabs(actual.origin.x-w->frame.origin.x)>.5 || fabs(actual.origin.y-w->frame.origin.y)>.5) {
            // Apps do not always emit AX resize notifications. Reconcile
            // the final native size as well as its independent anchor.
            w->frame=actual; w->strip_native_resize_pending|=resized;
            w->strip_transform_dirty=true;
            hwm_wake();
        }
    }
    if(iterator) CFRelease(iterator);
    if(query) CFRelease(query);
    if(ids) CFRelease(ids);
}

/* Tana2D named the window when it asked for an activation, so the report that
 * the application came forward need not ask the application which window it
 * focused. That question is a blocking Accessibility round trip to an
 * application busy activating, on the thread drawing the settle animation.
 * The application's own focus notification still follows and corrects this
 * should it have chosen otherwise. */
static uint32_t horizontal_expected_focus(struct application *application)
{
    if(!hwm_ready || !hwm_requested_focus || hwm_now()-hwm_requested_focus_time>.5) return 0;
    struct window *window=window_manager_find_window(&g_window_manager,hwm_requested_focus);
    return window && window->application==application && !window_check_flag(window,WINDOW_MINIMIZE) ? window->id : 0;
}

static void horizontal_focus_requested(uint32_t wid)
{
    hwm_requested_focus=wid; hwm_requested_focus_time=hwm_now();
    struct window *window=window_manager_find_window(&g_window_manager,wid);
    if(window) horizontal_focused(window,window_manager_find_managed_window(&g_window_manager,window));
}

static void horizontal_focus_transition(struct window *previous,struct window *next)
{
    if(!hwm_ready || previous==next) return;
    // The old window may already be gone. The new one still needs a border.
    // While paused, remember the focus for resume without waking the clock.
    if(!hwm_paused) hwm_feedback_focus(previous,next);
    else if(next) hwm_feedback_focus_id=next->id;
    if(!previous) return;
    if(next) {
        hwm_focus_history_note(next->id);
        hwm_alpha_focus=next->id; if(hwm_inactive_alpha<1 && !hwm_paused) hwm_alpha_sync(false);
        hwm_attention_seen(next);
        if(hwm_ipc_count) hwm_ipc_send(@{@"event":@"focus",@"id":@(next->id),@"pid":@(next->application->pid),
            @"app":next->application->name ? @(next->application->name) : @"",@"strip":@(hwm_shelf_of(next)+1)});
    }
    hwm_previous_focus=previous->id; hwm_previous_focus_time=hwm_now();
    /* Focus leaving a window can mean it closed without saying so. Not when
     * Tana2D moved focus itself (hover, navigation): the pointer has only
     * left it. That check is a WindowServer round trip on every hover
     * handoff; the housekeeping sweep still looks at every window. */
    bool requested=next && next->id==hwm_requested_focus && hwm_now()-hwm_requested_focus_time<.5;
    if(!requested) horizontal_ordered(previous->id);
}

#include "plane_find.m"
#include "plane_navigation.m"
#include "strip_config_runtime.m"
