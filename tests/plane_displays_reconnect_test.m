#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_displays.h"
#define HWM_PLANES_RECONNECT_TEST 1
#define VIEW_STRIP 1
#define WINDOW_FULLSCREEN 1
struct application { pid_t pid; };
struct window { uint32_t id; struct application *application; bool strip_fullscreen_away,strip_full_width; double strip_world_x,strip_world_y,strip_width,strip_height; uint64_t strip_column; int strip_shelf; };
struct window_node { int window_count; uint32_t window_list[2]; };
struct view { int layout; uint64_t sid; struct window_node *root; };
static struct application app={42};
static struct window windows[2];
static struct window_node node={.window_count=2,.window_list={1,2}};
static struct view fallback={VIEW_STRIP,1,NULL},dest={VIEW_STRIP,2,&node},*owners[2];
static uint64_t spaces[2],hwm_space=2;
static HWMDisplayPlanes hwm_planes;
static HWMDisplayNow current;
static struct { int view; } g_space_manager;
static int g_window_manager,loads,attempts[2];
static bool fail_first,missing_dest;
static uint32_t waiting_id;
static double hwm_rehome_due;
static double now_clock=10;
static double hwm_now(void) { return now_clock; }
static void hwm_rehome_retry(double now) { (void)now; }
static bool hwm_rehome_waiting(uint32_t id) { return id && id==waiting_id; }
static void hwm_reconnect_arm(void) {}
static int hwm_planes_for_display_uuid(NSString *uuid) { return [uuid isEqualToString:@"monitor"] ? 0 : -1; }
static struct view *space_manager_find_view(void *m,uint64_t sid) { (void)m; return sid==2 && !missing_dest ? &dest : NULL; }
static struct view *mock_table_find(void *table,uint64_t *sid) { (void)table; return *sid==2 ? &dest : NULL; }
#define table_find(table,key) mock_table_find((table),(key))
static struct window_node *window_node_find_first_leaf(struct window_node *root) { return root; }
static struct window_node *window_node_find_next_leaf(struct window_node *n) { (void)n; return NULL; }
static struct window *window_manager_find_window(int *m,uint32_t id) { (void)m; return id>=1 && id<=2 ? &windows[id-1] : NULL; }
static bool window_check_flag(struct window *w,int flag) { (void)w;(void)flag; return false; }
static bool window_manager_should_manage_window(struct window *w) { (void)w; return true; }
static struct view *window_manager_find_managed_window(int *m,struct window *w) { (void)m; return owners[w->id-1]; }
static uint64_t window_space(uint32_t id) { return spaces[id-1]; }
static unsigned resize_requests;
static void hwm_display_request_size(struct window *w) { resize_requests|=1u<<w->id; }
static bool hwm_planes_place(struct window *w,struct view *d,HWMPlanePoint p) {
    int i=w->id-1; attempts[i]++;
    if(i==0 && fail_first) return false;
    owners[i]=d; spaces[i]=d->sid; w->strip_world_x=p.x; w->strip_world_y=p.y; return true;
}
static void hwm_planes_load(int index) { assert(index==0); loads++; }
static int hwm_planes_read(HWMDisplayNow *out) { out[0]=current; return 1; }
static void hwm_planes_refresh(void);
#include "../src/plane_displays.m"
static int refreshes;
static void hwm_planes_refresh(void) {
    refreshes++;
    hwm_topology_scanned(&current,1);
    hwm_reconnect_restore(&current,1);
}
int main(void) { @autoreleasepool {
    hwm_planes.count=1; hwm_planes.plane[0]=(HWMDisplayPlane){.display=2,.space=2,.visible=true,.camera={8,9,1}};
    current=(HWMDisplayNow){.display=2,.space=2,.user=true,.spaces={2},.space_count=1};
    struct hwm_reconnect_display *r=&hwm_reconnect[0];
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane=(HWMDisplayPlane){.space=9,.camera={100,200,.5},.kept=true}; r->count=2;
    for(int i=0;i<2;i++) {
        windows[i]=(struct window){.id=(uint32_t)i+1,.application=&app,.strip_world_x=10+i,.strip_world_y=20,.strip_width=400,.strip_height=300};
        owners[i]=&fallback; spaces[i]=1;
        r->windows[i]=(struct hwm_reconnect_window){.id=(uint32_t)i+1,.identity=&windows[i],.pid=42,.armed=true,.fallback_space=1,.fallback_x=10+i,.fallback_y=20,.fallback_width=400,.fallback_height=300,.x=90+i,.y=80,.width=500,.height=600};
    }
    missing_dest=true; hwm_reconnect_restore(&current,1);
    assert(hwm_reconnect_retry_due==11 && !r->camera_restored && !attempts[0]);
    missing_dest=false; now_clock=11; fail_first=true; hwm_reconnect_retry();
    assert(attempts[0]==1 && attempts[1]==1 && r->windows[0].id==1 && !r->windows[1].id);
    assert(windows[0].strip_width==400 && owners[0]==&fallback && owners[1]==&dest && loads==1 && hwm_reconnect_retry_due==12);
    assert(resize_requests==(1u<<windows[1].id)); // resize only the successful transfer
    // Before the failed transfer retries, the monitor disconnects again.
    // Keep the pending window and re-capture its restored sibling and camera.
    strlcpy(hwm_planes.plane[0].uuid,"monitor",sizeof(hwm_planes.plane[0].uuid));
    hwm_planes.plane[0].camera=(HWMPlaneCamera){555,666,1};
    windows[1].strip_world_x=321;
    hwm_reconnect_capture(&hwm_planes.plane[0]);
    assert(!r->camera_restored && r->plane.camera.x==555 && r->windows[0].id==1 && r->windows[1].id==2 && r->windows[1].x==321);
    hwm_planes.plane[0].camera.x=999; hwm_reconnect_capture(&hwm_planes.plane[0]);
    assert(r->plane.camera.x==555 && r->windows[1].x==321); // Duplicate unplug event.
    // A retry can run before the cached plane is removed from topology.
    HWMDisplayNow absent={.display=1,.space=1,.user=true,.spaces={1},.space_count=1};
    hwm_reconnect_restore(&absent,1);
    assert(r->uuid[0] && r->windows[0].id==1 && r->windows[1].id==2);
    // The sibling is rehomed after unplugging and can be armed on that fallback.
    owners[1]=&fallback; spaces[1]=1; windows[1].strip_world_x=11; windows[1].strip_world_y=20;
    windows[1].strip_width=400; windows[1].strip_height=300;
    r->windows[1].armed=true; r->windows[1].fallback_space=1; r->windows[1].fallback_x=11; r->windows[1].fallback_y=20;
    r->windows[1].fallback_width=400; r->windows[1].fallback_height=300;
    fail_first=false; now_clock=12; hwm_reconnect_retry();
    assert(attempts[0]==2 && attempts[1]==2 && owners[0]==&dest && owners[1]==&dest && windows[1].strip_world_x==321);
    assert(hwm_planes.plane[0].camera.x==555 && loads==2 && !r->uuid[0]);
    // Recreate a pending transfer to check that retry never reloads camera.
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane.space=9; r->camera_restored=true; r->count=1;
    owners[0]=&fallback; spaces[0]=1; windows[0].strip_world_x=10; windows[0].strip_world_y=20; windows[0].strip_width=400; windows[0].strip_height=300;
    r->windows[0]=(struct hwm_reconnect_window){.id=1,.identity=&windows[0],.pid=42,.armed=true,.fallback_space=1,.fallback_x=10,.fallback_y=20,.fallback_width=400,.fallback_height=300,.x=90,.y=80,.width=500,.height=600};
    hwm_reconnect_retry_due=13;
    hwm_planes.plane[0].camera.x=777; fail_first=false;
    now_clock=12.5; hwm_reconnect_retry(); assert(attempts[0]==2);
    now_clock=13; hwm_reconnect_retry();
    assert(attempts[0]==3 && attempts[1]==2 && owners[0]==&dest && windows[0].strip_world_x==90);
    assert(hwm_planes.plane[0].camera.x==777 && loads==2 && !r->uuid[0] && !hwm_reconnect_retry_due);
    // A user edit during the retry interval cancels the old placement.
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane.space=0; r->camera_restored=true; r->count=1; // Older saved layout.
    owners[0]=&fallback; spaces[0]=1; windows[0].strip_world_x=30; windows[0].strip_world_y=20;
    windows[0].strip_width=400; windows[0].strip_height=300;
    r->windows[0]=(struct hwm_reconnect_window){.id=1,.identity=&windows[0],.pid=42,.armed=true,.fallback_space=1,.fallback_x=10,.fallback_y=20,.fallback_width=400,.fallback_height=300};
    hwm_reconnect_retry_due=14; now_clock=14; hwm_reconnect_retry();
    assert(attempts[0]==3 && windows[0].strip_world_x==30 && !r->uuid[0] && !hwm_reconnect_retry_due);
    // A failed fallback transfer is still unarmed when the monitor returns.
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane.space=9; r->count=1;
    r->windows[0]=(struct hwm_reconnect_window){.id=1,.identity=&windows[0],.pid=42};
    waiting_id=1; hwm_reconnect_restore(&current,1);
    assert(r->uuid[0] && r->windows[0].id==1 && !r->windows[0].armed && hwm_reconnect_retry_due>now_clock);
    waiting_id=0; hwm_reconnect_restore(&current,1);
    assert(!r->uuid[0]);
    // An incomplete scan of the other display cannot establish that the
    // old Space vanished. Wait before restoring either camera or windows.
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane.space=9; r->count=1;
    r->windows[0]=(struct hwm_reconnect_window){.id=1,.identity=&windows[0],.pid=42,.armed=true,.fallback_space=1,.fallback_x=30,.fallback_y=20,.fallback_width=400,.fallback_height=300};
    HWMDisplayNow incomplete[]={current,{.display=1,.space=1,.user=true}};
    hwm_reconnect_retry_due=0; hwm_reconnect_restore(incomplete,2);
    assert(r->uuid[0] && !r->camera_restored && attempts[0]==3 && hwm_reconnect_retry_due>now_clock);
    // When the scan completes, the old Space is still on that display, so
    // the saved placement must be discarded without relocating the window.
    incomplete[1].spaces[0]=1; incomplete[1].spaces[1]=9; incomplete[1].space_count=2;
    hwm_reconnect_restore(incomplete,2);
    assert(!r->uuid[0] && attempts[0]==3 && owners[0]==&fallback);
    // If the completed scan instead confirms absence, restoration proceeds.
    strlcpy(r->uuid,"monitor",sizeof(r->uuid)); r->plane.space=9; r->count=1;
    r->windows[0]=(struct hwm_reconnect_window){.id=1,.identity=&windows[0],.pid=42,.armed=true,.fallback_space=1,.fallback_x=30,.fallback_y=20,.fallback_width=400,.fallback_height=300,.x=90,.y=80,.width=500,.height=600};
    incomplete[1].space_count=0;
    hwm_reconnect_restore(incomplete,2);
    assert(r->uuid[0] && attempts[0]==3);
    incomplete[1].spaces[0]=1; incomplete[1].space_count=1;
    hwm_reconnect_restore(incomplete,2);
    assert(!r->uuid[0] && attempts[0]==4 && owners[0]==&dest);
    // A blank scan may be the last notification. One idle sweep is
    // sufficient once the metadata is available. No refresh work at rest.
    now_clock=20;
    current.space_count=0;
    hwm_topology_scanned(NULL,0);
    hwm_reconnect_retry();
    assert(!refreshes && hwm_topology_retry_due==21);
    now_clock=21; hwm_reconnect_retry();
    assert(refreshes==1 && hwm_topology_retry_due==23);
    now_clock=22; hwm_reconnect_retry();
    assert(refreshes==1);
    current.space_count=1;
    now_clock=23; hwm_reconnect_retry();
    assert(refreshes==2 && !hwm_topology_retry_due && !hwm_topology_retry_delay);
    now_clock=30; hwm_reconnect_retry();
    assert(refreshes==2);
    for(int i=0;i<10;i++) { hwm_topology_scanned(NULL,0); now_clock=hwm_topology_retry_due; }
    assert(hwm_topology_retry_delay==30);
    hwm_topology_scanned(&current,1);
    assert(!hwm_topology_retry_due && !hwm_topology_retry_delay);
    puts("reconnect retries only failed transfers without resetting camera");
    return 0;
} }
