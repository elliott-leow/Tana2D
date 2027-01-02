#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_geometry.h"
#define VIEW_STRIP 1
#define HWM_PLANES_PLACE_TEST 1
struct application { int unused; };
struct window {
    uint32_t id; CGRect frame,strip_last_frame;
    double strip_width,strip_height,strip_world_x,strip_world_y,strip_from_x,strip_from_y;
    double strip_from_width,strip_from_height,strip_vel_x,strip_vel_y,strip_vel_width,strip_vel_height,strip_start;
    double strip_last_offset,strip_last_camera_y,strip_last_plane_scale,strip_last_shift;
    bool strip_initialized,strip_placed,strip_full_width,strip_transform_dirty,strip_native_move_pending,strip_native_move_confirmed,strip_size_pending,strip_plane_carried;
    int strip_shelf; uint32_t strip_column,strip_plane_display;
};
struct view { int layout; uint64_t sid; };
static int g_window_manager,g_space_manager,g_connection;
static double hwm_duration=1;
static bool hwm_state_pending,transfer_ok;
static unsigned untiled,removed,added,transfers;
static struct view source={VIEW_STRIP,1}, *managed=&source;
static uint64_t actual_space=1;
static uint64_t window_space(uint32_t id) { (void)id; return actual_space; }
static bool scripting_addition_move_window_to_space(uint64_t sid,uint32_t id) { (void)id; transfers++; if(transfer_ok) actual_space=sid; return transfer_ok; }
static uint32_t hwm_planes_display_of(uint64_t sid) { return (uint32_t)sid; }
#define warn(...) ((void)0)
static struct view *window_manager_find_managed_window(int *m,struct window *w) { (void)m;(void)w;return managed; }
static void space_manager_untile_window(struct view *v,struct window *w) { (void)v;(void)w;untiled++; }
static void window_manager_remove_managed_window(int *m,uint32_t id) { (void)m;(void)id;removed++; managed=NULL; }
static double hwm_now(void) { return 10; }
static HWMPlaneCamera hwm_view_camera(struct view *v,double now) { (void)v;(void)now;return (HWMPlaneCamera){0,0,1}; }
static CGRect hwm_bounds(struct view *v) { (void)v;return CGRectMake(0,0,1000,800); }
static int SLSGetWindowBounds(int c,uint32_t id,CGRect *r) { (void)c;(void)id;*r=CGRectMake(0,0,400,300);return 0; }
static struct view destination={VIEW_STRIP,2};
static struct view *space_manager_tile_window_on_space(int *m,struct window *w,uint64_t sid) { (void)m;(void)w;assert(sid==2); return &destination; }
static void window_manager_add_managed_window(int *m,struct window *w,struct view *v) { (void)m;(void)w;added++;managed=v; }
static void hwm_wake(void) { }
#include "../src/plane_displays.m"
int main(void) {
    struct window w={.id=9,.strip_width=400,.strip_height=300,.strip_world_x=17,.strip_world_y=19,.strip_placed=true};
    struct window before=w;
    assert(!hwm_planes_place(&w,&destination,(HWMPlanePoint){60,70}));
    assert(transfers==1 && managed==&source && !untiled && !removed && !added && !hwm_state_pending);
    assert(!memcmp(&w,&before,sizeof(w)) && actual_space==1);
    transfer_ok=true;
    assert(hwm_planes_place(&w,&destination,(HWMPlanePoint){60,70}));
    assert(transfers==2 && managed==&destination && untiled==1 && removed==1 && added==1);
    assert(actual_space==2 && w.strip_world_x==60 && w.strip_world_y==70 && hwm_state_pending);
    puts("plane transfer failure preserves placement; successful transfer moves once");
}
