#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_displays.h"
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
    CGSize strip_display_preferred,strip_display_fitted;
    double strip_min_width;
    bool strip_native_resize_pending,resizable;
};
struct view { int layout; uint64_t sid; };
static int g_window_manager,g_space_manager,g_connection;
static double hwm_duration=1;
static bool hwm_state_pending,transfer_ok;
static NSMutableSet *hwm_zoom_restore_sizes;
static bool window_can_resize(struct window *w) { return w->resizable; }
static HWMPlaneRect hwm_planes_rect(CGRect r) { return (HWMPlaneRect){r.origin.x,r.origin.y,r.size.width,r.size.height}; }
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
static CGRect area;
static CGRect hwm_bounds(struct view *v) { (void)v;return area; }
static int SLSGetWindowBounds(int c,uint32_t id,CGRect *r) { (void)c;(void)id;*r=CGRectMake(0,0,400,300);return 0; }
static struct view destination={VIEW_STRIP,2};
static struct view *space_manager_tile_window_on_space(int *m,struct window *w,uint64_t sid) { (void)m;(void)w;return sid==2 ? &destination : &source; }
static void window_manager_add_managed_window(int *m,struct window *w,struct view *v) { (void)m;(void)w;added++;managed=v; }
static void hwm_wake(void) { }
#include "../src/plane_displays.m"
int main(void) { @autoreleasepool {
    area=CGRectMake(1722,45,1896,1023);
    struct window w={.id=9,.strip_width=855,.strip_height=1050,.strip_world_x=17,.strip_world_y=19,.strip_placed=true,
                     .strip_last_frame=CGRectMake(1950,300,855,1050),.strip_native_resize_pending=true,.resizable=true};
    struct window before=w;
    CGPoint drop=CGPointMake(2000,315);
    assert(!hwm_planes_place_at(&w,&destination,(HWMPlanePoint){0},&drop));
    assert(transfers==1 && managed==&source && !untiled && !removed && !added && !hwm_state_pending);
    assert(!memcmp(&w,&before,sizeof(w)) && actual_space==1 && !hwm_zoom_restore_sizes.count);
    transfer_ok=true;
    assert(hwm_planes_place_at(&w,&destination,(HWMPlanePoint){0},&drop));
    assert(transfers==2 && managed==&destination && untiled==1 && removed==1 && added==1);
    assert(actual_space==2 && w.strip_world_x==228 && w.strip_world_y==0 && hwm_state_pending);
    assert(w.strip_width==855 && w.strip_height==1023 && w.strip_from_height==1023);
    assert(CGRectEqualToRect(w.strip_last_frame,CGRectMake(1950,45,855,1023)));
    assert(!w.strip_native_resize_pending && [hwm_zoom_restore_sizes containsObject:@9]);
    [hwm_zoom_restore_sizes removeAllObjects];
    // Restart on the short display, then move back to the laptop.
    hwm_display_read_preference(&w,@{@"preferred_height":@1050,@"preferred_width":@"bad"});
    hwm_display_fit_window(&w,area);
    assert(!hwm_zoom_restore_sizes.count && hwm_display_preferred_size(&w).height==1050);
    area=CGRectMake(12,50,1686,1050);
    assert(hwm_planes_place(&w,&source,(HWMPlanePoint){-3000,70}));
    assert(w.strip_world_x==-3000 && w.strip_world_y==70 && w.strip_height==1050 && w.strip_width==855);
    assert([hwm_zoom_restore_sizes containsObject:@9]);
    // A portrait display constrains only width. Preserve the user's new height.
    w.strip_width=1560;
    area=CGRectMake(-900,-150,880,1560);
    assert(hwm_planes_place(&w,&destination,(HWMPlanePoint){0}));
    assert(w.strip_width==880 && w.strip_height==1050);
    w.strip_height=720;
    area=CGRectMake(0,0,1200,900);
    assert(hwm_planes_place(&w,&source,(HWMPlanePoint){0}));
    assert(w.strip_width==1200 && w.strip_height==720 && hwm_display_preferred_size(&w).width==1560);
    w.strip_width=1030; // manual resize supersedes the original width
    area=CGRectMake(0,0,1686,1050);
    assert(hwm_planes_place(&w,&destination,(HWMPlanePoint){0}));
    assert(w.strip_width==1030 && w.strip_height==720);
    [hwm_zoom_restore_sizes removeAllObjects];
    w.resizable=false;
    area=CGRectMake(0,0,900,600);
    assert(hwm_planes_place_at(&w,&source,(HWMPlanePoint){0},&drop));
    assert(w.strip_width==1030 && w.strip_height==720 && w.strip_world_x==0 && w.strip_world_y==0);
    w.resizable=true;
    hwm_display_fit_window(&w,CGRectMake(0,0,100,100));
    assert(w.strip_width==1030 && w.strip_height==720 && !hwm_zoom_restore_sizes.count);
    w.strip_min_width=950;
    hwm_display_fit_window(&w,area);
    assert(w.strip_width==950 && w.strip_height==600);
    [hwm_zoom_restore_sizes release];
    puts("plane transfer, display fit and restore: ok");
} }
