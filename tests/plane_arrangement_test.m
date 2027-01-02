#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
#include <stdint.h>
#include "../src/plane_geometry.h"
#define HWM_SHELVES 9
static bool hwm_camera_animating, pointer_owned;
static HWMPlaneCamera hwm_camera_target;
static _Atomic uint64_t hwm_close_input;
static bool hwm_plane_pointer_owned(void) { return pointer_owned; }
struct window {
    uint32_t id;
    bool strip_close_ghost, strip_full_width, strip_placed;
    uint64_t strip_column;
    int shelf;
    double strip_width, strip_height, strip_weight, strip_world_x, strip_world_y;
    NSString *app;
};
struct window_node {
    int window_count;
    uint32_t window_list[1];
    struct window_node *next;
};
struct view {
    struct window_node *root;
    uint64_t sid;
    double strip_target_offset;
};
static struct view view1, view2, *current = &view1;
static struct window windows[4];
static struct window_node nodes[4];
static int count;
static int g_window_manager;
static double hwm_plane_y_target, hwm_plane_scale = 1, hwm_shelf_offsets[HWM_SHELVES], clock_value;
static int hwm_shelf, undos, layouts, cameras;
static bool hwm_state_pending;
static _Atomic uint32_t hwm_live_display = 1;
static struct view *hwm_view(void) { return current; }
static CGRect hwm_bounds(struct view *v)
{
    (void)v;
    return CGRectMake(0, 0, 1000, 800);
}
static struct window_node *window_node_find_first_leaf(struct window_node *n) { return n; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { return n->next; }
static struct window *window_manager_find_window(int *m, uint32_t id)
{
    (void)m;
    for (int i = 0; i < count; i++)
        if (windows[i].id == id)
            return &windows[i];
    return NULL;
}
static struct window_node *view_find_window_node(struct view *v, uint32_t id)
{
    for (struct window_node *n = v->root; n; n = n->next)
        if (n->window_list[0] == id)
            return n;
    return NULL;
}
static void window_node_swap_window_list(struct window_node *a, struct window_node *b)
{
    uint32_t id = a->window_list[0];
    a->window_list[0] = b->window_list[0];
    b->window_list[0] = id;
}
static int hwm_shelf_of(struct window *w) { return w->shelf; }
static int hwm_shelf_last(struct view *v)
{
    (void)v;
    int n = 0;
    for (int i = 0; i < count; i++)
        if (windows[i].shelf > n)
            n = windows[i].shelf;
    return n;
}
static uint64_t hwm_column_of(struct window *w) { return w->strip_column; }
static uint64_t hwm_workflow_column(struct window *w) { return w->strip_column; }
static uint64_t tab_column;
static int tab_changes;
static void *hwm_workflow_tab(uint64_t c) { return tab_column && c == tab_column ? &tab_column : NULL; }
static void hwm_reconnect_forget(uint32_t wid) { (void)wid; }
static uint32_t hwm_workflow_identity(struct window *w) { return w->id; }
static void hwm_workflow_set_tab(uint64_t c, uint32_t id)
{
    (void)id;
    tab_column = c;
    tab_changes++;
}
static void hwm_shelf_assign(struct view *v, struct window *w, int shelf, double now)
{
    (void)v;
    (void)now;
    w->shelf = shelf;
}
static double hwm_now(void) { return clock_value; }
static void hwm_layout(struct view *v, bool a)
{
    (void)v;
    (void)a;
    layouts++;
}
static void hwm_scroll(struct view *v, double x, bool a)
{
    (void)a;
    v->strip_target_offset = x;
    cameras++;
}
static void hwm_plane_transition_to(struct view *v, double x, double y, double scale, bool a)
{
    (void)a;
    v->strip_target_offset = x;
    hwm_plane_y_target = y;
    hwm_plane_scale = scale;
    cameras++;
}
static void hwm_undo_capture(void) { undos++; }
static int launches;
static bool can_launch = true;
static bool hwm_bundle_safe(NSString *s)
{
    (void)s;
    return can_launch;
}
static void hwm_spawn(NSString *s)
{
    (void)s;
    launches++;
}
static void hwm_hud(NSString *s) { (void)s; }
static NSString *test_dir;
static NSString *hwm_state_path(void) { return [test_dir stringByAppendingPathComponent:@"state.json"]; }
static NSString *hwm_bundle(struct window *w) { return w->app; }
#include "../src/tana_config.m"
#include "../src/plane_arrangement.m"
static void add(NSString *app, double x, double y)
{
    int i = count++;
    windows[i] = (struct window){.id = (uint32_t)(i + 1),
                                 .strip_column = (uint32_t)(i + 1),
                                 .strip_width = 300,
                                 .strip_height = 200,
                                 .strip_weight = 1,
                                 .strip_world_x = x,
                                 .strip_world_y = y,
                                 .app = app};
    nodes[i] = (struct window_node){.window_count = 1, .window_list = {(uint32_t)(i + 1)}};
    if (i)
        nodes[i - 1].next = &nodes[i];
    else
        view1.root = &nodes[i];
}
int main(void)
{
    @autoreleasepool {
        test_dir = [[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]] retain];
        view1.sid = 10;
        view2.sid = 11;
        add(@"com.example.a", -200, 500);
        add(@"com.example.b", 800, -300);
        view1.strip_target_offset = 32;
        hwm_plane_y_target = -50;
        // A snapshot during a zoom needs the destination scale as well as
        // its final x and y, rather than the scale of an intermediate frame.
        hwm_camera_animating = true;
        hwm_camera_target = (HWMPlaneCamera){32, -50, .75};
        hwm_plane_scale = .95;
        assert(hwm_arrangement_save(@"test"));
        hwm_camera_animating = false;
        windows[0].strip_world_x = 42;
        windows[1].strip_world_y = 42;
        view1.strip_target_offset = 0;
        hwm_plane_y_target = 0;
        hwm_plane_scale = 1;
        assert(hwm_arrangement_load(@"test"));
        assert(windows[0].strip_world_x == -200 && windows[1].strip_world_y == -300);
        assert(view1.strip_target_offset == 32 && hwm_plane_y_target == -50 && hwm_plane_scale == .75);
        int before = undos, cam = cameras, launches_at_invalid = launches;
        NSData *bad = [@"{\"version\":2,\"strips\":[]}" dataUsingEncoding:NSUTF8StringEncoding];
        [bad writeToFile:[[hwm_arrangement_directory() stringByAppendingPathComponent:@"bad"]
                             stringByAppendingPathExtension:@"json"]
              atomically:YES];
        assert(!hwm_arrangement_load(@"bad") && undos == before && cameras == cam &&
               launches == launches_at_invalid);
        pointer_owned=true;
        assert(!hwm_arrangement_load(@"test") && cameras==cam && undos==before);
        pointer_owned=false;
        count = 1;
        nodes[0].next = NULL;
        windows[0].strip_world_x = 5;
        assert(hwm_arrangement_load(@"test"));
        assert(hwm_arrangement_pending);
        windows[0].strip_world_x = 777;
        view1.strip_target_offset = 999;
        cam = cameras;
        add(@"com.example.unrelated", 3, 4);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(!windows[1].strip_placed && windows[0].strip_world_x == 777 && cameras == cam);
        add(@"com.example.b", 9, 9);
        hwm_arrangement_window_opened(&view2, &windows[2]);
        assert(!windows[2].strip_placed && hwm_arrangement_pending);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(windows[2].strip_placed && windows[0].strip_world_x == 777 && windows[2].strip_world_y == -300 &&
               cameras == cam && !hwm_arrangement_pending);
        count = 1;
        nodes[0].next = NULL;
        assert(hwm_arrangement_load(@"test"));
        current = &view2;
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(!hwm_arrangement_pending);
        current = &view1;
        NSDictionary *v1 = @{
            @"version" : @1,
            @"strips" : @[
                @{@"columns" : @[
                    @{@"windows" : @[ @{@"app" : @"com.example.a"} ]}
                ]}
            ]
        };
        assert(hwm_arrangement_valid(v1));
        NSDictionary *invalid = @{
            @"version" : @2,
            @"camera" : @{@"x" : @0, @"y" : @0, @"scale" : @1},
            @"strips" : @[ @{
                @"columns" : @[ @{
                    @"width" : @1,
                    @"windows" : @[ @{
                        @"app" : @"com.example.a",
                        @"weight" : @1,
                        @"x" : @0,
                        @"y" : @0,
                        @"width" : @159,
                        @"height" : @200
                    } ]
                } ]
            } ]
        };
        assert(!hwm_arrangement_valid(invalid));
        NSData *legacy = [NSJSONSerialization dataWithJSONObject:v1 options:0 error:NULL];
        [legacy writeToFile:[[hwm_arrangement_directory() stringByAppendingPathComponent:@"legacy"]
                                stringByAppendingPathExtension:@"json"]
                 atomically:YES];
        assert(hwm_arrangement_load(@"legacy"));
        assert(view1.strip_target_offset == 0 && windows[0].strip_width == 500);
        NSDictionary *foreign = @{
            @"version" : @1,
            @"strips" : @[
                @{@"columns" : @[
                    @{@"windows" : @[ @{@"app" : @"unmatched"} ]}
                ]}
            ]
        };
        NSData *foreign_data = [NSJSONSerialization dataWithJSONObject:foreign options:0 error:NULL];
        [foreign_data writeToFile:[[hwm_arrangement_directory() stringByAppendingPathComponent:@"foreign"]
                                      stringByAppendingPathExtension:@"json"]
                       atomically:YES];
        before = undos;
        cam = cameras;
        assert(hwm_arrangement_load(@"foreign") && undos == before && cameras == cam && hwm_arrangement_pending);
        assert(hwm_arrangement_load(@"test"));
        atomic_store(&hwm_live_display, 2);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(!hwm_arrangement_pending);
        atomic_store(&hwm_live_display, 1);
        assert(hwm_arrangement_load(@"test"));
        clock_value += 31;
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(!hwm_arrangement_pending);
        assert(hwm_arrangement_load(@"test") && hwm_arrangement_pending);
        hwm_arrangement_cancel(&view2);
        assert(hwm_arrangement_pending);
        hwm_arrangement_cancel(current);
        assert(!hwm_arrangement_pending && !hwm_arrangement_missing);
        add(@"com.example.b", 159, 257);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(windows[count - 1].strip_world_y == 257);
        count = 0;
        view1.root = NULL;
        before = undos;
        cam = cameras;
        int launched_before = launches;
        assert(hwm_arrangement_load(@"test"));
        assert(undos == before && cameras == cam && hwm_arrangement_pending && launches == launched_before + 2);
        can_launch = false;
        launched_before = launches;
        assert(hwm_arrangement_load(@"test"));
        assert(launches == launched_before && undos == before && cameras == cam && hwm_arrangement_pending);
        atomic_fetch_add(&hwm_close_input, 1);
        add(@"com.example.a", 5, 6);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(undos == before + 1 && cameras == cam && windows[0].strip_world_x == -200);
        add(@"com.example.b", 5, 6);
        hwm_arrangement_window_opened(current, &windows[count - 1]);
        assert(undos == before + 1 && cameras == cam && windows[1].strip_world_y == -300 &&
               !hwm_arrangement_pending);
        // No original matches. Reveal the saved camera once when the
        // first match appears, unless the user has navigated in the meantime.
        for (int scenario = 0; scenario < 3; ++scenario) {
            count = 0; view1.root = NULL; view1.strip_target_offset = 5000;
            cam = cameras; before = undos;
            assert(hwm_arrangement_load(@"test"));
            assert(undos == before && cameras == cam);
            if (scenario == 1) view1.strip_target_offset = 2100;
            pointer_owned = scenario == 2;
            add(@"com.example.a", 5, 6);
            hwm_arrangement_window_opened(current, &windows[0]);
            assert(undos == before + 1 && windows[0].strip_world_x == -200);
            assert(cameras == cam + (scenario == 0));
            if (!scenario) assert(view1.strip_target_offset == 32 && hwm_plane_y_target == -50 && hwm_plane_scale == .75);
            pointer_owned = false;
            view1.strip_target_offset = -42;
            add(@"com.example.b", 5, 6);
            hwm_arrangement_window_opened(current, &windows[1]);
            assert(view1.strip_target_offset == -42 && cameras == cam + (scenario == 0));
            assert(!hwm_arrangement_pending && undos == before + 1);
        }
        count = 2;
        nodes[0].next = &nodes[1];
        windows[1].app = @"com.example.unmatched";
        windows[1].strip_column = windows[0].strip_column = 1;
        tab_column = 1;
        int changes = tab_changes;
        double untouched = windows[1].strip_world_x;
        assert(hwm_arrangement_load(@"test"));
        assert(tab_column == 1 && tab_changes == changes && windows[1].strip_column == 1 &&
               windows[1].strip_world_x == untouched);
        [[NSFileManager defaultManager] removeItemAtPath:test_dir error:NULL];
        [test_dir release];
        printf("plane arrangement tests passed\n");
    }
    return 0;
}
