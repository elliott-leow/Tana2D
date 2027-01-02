#import <Cocoa/Cocoa.h>
#import <os/lock.h>
#include <assert.h>
#include <stdatomic.h>
#include "../src/tana_config.m"
#include "../src/plane_commands.h"
#include "../src/plane_shortcuts.h"
#include "../src/plane_displays.h"

struct application { pid_t pid; };
struct window {
    struct application *application;
    uint32_t id,strip_launch_display;
    uint64_t strip_launch_space;
    double strip_added,strip_launch_opener_added;
    uint32_t strip_launch_opener;
    pid_t strip_launch_opener_pid;
    double strip_last_offset,strip_last_camera_y,strip_last_plane_scale;
    CGPoint strip_launch_camera;
    bool strip_launch_camera_valid;
    bool strip_placed,strip_initialized;
};
#include "../src/plane_terminal.h"
struct view { uint64_t sid; int layout; };
enum { VIEW_STRIP=1 };
static HWMDisplayPlanes hwm_planes;
static bool can_switch,protected_camera,move_ok=true,visible=true,hwm_ready=true;
static uint64_t hwm_space=28,moved_to;
static int presented;
static struct window *admitted;
static struct view destination={1,VIEW_STRIP};
static NSString *arriving_bundle;
static bool child,transient;
#define window_manager_is_secondary_window(w) child
#define window_manager_is_transient_window(w) transient
#define hwm_now() 5.
#define hwm_middle_protects_camera(t) protected_camera
#define hwm_planes_switchable(force) can_switch
#define space_is_visible(sid) visible
#define space_is_user(sid) ((sid)>0)
#define window_manager_find_window(wm,wid) (admitted && admitted->id==(wid) ? admitted : NULL)
#define hwm_plane_window_available(w) ((w)!=NULL)
#define window_manager_find_managed_window(wm,w) (&destination)
#define hwm_planes_activate(index) (hwm_space=hwm_planes.plane[index].space)
#define hwm_bounds(view) CGRectMake(0,0,1200,900)
#define hwm_view_camera(view,now) ((HWMPlaneCamera){0,0,1})
#define hwm_plane_frame_rect(view,w) ((HWMPlaneRect){1700,100,800,600})
#define hwm_plane_set_camera(v,x,y,animated) do { assert((v)->sid==hwm_space && (x)==1300 && (y)==0); ++presented; } while(0)
#define hwm_planes_destination(w,sid) hwm_space
#define hwm_bundle(w) arriving_bundle
#define scripting_addition_move_window_to_space(sid,wid) (moved_to=(sid),move_ok)
#include "../src/plane_terminal_destination.m"

static void test_terminal_during_pan(void)
{
    hwm_planes.count=2;
    hwm_planes.plane[0]=(HWMDisplayPlane){.space=1,.display=1};
    hwm_planes.plane[1]=(HWMDisplayPlane){.space=28,.display=2};
    struct application app={91};
    struct window w={.application=&app,.id=311,.strip_added=4.2};
    admitted=&w;
    struct window opener={.id=37,.application=&app,.strip_added=1.2,
        .strip_last_offset=1282,.strip_last_camera_y=-732,.strip_last_plane_scale=1};
    hwm_terminal_expect(1,1,4,HWM_TERM_GHOSTTY,&opener);
    opener.strip_last_camera_y=50; // the launch view predates admission
    arriving_bundle=@"org.mozilla.firefox";
    hwm_terminal_admit(&w);
    assert(horizontal_destination(&w,28)==28 && !moved_to);
    arriving_bundle=@"com.mitchellh.ghostty";
    child=true; hwm_terminal_admit(&w); child=false;
    transient=true; hwm_terminal_admit(&w); transient=false;
    assert(!w.strip_launch_space);
    hwm_terminal_admit(&w);
    assert(w.strip_launch_opener==37 && w.strip_launch_opener_pid==91 && w.strip_launch_opener_added==1.2);
    assert(w.strip_launch_camera_valid && CGPointEqualToPoint(w.strip_launch_camera,CGPointMake(1282,-732)));
    assert(horizontal_destination(&w,28)==1 && moved_to==1 && hwm_space==28);
    hwm_terminal_expect(28,2,4.8,HWM_TERM_GHOSTTY,NULL);
    hwm_terminal_admit(&w);
    assert(horizontal_destination(&w,1)==1 && hwm_space==28 && hwm_terminal_count==1);
    assert(hwm_terminal_take(arriving_bundle,5).space==28);
    assert(!hwm_terminal_present_deferred() && !presented);
    can_switch=true; protected_camera=true;
    assert(!hwm_terminal_present_deferred() && hwm_space==28);
    protected_camera=false;
    assert(!hwm_terminal_present_deferred() && hwm_space==28);
    w.strip_placed=true;
    assert(hwm_terminal_present_deferred() && hwm_space==1 && presented==1);
    assert(!hwm_terminal_present_deferred());
    hwm_space=28; w.strip_placed=false; can_switch=false;
    w.strip_launch_space=0; hwm_terminal_expect(1,1,4,HWM_TERM_GHOSTTY,NULL); hwm_terminal_admit(&w);
    assert(horizontal_destination(&w,28)==1);
    ++app.pid; w.strip_placed=true; can_switch=true;
    assert(!hwm_terminal_present_deferred() && hwm_space==28);
    w.strip_placed=false;
    w.strip_launch_space=0; hwm_terminal_expect(1,1,4,HWM_TERM_GHOSTTY,NULL); hwm_terminal_admit(&w);
    move_ok=false;
    assert(horizontal_destination(&w,28)==28 && hwm_space==28);
    move_ok=true; visible=false;
    w.strip_launch_space=0; hwm_terminal_expect(1,1,4,HWM_TERM_GHOSTTY,NULL); hwm_terminal_admit(&w);
    assert(horizontal_destination(&w,28)==28 && hwm_space==28);
    visible=true;
    w.strip_launch_space=0; hwm_terminal_expect(1,1,4,HWM_TERM_GHOSTTY,NULL); hwm_terminal_admit(&w);
    assert(horizontal_destination(&w,28)==1 && hwm_space==1);
    admitted=NULL;
}

static TanaConfig *hwm_config;
#include "../src/plane_return_menu.m"
static _Atomic bool hwm_plane_hidden;
static _Atomic uint32_t hwm_click_published_focus=91;
static NSString *focusedBundle,*focusedTitle;
static bool titleStale;
static _Atomic uint32_t hwm_return_browser_window;
#define hwm_ax_title_peek(wid,stale) (*(stale)=titleStale,focusedTitle)
static HWMReturnMenu focusedMenu;
#define hwm_focused_app_terminal(snapshot,page) hwm_return_opens_terminal(snapshot,focusedBundle,focusedMenu,page)
static bool hwm_paused,hwm_suspended,hwm_overview_active,hwm_plane_select_click;
static bool mission,pressed,cursor_error,lookup_error,level_error,overlay;
static int g_connection=1,hitOwner=2,hitLevel;
static uint32_t hitWindow=42;
static CGPoint cursor;
static unsigned lookups;
static os_unfair_lock hwm_resize_hit_lock=OS_UNFAIR_LOCK_INIT;
typedef struct { CGRect frame; } HWMPlaneResizeHit;
#include "../src/plane_desktop_hits.h"
static uint64_t resolvedSpace;

#define mission_control_is_active() mission
#define hwm_pinch_button_down() pressed
#define SLSGetCurrentCursorLocation(cid,p) (*(p)=cursor,cursor_error)
#define SLSFindWindowAndOwner(cid,a,b,c,p,local,id,o) ((void)(local),++lookups,*(id)=hitWindow,*(o)=hitOwner,lookup_error)
#define SLSGetWindowLevel(cid,id,out) (*(out)=hitLevel,level_error)
#define hwm_plane_overlay_look_through(p,local,id,o) do { if(overlay) *(o)=2; } while(0)
#include "../src/plane_desktop_shortcut.m"

static NSString *resolve(unsigned short code,CGEventFlags flags)
{
    CGEventRef e=CGEventCreateKeyboardEvent(NULL,code,true);
    CGEventSetFlags(e,flags);
    CGEventSetLocation(e,CGPointZero);
    NSString *name=hwm_shortcut_at(e,code,&resolvedSpace);
    CFRelease(e);
    return name;
}
static void load(NSString *doc)
{
    assert([doc writeToFile:hwm_config.path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([hwm_config reload:NULL]);
}
static void test_focused_shortcuts(void)
{
    CGEventFlags cmd=kCGEventFlagMaskCommand,shift=cmd|kCGEventFlagMaskShift;
    CGEventFlags mod=cmd|kCGEventFlagMaskAlternate|kCGEventFlagMaskControl;
    assert(hwm_menu_claims_return(@"\r",nil,nil,@0));
    assert(hwm_menu_claims_return(@"\003",nil,nil,@0));
    assert(hwm_menu_claims_return(nil,@36,nil,@0));
    assert(hwm_menu_claims_return(nil,@76,nil,@0));
    assert(hwm_menu_claims_return(nil,nil,@(kMenuReturnGlyph),@0));
    assert(hwm_menu_claims_return(nil,nil,@(kMenuEnterGlyph),@0));
    assert(!hwm_menu_claims_return(@"\r",@36,@11,@(kAXMenuItemModifierShift)));
    assert(!hwm_menu_claims_return(@"\r",@36,@11,@(kAXMenuItemModifierNoCommand)));
    assert(!hwm_menu_claims_return(@"A",@0,nil,@0));
    // AX can return success with an error in an individual menu attribute.
    for(int i=0;i<3;i++) {
        AXError error=(AXError[]){kAXErrorAttributeUnsupported,kAXErrorNoValue,kAXErrorCannotComplete}[i];
        AXValueRef value=AXValueCreate(kAXValueAXErrorType,&error);
        assert(hwm_menu_complete(@[@"",@0,@0,@0,(id)value])==(i<2));
        assert(hwm_menu_complete(@[@"",@0,@0,(id)value,@[]])==(i<2));
        CFRelease(value);
    }
    assert(hwm_return_cached(nil,0)==HWM_RETURN_UNKNOWN);
    assert(hwm_return_cached(@[@(HWM_RETURN_FREE),@35],34)==HWM_RETURN_FREE);
    assert(hwm_return_cached(@[@(HWM_RETURN_FREE),@35],35)==HWM_RETURN_UNKNOWN);
    assert(hwm_return_cached(@[@(HWM_RETURN_CLAIMED),@70],36)==HWM_RETURN_CLAIMED);
    // The pointer is over a window on display 2. Keyboard focus decides
    // ownership and the pointer at key-down fixes the destination display.
    focusedBundle=@"com.openai.codex";
    focusedMenu=HWM_RETURN_FREE;
    for(int i=0;i<2;i++) {
        unsigned short code=i ? 76 : 36;
        CGEventFlags pad=i ? kCGEventFlagMaskNumericPad : 0;
        assert([resolve(code,cmd|pad) isEqual:@"terminal"] && resolvedSpace==28);
        assert([resolve(code,shift|pad) isEqual:@"maximize"] && !resolvedSpace);
        assert(!resolve(code,cmd|pad|kCGEventFlagMaskAlternate));
        assert(!resolve(code,shift|pad|kCGEventFlagMaskSecondaryFn));
        assert(!resolve(code,pad));
    }
    focusedMenu=HWM_RETURN_UNKNOWN; assert(!resolve(36,cmd));
    focusedMenu=HWM_RETURN_CLAIMED; assert(!resolve(36,cmd));
    assert([resolve(36,shift) isEqual:@"maximize"] && [resolve(17,mod) isEqual:@"terminal"]);
    focusedMenu=HWM_RETURN_FREE;
    for(NSString *bundle in @[@"org.mozilla.firefox",@"com.apple.Safari",@"com.google.Chrome",
                               @"com.microsoft.VSCode",@"com.apple.mail",@"com.tinyspeck.slackmacgap"]) {
        focusedBundle=bundle;
        assert(!resolve(36,cmd) && !resolve(76,cmd));
        assert([resolve(36,shift) isEqual:@"maximize"]);
    }
    focusedBundle=@"com.apple.finder";
    hwm_click_published_focus=0;
    assert(!resolve(36,shift)); hwm_click_published_focus=91;
    bool *guards[]={&hwm_paused,&hwm_suspended,&hwm_overview_active,&hwm_plane_select_click,&mission,&pressed};
    for(size_t i=0;i<sizeof guards/sizeof *guards;i++) {
        *guards[i]=true; assert(!resolve(36,cmd) && !resolve(36,shift)); *guards[i]=false;
    }
    hwm_plane_hidden=true; assert(!resolve(36,cmd) && !resolve(36,shift)); hwm_plane_hidden=false;
    load(@"{\"settings\":{\"autoTerminal\":false,\"maximizeReturn\":false}}");
    assert(!resolve(36,cmd) && !resolve(36,shift));
    assert([resolve(7,mod) isEqual:@"maximize"] && [resolve(17,mod) isEqual:@"terminal"]);
    load(@"{\"settings\":{\"desktopTerminal\":false}}");
    assert(!resolve(36,cmd));
    load(@"{\"settings\":{\"desktopTerminal\":false,\"autoTerminal\":true}}");
    assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==28);
    load(@"{\"settings\":{\"autoTerminal\":false,\"terminalApps\":[\"COM.APPLE.FINDER\"]}}");
    focusedMenu=HWM_RETURN_CLAIMED;
    assert([resolve(36,cmd) isEqual:@"terminal"]);
    focusedBundle=@"com.openai.codex"; focusedMenu=HWM_RETURN_FREE;
    assert(!resolve(36,cmd));
    load(@"{\"settings\":{\"appReturnApps\":[\"com.openai.Codex\"]}}");
    assert(!resolve(36,cmd));
    load(@"{\"settings\":{\"appReturnApps\":[\"com.openai.codex\"],\"terminalApps\":[\"com.openai.codex\"]}}");
    assert(!resolve(36,cmd));
    focusedBundle=@"org.mozilla.firefox"; hwm_return_browser_window=91;
    load(@"{}");
    focusedMenu=HWM_RETURN_UNKNOWN; // Browser menus are intentionally not scanned.
    focusedTitle=@"An ordinary page";
    assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==28);
    assert([resolve(76,cmd|kCGEventFlagMaskNumericPad) isEqual:@"terminal"] && resolvedSpace==28);
    focusedTitle=nil; assert(!resolve(36,cmd));
    focusedTitle=@"Untitled document - Google Docs — Mozilla Firefox";
    assert(!resolve(36,cmd) && !resolve(76,cmd));
    focusedTitle=@"An ordinary page";
    titleStale=true; assert(!resolve(36,cmd)); titleStale=false;
    load(@"{\"settings\":{\"autoTerminal\":false}}");
    assert(!resolve(36,cmd));
    load(@"{\"settings\":{\"appReturnApps\":[\"org.mozilla.firefox\"]}}");
    assert(!resolve(36,cmd));
    load(@"{\"settings\":{\"terminalApps\":[\"org.mozilla.firefox\"]}}");
    assert([resolve(36,cmd) isEqual:@"terminal"]);
    titleStale=true; assert(!resolve(36,cmd)); titleStale=false;
    focusedTitle=@"Untitled document - Google Docs — Mozilla Firefox";
    assert(!resolve(36,cmd) && !resolve(76,cmd) && [resolve(36,shift) isEqual:@"maximize"]);
    focusedTitle=nil; hwm_return_browser_window=0;
    load(@"{\"shortcuts\":{\"terminal\":false,\"maximize\":false}}");
    assert(!resolve(36,cmd) && !resolve(36,shift));
    load(@"{\"shortcuts\":{\"maximize\":\"cmd+shift+return\",\"browser\":\"cmd+return\"}}");
    assert([resolve(36,shift) isEqual:@"maximize"] && [resolve(36,cmd) isEqual:@"browser"]);
    load(@"{\"exec\":{\"cmd+shift+return\":\"echo explicit\"},\"jump\":{\"cmd+return\":\"org.mozilla.firefox\"}}");
    assert([resolve(36,shift) isEqual:@"exec:echo explicit"] && [resolve(36,cmd) hasPrefix:@"jump:"]);
    load(@"{}");
    focusedBundle=nil; focusedMenu=HWM_RETURN_UNKNOWN;
}
int main(void)
{
    @autoreleasepool {
        NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        hwm_config=[[TanaConfig alloc] initWithPath:path defaultShortcuts:hwm_default_shortcuts()];
        cursor=CGPointMake(-200,300);
        HWMDisplayPlanes screens={.count=2,.plane={
            {.display=2,.space=28,.visible=true,.frame={-1600,0,1600,1080}},
            {.display=1,.space=1,.visible=true,.frame={0,0,1200,900}}}};
        hwm_workspace_publish_desktops(&screens);
        CGRect left=CGRectMake(-1600,30,1600,1050),right=CGRectMake(0,30,1200,870);
        hwm_desktop_publish_hits(28,left,NULL,0,true);
        hitLevel=CGWindowLevelForKey(kCGDesktopIconWindowLevelKey);
        CGEventFlags cmd=kCGEventFlagMaskCommand,mod=cmd|kCGEventFlagMaskAlternate|kCGEventFlagMaskControl;
        assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==28);
        assert([resolve(76,cmd|kCGEventFlagMaskNumericPad) isEqual:@"terminal"]);
        hwm_return_browser_window=91;
        assert(!resolve(36,cmd) && !resolvedSpace);
        focusedTitle=@"An ordinary page"; titleStale=true;
        assert(!resolve(36,cmd) && !resolvedSpace);
        focusedTitle=@"Test - Google Docs"; titleStale=false;
        assert(!resolve(36,cmd) && !resolvedSpace);
        hwm_return_browser_window=0; focusedTitle=nil;
        assert([resolve(36,mod) isEqual:@"select-window"] && !resolvedSpace);
        assert([resolve(17,mod) isEqual:@"terminal"] && resolvedSpace==28);
        assert([resolve(36,cmd|kCGEventFlagMaskShift) isEqual:@"maximize"] && !resolve(36,cmd|kCGEventFlagMaskSecondaryFn));
        assert(!resolve(36,0) && !resolve(37,cmd));
        assert(lookups==2);
        cursor=CGPointMake(300,300);
        assert(!resolve(36,cmd) && lookups==2);
        cursor=CGPointMake(-200,300);
        // An on-screen tile takes precedence over stale native wallpaper hits.
        HWMPlaneResizeHit tile={.frame=CGRectMake(-300,200,200,200)};
        hwm_desktop_publish_hits(28,left,&tile,1,false);
        hwm_desktop_publish_hits(1,right,NULL,0,true);
        assert(!resolve(36,cmd) && lookups==2);
        test_focused_shortcuts();
        // The active screen is still on the right. Do not wait for a
        // hover redraw after the pointer crosses back onto empty space.
        cursor=CGPointMake(-500,300);
        assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==28);
        cursor=CGPointMake(300,300);
        assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==1);
        cursor.y=5; assert(!resolve(36,cmd));
        cursor.y=300; screens.plane[1].visible=false; hwm_workspace_publish_desktops(&screens);
        assert(!resolve(36,cmd));
        screens.plane[1].visible=true; hwm_workspace_publish_desktops(&screens);
        assert(!resolve(36,cmd)); // New Space has not drawn yet.
        hwm_desktop_publish_hits(1,right,NULL,HWM_MAX_HITS+1,true);
        assert(!resolve(36,cmd)); // An incomplete projection cannot prove the desktop is empty.
        hwm_desktop_publish_hits(1,right,NULL,0,true);
        screens.plane[1].space=3; hwm_workspace_publish_desktops(&screens);
        assert(!resolve(36,cmd));
        cursor=CGPointMake(-200,300);
        hwm_desktop_publish_hits(28,left,NULL,0,true);
        for(int i=0;i<3;i++) {
            hitLevel=CGWindowLevelForKey((CGWindowLevelKey[]){kCGNormalWindowLevelKey,kCGPopUpMenuWindowLevelKey,kCGFloatingWindowLevelKey}[i]);
            assert(!resolve(36,cmd) && !resolve(76,cmd) && [resolve(17,mod) isEqual:@"terminal"]);
        }
        hitLevel=CGWindowLevelForKey(kCGDesktopWindowLevelKey);
        hitOwner=g_connection; assert(!resolve(36,cmd));
        overlay=true; assert([resolve(36,cmd) isEqual:@"terminal"]); overlay=false;
        hitOwner=0; assert(!resolve(36,cmd)); hitOwner=2;
        hitWindow=0; assert(!resolve(36,cmd)); hitWindow=42;
        bool *guards[]={&hwm_paused,&hwm_suspended,&hwm_overview_active,&hwm_plane_select_click,
                        &mission,&pressed,&cursor_error,&lookup_error,&level_error};
        for(size_t i=0;i<sizeof guards/sizeof *guards;i++) {
            *guards[i]=true; assert(!resolve(36,cmd)); *guards[i]=false;
        }
        load(@"{\"settings\":{\"desktopTerminal\":false}}");
        assert(!resolve(36,cmd) && [resolve(17,mod) isEqual:@"terminal"]);
        load(@"{\"shortcuts\":{\"terminal\":false}}");
        assert(!resolve(36,cmd) && !resolve(17,mod));
        load(@"{\"settings\":{\"desktopTerminal\":true},\"shortcuts\":{\"terminal\":false}}");
        assert([resolve(36,cmd) isEqual:@"terminal"] && !resolve(17,mod));
        load(@"{\"shortcuts\":{\"terminal\":\"cmd+return\"}}");
        assert([resolve(36,cmd) isEqual:@"terminal"]);
        hitLevel=0; assert(!resolve(36,cmd));
        focusedBundle=@"com.openai.codex"; focusedMenu=HWM_RETURN_FREE;
        assert([resolve(36,cmd) isEqual:@"terminal"] && resolvedSpace==28);
        focusedBundle=@"org.mozilla.firefox"; assert(!resolve(36,cmd));
        assert([resolve(36,cmd|kCGEventFlagMaskShift) isEqual:@"maximize"]);
        hitLevel=CGWindowLevelForKey(kCGDesktopIconWindowLevelKey);
        load(@"{\"shortcuts\":{\"terminal\":\"cmd+return\"},\"settings\":{\"desktopTerminal\":false}}");
        assert(!resolve(36,cmd));
        load(@"{\"shortcuts\":{\"browser\":\"cmd+return\"}}");
        assert([resolve(36,cmd) isEqual:@"browser"]);
        load(@"{\"exec\":{\"cmd+return\":\"echo test\"}}");
        assert([resolve(36,cmd) isEqual:@"exec:echo test"]);
        hwm_terminal_expect(28,2,1,HWM_TERM_GHOSTTY,NULL);
        hwm_terminal_expect(1,1,1.1,HWM_TERM_GHOSTTY,NULL);
        assert(!hwm_terminal_take(@"org.mozilla.firefox",1.3).space);
        HWMTerminalRequest first=hwm_terminal_take(@"com.mitchellh.ghostty",1.4);
        assert(first.space==28 && first.display==2);
        assert(hwm_terminal_take(@"com.mitchellh.ghostty",1.55).space==1);
        assert(!hwm_terminal_pending(1.6));
        hwm_terminal_expect(1,1,2,HWM_TERM_GHOSTTY,NULL);
        assert(!hwm_terminal_take(@"com.mitchellh.ghostty",7.1).space);
        uint64_t canceled=hwm_terminal_expect(28,2,8,HWM_TERM_GHOSTTY,NULL);
        uint64_t accepted=hwm_terminal_expect(1,1,8.1,HWM_TERM_GHOSTTY,NULL);
        hwm_terminal_cancel(canceled);
        assert(hwm_terminal_take(@"com.mitchellh.ghostty",8.2).token==accepted);
        hwm_terminal_expect(1,1,9,HWM_TERM_GHOSTTY,NULL);
        hwm_terminal_cancel(accepted);
        assert(hwm_terminal_take(@"com.mitchellh.ghostty",9.2).space==1);
        assert([hwm_terminal_default(true) hasSuffix:@"com.mitchellh.ghostty"]);
        assert([hwm_terminal_default(false) hasSuffix:@"com.apple.Terminal"]);
        assert(!hwm_terminal_expect(1,1,10,HWM_TERM_UNKNOWN,NULL));
        hwm_terminal_expect(28,2,10,HWM_TERM_APPLE,NULL);
        hwm_terminal_expect(1,1,10.1,HWM_TERM_GHOSTTY,NULL);
        assert(hwm_terminal_take(@"com.mitchellh.ghostty",10.2).space==1);
        assert(!hwm_terminal_take(@"com.mitchellh.ghostty",10.3).space);
        assert(hwm_terminal_take(@"com.apple.Terminal",10.4).space==28);
        test_terminal_during_pan();
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        [hwm_config release];
        puts("Desktop and app shortcut routing passed.");
    }
}
