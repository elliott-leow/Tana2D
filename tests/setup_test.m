/* Actual setup controller and policy; no privileges, helper installation or WM. */
#import <Cocoa/Cocoa.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <pwd.h>
#include <errno.h>
#include <assert.h>
#define MAXLEN 1024
#define SA_SOCKET_PATH_FMT "/tmp/tana2d-test-%s.socket"
#define OSAX_VERSION "0.5.3"
#define OSAX_VERSION_COMPATIBLE(v) (!strcmp((v),OSAX_VERSION))
#define OSAX_ATTRIB_PLANE_TRANSFORM 0x80
static char g_sa_socket_file[MAXLEN];
static bool scripting_addition_request_handshake(char *v,size_t n,uint32_t *a) { (void)v;(void)n;(void)a;return false; }
#define SA_OPCODE_HANDSHAKE 0x01
#define HWM_SA_TIMEOUT_MS 250
static bool hwm_sa_handshake(const char *p,const void *r,size_t l,char *v,size_t n,uint32_t *a,int t) { (void)p;(void)r;(void)l;(void)v;(void)n;(void)a;(void)t;return false; }
static bool scripting_addition_is_sip_friendly(void) { return false; }
#ifdef __arm64__
static bool scripting_addition_is_arm64e_enabled(void) { return false; }
#endif
static int SLSMainConnectionID(void) { return 0; }
static CFStringRef SLSCopyActiveMenuBarDisplayIdentifier(int c) { (void)c; return CFRetain(CFSTR("test")); }
static uint64_t menu_space=1, second_space;
static bool no_displays;
static uint64_t SLSManagedDisplayGetCurrentSpace(int c,CFStringRef d) {
    (void)c; return CFEqual(d,CFSTR("other")) ? second_space : menu_space;
}
static int SLSSpaceGetType(int c,uint64_t s) { (void)c; return s==4 ? 4 : 0; }
static CFArrayRef SLSCopyManagedDisplaySpaces(int c) {
    (void)c;
    if(no_displays) return NULL;
    NSArray *displays=@[NSNull.null,@{},@{@"Display Identifier":@1},
                        @{@"Display Identifier":@"test"},@{@"Display Identifier":@"other"}];
    return (CFArrayRef)CFRetain((CFArrayRef)displays);
}
static int SLSGetSpaceManagementMode(int c) { (void)c; return 1; }
#include "../src/tana_setup.m"
#import "../src/tana_config.m"
#include "../src/plane_shortcuts.h"
static NSArray *hwm_pinch_default_apps(void) { return @[@"com.apple.Maps"]; }

int main(void)
{
    @autoreleasepool {
        // Fullscreen on the menu-bar display leaves the other desktop usable.
        menu_space=4; second_space=7;
        assert([tana_setup_status()[@"normalDesktop"] boolValue]);
        assert(tana_startup_desktop(0,4)==7);
        assert(tana_startup_desktop(0,9)==9);
        second_space=4;
        assert(!tana_startup_desktop(0,4));
        menu_space=0; second_space=0;
        assert(!tana_startup_desktop(0,0)); // type zero is not proof that Space 0 exists
        no_displays=true;
        assert(!tana_startup_desktop(0,4));
        menu_space=1;
        assert(tana_startup_desktop(0,4)==1);
        assert(tana_login_name() && !strcmp(tana_login_name(),getpwuid(getuid())->pw_name));
        no_displays=false;
        assert(!tana_backend_compatible(OSAX_VERSION,0));
        assert(!tana_backend_compatible("unknown",OSAX_ATTRIB_PLANE_TRANSFORM));
        assert(tana_backend_compatible(OSAX_VERSION,OSAX_ATTRIB_PLANE_TRANSFORM));
        TanaShortcutBinding *plainF=tana_parse_binding(@"f11",@"a",0);
        TanaShortcutBinding *fnF=tana_parse_binding(@"fn+f11",@"b",0);
        TanaShortcutBinding *plainA=tana_parse_binding(@"cmd+a",@"a",0);
        TanaShortcutBinding *fnA=tana_parse_binding(@"cmd+fn+a",@"b",0);
        assert(tana_bindings_overlap(plainF,fnF) && !tana_bindings_overlap(plainA,fnA));
        NSArray *fnKeys=tana_recorded_keys(0,NSEventModifierFlagFunction|NSEventModifierFlagCommand);
        assert(([fnKeys isEqual:@[@"fn",@"cmd",@"a"]]));
        assert(([tana_recorded_keys(123,NSEventModifierFlagFunction|NSEventModifierFlagCommand) isEqual:@[@"cmd",@"left"]]));
        assert(([tana_recorded_keys(103,NSEventModifierFlagFunction|NSEventModifierFlagCommand) isEqual:@[@"cmd",@"f11"]]));
        NSDictionary *tour=tana_tour_shortcuts(@{@"settings":@{@"mod":@"ctrl+cmd"},
            @"shortcuts":@{@"commands":@"mod+p",@"right":@"keycode:124",@"up":@NO,@"down":@"invalid-key"}});
        assert(tour.count==7 && [tour[@"commands"] isEqual:@"ctrl+cmd+p"]);
        assert([tour[@"right"] isEqual:@"right"] && [tour[@"up"] isEqual:@"disabled"]);
        assert([tour[@"down"] isEqual:@"ctrl+alt+cmd+down"]);
        assert([tana_tour_shortcuts(tana_accessible_configuration(@{}))[@"commands"] isEqual:@"ctrl+cmd+p"]);
        NSURL *expectedPage=tana_setup_page_url();
        assert(expectedPage && tana_setup_page_matches(expectedPage,expectedPage,YES));
        assert(!tana_setup_page_matches(expectedPage,expectedPage,NO));
        assert(!tana_setup_page_matches(expectedPage,[NSURL URLWithString:@"about:blank"],YES));
        assert(!tana_setup_page_matches(expectedPage,[NSURL URLWithString:@"https://example.invalid/onboarding.html"],YES));
        assert(!tana_setup_page_matches(expectedPage,[expectedPage.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"SETUP.html"],YES));
        assert(!tana_setup_page_matches(nil,nil,YES));
        NSDictionary *privateConfig=@{@"settings":@{@"commands":@{@"terminal":@"private"},@"mouseMode":@YES},
            @"shortcuts":@{@"terminal":@"ctrl+t"},@"commands":@{},@"jump":@{},@"exec":@{},@"appRules":@{}};
        NSDictionary *controls=tana_setup_controls(privateConfig);
        assert(controls.count==2 && [controls[@"settings"] isEqual:@{@"mouseMode":@YES}]);
        assert([controls[@"shortcuts"] isEqual:privateConfig[@"shortcuts"]]);
        assert([privateConfig[@"settings"][@"commands"][@"terminal"] isEqual:@"private"]);
        pid_t shownPID=getpid()+1;
        NSDictionary *shown=@{@"step":@"otherManager",@"otherManagerPID":@(shownPID)};
        assert(tana_manager_matches_request(@(shownPID),shown,shownPID));
        assert(!tana_manager_matches_request(@(shownPID),shown,shownPID+1));
        assert(!tana_manager_matches_request(@(shownPID+1),shown,shownPID+1));
        assert(!tana_manager_matches_request(@(shownPID),@{},shownPID));
        assert(!tana_manager_matches_request(@YES,shown,1));
        NSString *testDir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *testPath=[testDir stringByAppendingPathComponent:@"config.json"];
        [NSFileManager.defaultManager createDirectoryAtPath:testDir withIntermediateDirectories:YES attributes:nil error:NULL];
        [@"{\"settings\":{\"border\":{\"radius\":9}},\"appRules\":{\"example\":{\"floating\":true}}}" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        TanaSetup *editor=[[[TanaSetup alloc] init] autorelease];
        [editor savePreferences:@{@"settings":@{@"border.width":@3,@"pinchApps":@[@"com.example.App"],@"mouseApps":@[@"com.example.Mouse"]},@"shortcuts":@{@"redo":@"ctrl+alt+cmd+shift+z"}} path:testPath];
        NSDictionary *saved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:testPath] options:0 error:NULL];
        assert([saved[@"settings"][@"border"][@"radius"] intValue]==9 && [saved[@"settings"][@"border"][@"width"] intValue]==3);
        assert([saved[@"settings"][@"mouseApps"] isEqual:@[@"com.example.Mouse"]]);
        assert(([editor savePreferences:@{@"settings":@{@"terminalApps":@[@"com.example.Tools"],
            @"appReturnApps":@[@"com.example.Editor"],@"maximizeReturn":@YES,@"autoTerminal":@NO},@"shortcuts":@{}} path:testPath]));
        saved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:testPath] options:0 error:NULL];
        assert([saved[@"settings"][@"terminalApps"] isEqual:@[@"com.example.Tools"]]);
        assert([saved[@"settings"][@"appReturnApps"] isEqual:@[@"com.example.Editor"]]);
        assert([saved[@"settings"][@"autoTerminal"] isEqual:@NO] && [saved[@"settings"][@"maximizeReturn"] isEqual:@YES]);
        assert((![editor savePreferences:@{@"settings":@{@"terminalApps":@[@"invalid id"]},@"shortcuts":@{}} path:testPath]));
        assert((![editor savePreferences:@{@"settings":@{@"appReturnApps":@1},@"shortcuts":@{}} path:testPath]));
        assert((![editor savePreferences:@{@"settings":@{@"autoTerminal":@1},@"shortcuts":@{}} path:testPath]));
        assert([saved[@"appRules"][@"example"][@"floating"] boolValue]);
        NSData *before=[NSData dataWithContentsOfFile:testPath];
        [editor savePreferences:@{@"settings":@{@"edgePanDelay":@9},@"shortcuts":@{}} path:testPath];
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        [editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"ctrl+alt+cmd+left"}} path:testPath];
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        /* Shortcut validation uses this file's mod, independent of other snapshots. */
        [@"{\"settings\":{\"mod\":\"ctrl+alt\"},\"shortcuts\":{\"focus-left\":\"mod+h\"}}" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        before=[NSData dataWithContentsOfFile:testPath];
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"ctrl+alt+h"}} path:testPath]));
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"ctrl+typo+z"}} path:testPath]));
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        assert(([editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"mod+z"}} path:testPath]));
        TanaConfig *shortcutReader=[[[TanaConfig alloc] initWithPath:testPath defaultShortcuts:hwm_default_shortcuts()] autorelease];
        assert([shortcutReader reload:NULL]); TanaConfigSnapshot *shortcutSnapshot=[shortcutReader copySnapshot];
        assert([[shortcutSnapshot actionForKeyCode:6 modifiers:NSEventModifierFlagControl|NSEventModifierFlagOption] isEqual:@"redo"]);
        [shortcutSnapshot release];
        [@"{\"settings\":{\"border\":{\"radius\":9}},\"appRules\":{\"example\":{\"floating\":true}}}" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        before=[NSData dataWithContentsOfFile:testPath];
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"commands":@"fn+f11"}} path:testPath]));
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        // An implicit Fn flag cannot distinguish ordinary arrow navigation.
        // Modifier keys alone never produce a key-down for a global shortcut.
        for(NSString *bad in @[@"fn+left",@"fn+shift+keycode:125",@"ctrl+keycode:56",@"option+keycode:63"]) {
            assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"commands":bad}} path:testPath]));
            assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        }
        /* UUIDs are case-insensitive even if edited by hand. */
        NSString *displayID=NSUUID.UUID.UUIDString;
        NSString *lower=displayID.lowercaseString;
        NSDictionary *caseConfig=@{@"settings":@{@"displays":@{lower:@{@"wheelGain":@1.7,@"pointerHighlight":@"off"}}}};
        NSData *caseData=[NSJSONSerialization dataWithJSONObject:caseConfig options:0 error:NULL];
        assert([caseData writeToFile:testPath atomically:YES]);
        TanaConfig *caseReader=[[[TanaConfig alloc] initWithPath:testPath defaultShortcuts:@{}] autorelease];
        assert([caseReader reload:NULL]); TanaConfigSnapshot *caseSnapshot=[caseReader copySnapshot];
        assert(tana_display_number(caseSnapshot,displayID,@"wheelGain",1)==1.7);
        assert(tana_display_indicator(caseSnapshot,displayID)==TanaLocatorOff); [caseSnapshot release];
        NSString *casePath=[NSString stringWithFormat:@"displays.%@.wheelGain",displayID];
        assert(([editor savePreferences:@{@"settings":@{casePath:@2},@"shortcuts":@{},@"originals":@{casePath:@1.7}} path:testPath]));
        NSDictionary *caseSaved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:testPath] options:0 error:NULL];
        assert([caseSaved[@"settings"][@"displays"] count]==1 && [caseSaved[@"settings"][@"displays"][lower][@"wheelGain"] intValue]==2);
        assert(([editor savePreferences:@{@"settings":@{casePath:NSNull.null},@"shortcuts":@{},@"originals":@{casePath:@2}} path:testPath]));
        caseSaved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:testPath] options:0 error:NULL];
        assert(!caseSaved[@"settings"][@"displays"][lower][@"wheelGain"] && [caseSaved[@"settings"][@"displays"][lower][@"pointerHighlight"] isEqual:@"off"]);
        [@"{\"settings\":{\"border\":{\"radius\":9}},\"appRules\":{\"example\":{\"floating\":true}}}" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        /* The same monitor can return with a new display number. Overrides
         * follow its UUID, inherit untouched keys and reset independently. */
        NSString *first=NSUUID.UUID.UUIDString,*second=NSUUID.UUID.UUIDString;
        NSString *zoom=[NSString stringWithFormat:@"displays.%@.wheelGain",first];
        NSString *delay=[NSString stringWithFormat:@"displays.%@.edgePanDelay",second];
        NSString *highlight=[NSString stringWithFormat:@"displays.%@.pointerHighlight",first];
        NSDictionary *patch=@{@"settings":@{zoom:@1.8,delay:@0.7,highlight:@"off",@"wheelGain":@1.2,@"wheelZoomDirection":@"reverse",@"invertCommandWheel":@YES,@"motionStrength":@.8,
                                             @"autofocus":@"after-scroll",@"border.enabled":@NO,@"border.radius":@40},@"shortcuts":@{}};
        assert([editor savePreferences:patch path:testPath]);
        TanaConfig *configReader=[[[TanaConfig alloc] initWithPath:testPath defaultShortcuts:hwm_default_shortcuts()] autorelease];
        assert([configReader reload:NULL]);
        TanaConfigSnapshot *live=[configReader copySnapshot];
        assert([[live valueAt:@"wheelZoomDirection"] isEqual:@"reverse"]);
        assert([live boolAt:@"invertCommandWheel" fallback:NO]);
        assert(tana_display_number(live,first,@"wheelGain",1)==1.8 && tana_display_number(live,second,@"wheelGain",1)==1.2);
        assert(tana_display_number(live,first,@"edgePanDelay",.18)==.18 && tana_display_number(live,second,@"edgePanDelay",.18)==.7);
        assert(tana_display_indicator(live,first)==TanaLocatorOff && tana_display_indicator(live,second)==TanaLocatorEntry);
        TanaLocatorScreen zone={.display=2,.mode=TanaLocatorEntry};
        assert(!tana_locator_trigger(zone,2) && tana_locator_trigger(zone,1));
        zone.mode=TanaLocatorMoving; assert(tana_locator_trigger(zone,2));
        zone.mode=TanaLocatorOff; assert(!tana_locator_trigger(zone,1));
        (void)tana_locator_configure; (void)tana_locator_sample;
        [live release];
        before=[NSData dataWithContentsOfFile:testPath];
        for(NSDictionary *bad in @[@{@"invertCommandWheel":@1},@{@"wheelZoomDirection":@"bad"},@{@"wheelZoomDirection":@1},@{@"mouseApps":@[@"bad id"]},@{@"mouseApps":@[@1]},@{@"mouseApps":@"bad"},@{zoom:@4},@{delay:@YES},@{highlight:@1},@{@"displays.unknown.wheelGain":@1},@{@"border.radius":@41}]) {
            assert(![editor savePreferences:(@{@"settings":bad,@"shortcuts":@{}}) path:testPath]);
            assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        }
        assert(![editor savePreferences:(@{@"settings":@{zoom:@1},@"shortcuts":@{},@"originals":@{zoom:@2}}) path:testPath]);
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        assert([editor savePreferences:(@{@"settings":@{@"keyboardMode":@YES,zoom:NSNull.null,@"border.enabled":NSNull.null},
                                          @"shortcuts":@{@"redo":NSNull.null},@"originals":@{zoom:@1.8}}) path:testPath]);
        assert([configReader reload:NULL]); live=[configReader copySnapshot];
        assert(live.motionStrength==0 && live.autofocusMode==TanaAutofocusOff && ![live hasValueAt:@"border.enabled"]);
        assert(tana_display_number(live,first,@"wheelGain",1)==1.2 && tana_display_number(live,second,@"edgePanDelay",.18)==.7);
        assert(!tana_display_indicator(live,first)); [live release];
        assert(![editor savePreferences:(@{@"settings":@{@"motionStrength":@1},@"shortcuts":@{}}) path:testPath]);
        assert([editor savePreferences:(@{@"settings":@{@"keyboardMode":@NO},@"shortcuts":@{}}) path:testPath]);
        assert([configReader reload:NULL]); live=[configReader copySnapshot];
        assert(live.motionStrength==.8 && live.autofocusMode==TanaAutofocusAfterScroll); [live release];
        /* All settings writers must follow a valid link and refuse a dangling one. */
        NSString *target=[testDir stringByAppendingPathComponent:@"target.json"];
        [NSFileManager.defaultManager removeItemAtPath:testPath error:NULL];
        assert([@"{\"settings\":{},\"shortcuts\":{}}" writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(symlink("target.json",testPath.fileSystemRepresentation)==0);
        NSError *prepareError=nil; assert(tana_prepare_configuration(testPath,&prepareError));
        assert(([editor savePreferences:@{@"settings":@{@"autoCenter":@NO,@"autoCenterDistance":@400},@"shortcuts":@{}} path:testPath]));
        struct stat linkStat; assert(lstat(testPath.fileSystemRepresentation,&linkStat)==0 && S_ISLNK(linkStat.st_mode));
        NSDictionary *linked=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:target] options:0 error:NULL];
        assert(![linked[@"settings"][@"autoCenter"] boolValue] && [linked[@"settings"][@"autoCenterDistance"] intValue]==400);
        assert([editor applyStyle:YES path:testPath]);
        assert(lstat(testPath.fileSystemRepresentation,&linkStat)==0 && S_ISLNK(linkStat.st_mode));
        [NSFileManager.defaultManager removeItemAtPath:target error:NULL];
        assert(!tana_prepare_configuration(testPath,&prepareError));
        assert(![editor applyStyle:NO path:testPath]);
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{}} path:testPath]));
        assert(lstat(testPath.fileSystemRepresentation,&linkStat)==0 && S_ISLNK(linkStat.st_mode));
        [NSFileManager.defaultManager removeItemAtPath:testPath error:NULL];
        assert([@"{\"settings\":{},\"exec\":{\"ctrl+alt+k\":\"true\"},\"jump\":{\"ctrl+alt+j\":\"com.a\"}}" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        before=[NSData dataWithContentsOfFile:testPath];
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"ctrl+alt+k"}} path:testPath]));
        assert((![editor savePreferences:@{@"settings":@{},@"shortcuts":@{@"redo":@"ctrl+alt+j"}} path:testPath]));
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        assert((![editor savePreferences:@{@"settings":@{@"autoCenterDistance":@19},@"shortcuts":@{}} path:testPath]));
        assert((![editor savePreferences:@{@"settings":@{@"autoCenter":@1},@"shortcuts":@{}} path:testPath]));
        assert([before isEqual:[NSData dataWithContentsOfFile:testPath]]);
        [@"{bad" writeToFile:testPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [editor savePreferences:@{@"settings":@{},@"shortcuts":@{}} path:testPath];
        assert([[NSString stringWithContentsOfFile:testPath encoding:NSUTF8StringEncoding error:NULL] isEqual:@"{bad"]);
        [NSFileManager.defaultManager removeItemAtPath:testDir error:NULL];
        __block unsigned polls=0;
        /* 1,200 half-second ticks model ten minutes locked: the former
         * 120-second deadline would leave this launch stuck in setup. */
        tana_startup_wait_for_unlock(^BOOL { return polls>=1200; },^{ ++polls; });
        assert(polls==1200);
        tana_startup_wait_for_unlock(^BOOL { return YES; },^{ assert(!"already-unlocked startup must not wait"); });
        assert(getuid()!=0); // This test never runs privileged installation.
        assert(tana_install_helper("501")==1);
        assert([tana_shell_quote(@"a'b $HOME `pwd`") isEqual:@"'a'\\''b $HOME `pwd`'"]);
        NSMutableDictionary *ready=[@{@"accessibility":@YES,@"backend":@YES,@"sessionUnlocked":@YES,@"separateSpaces":@YES,@"normalDesktop":@YES,@"otherManagerPID":@0} mutableCopy];
        assert(tana_setup_can_start(ready));
        for(NSString *key in @[@"accessibility",@"backend",@"sessionUnlocked",@"separateSpaces",@"normalDesktop"]) {
            ready[key]=@NO; assert(!tana_setup_can_start(ready)); ready[key]=@YES;
        }
        ready[@"otherManagerPID"]=@123; assert(!tana_setup_can_start(ready)); [ready release];
        NSDictionary *original=@{@"settings":@{@"gaps":@{@"inner":@17}},@"shortcuts":@{@"left":@"cmd+l"},@"appRules":@{@"com.example.App":@{@"floating":@YES}}};
        NSDictionary *modified=tana_accessible_configuration(original);
        assert([modified[@"settings"][@"autofocus"] isEqual:@"off"]);
        assert([modified[@"settings"][@"gaps"] isEqual:original[@"settings"][@"gaps"]]);
        assert([modified[@"appRules"] isEqual:original[@"appRules"]]);
        assert([modified[@"shortcuts"][@"left"] isEqual:@"cmd+l"]);
        assert(!original[@"settings"][@"motionStrength"]);
        /* Keyboard mode is marked explicitly and turning it off restores
         * the focus choice and shortcuts it replaced. */
        NSDictionary *mine=@{@"settings":@{@"autofocus":@"after-scroll",@"gaps":@{@"inner":@17}},@"shortcuts":@{@"close":@"cmd+w"}};
        NSDictionary *keyboard=tana_accessible_configuration(mine);
        assert(tana_keyboard_mode(keyboard) && !tana_keyboard_mode(mine) && !tana_keyboard_mode(original));
        assert([tana_accessible_configuration(keyboard)[@"settings"][@"keyboardModeRestore"] isEqual:keyboard[@"settings"][@"keyboardModeRestore"]]);
        NSDictionary *restored=tana_trackpad_configuration(keyboard);
        assert(!tana_keyboard_mode(restored) && !restored[@"settings"][@"keyboardModeRestore"]);
        assert([restored[@"settings"][@"autofocus"] isEqual:@"after-scroll"] && !restored[@"settings"][@"motionStrength"]);
        assert([restored[@"shortcuts"][@"close"] isEqual:@"cmd+w"] && !restored[@"shortcuts"][@"commands"]);
        assert([restored[@"settings"][@"gaps"] isEqual:mine[@"settings"][@"gaps"]]);
        NSMutableDictionary *custom=tana_accessible_configuration(mine);
        custom[@"settings"][@"motionStrength"]=@.65;
        custom[@"shortcuts"][@"close"]=@"alt+cmd+q";
        assert(!tana_keyboard_manages(custom,@"motionStrength",NO) && tana_keyboard_manages(custom,@"autofocus",NO));
        NSDictionary *withoutProfile=tana_trackpad_configuration(custom);
        assert([withoutProfile[@"settings"][@"motionStrength"] isEqual:@.65]);
        assert([withoutProfile[@"shortcuts"][@"close"] isEqual:@"alt+cmd+q"]);
        NSString *folder=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *config=[folder stringByAppendingPathComponent:@"config.json"];
        [[NSJSONSerialization dataWithJSONObject:modified options:0 error:NULL] writeToFile:config atomically:YES];
        TanaConfig *reader=[[[TanaConfig alloc] initWithPath:config defaultShortcuts:@{@"float":@"cmd+space",@"float-alt":@"alt+cmd+space",@"commands":@"ctrl+alt+p",@"close":@"cmd+q"}] autorelease];
        assert([reader reload:NULL]); TanaConfigSnapshot *snapshot=[reader copySnapshot];
        assert(snapshot.autofocusMode==TanaAutofocusOff && snapshot.motionStrength==0);
        assert(snapshot.shortcutConflicts.count==0); [snapshot release];
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        NSMutableDictionary *fresh=[@{@"inApplications":@NO,@"accessibility":@NO,@"backend":@NO,@"sip":@NO,@"arm64e":@NO,@"bootArgsPending":@NO,
            @"separateSpaces":@YES,@"otherManagerPID":@0,@"normalDesktop":@YES,@"sessionUnlocked":@YES} mutableCopy];
        assert([tana_setup_missing(fresh) isEqual:(@[@"move",@"accessibility",@"recovery",@"bootArgs",@"helper"])]);
        fresh[@"inApplications"]=@YES; fresh[@"accessibility"]=@YES; fresh[@"sip"]=@YES; fresh[@"bootArgsPending"]=@YES;
        assert([tana_setup_missing(fresh) isEqual:(@[@"restart",@"helper"])]);
        fresh[@"arm64e"]=@YES; fresh[@"separateSpaces"]=@NO; fresh[@"otherManagerPID"]=@42;
        assert([tana_setup_missing(fresh) isEqual:(@[@"helper",@"spaces",@"otherManager"])]);
        fresh[@"backend"]=@YES; fresh[@"sip"]=@NO; fresh[@"arm64e"]=@NO; // a connected helper needs no security steps
        fresh[@"separateSpaces"]=@YES; fresh[@"otherManagerPID"]=@0;
        assert(tana_setup_missing(fresh).count==0); [fresh release];
        assert(tana_in_applications(@"/Applications/Tana2D.app") && tana_in_applications(@"/Users/x/build/tana2d"));
        assert(!tana_in_applications(@"/Volumes/Tana2D/Tana2D.app") && !tana_in_applications(@"/private/var/folders/x/AppTranslocation/y/d/Tana2D.app"));
        assert(tana_enable_arm64e_boot_arg()==1); // refuses without root
        [NSApplication sharedApplication];
        TanaSetup *setup=[TanaSetup shared]; [setup showForStartup:NO preview:YES];
        assert([setup.window.title isEqual:@"Tana2D Setup & Settings"]);
        NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:15];
        while(!setup.loaded && deadline.timeIntervalSinceNow>0) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(setup.loaded); // the page loaded and reached the native bridge
        NSDictionary *state=[setup state];
        assert([state[@"preview"] boolValue] && ![state[@"startup"] boolValue] && [state[@"missing"] isKindOfClass:NSArray.class]);
        /* Preview never performs an action, even one sent by the page. */
        __block BOOL evaluated=NO;
        [setup.web evaluateJavaScript:@"send('installHelper'); send('start'); send('recording',true); send('recording',0); send('recording',{}); 1"
            completionHandler:^(id r,NSError *e){ assert(!e && [r intValue]==1); evaluated=YES; }];
        while(!evaluated && deadline.timeIntervalSinceNow>0) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.3]];
        assert(evaluated && setup.recording && !setup.busy && !setup.accepted && [setup.message hasPrefix:@"Preview only"]);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
        __block BOOL shot=NO;
        [setup.web takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image,NSError *e){
            (void)e; NSBitmapImageRep *rep=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@"build/setup-preview.png" atomically:YES]; shot=YES; }];
        while(!shot && deadline.timeIntervalSinceNow>0) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(shot);
        // A real failed main-page load must release the shortcut recorder.
        NSURL *missing=[expectedPage.URLByDeletingLastPathComponent URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        setup.pageURL=missing;
        setup.pageLoad=[setup.web loadFileURL:missing allowingReadAccessToURL:missing.URLByDeletingLastPathComponent];
        WKNavigation *failed=[[setup.pageLoad retain] autorelease];
        deadline=[NSDate dateWithTimeIntervalSinceNow:3];
        while(!setup.web.hidden && deadline.timeIntervalSinceNow>0)
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(setup.web.hidden && !setup.recording && !setup.loaded && !setup.pageURL);
        NSButton *retry=(NSButton *)setup.loadFailure.arrangedSubviews.lastObject;
        assert([retry isKindOfClass:NSButton.class] && [retry.title isEqual:@"Try Again"]);
        NSView *content=setup.window.contentView;
        [content layoutSubtreeIfNeeded];
        assert(!CGRectIsEmpty(setup.loadFailure.frame) && CGRectContainsRect(content.bounds,setup.loadFailure.frame));
        for(NSView *child in setup.loadFailure.arrangedSubviews)
            assert(!CGRectIsEmpty(child.frame) && CGRectContainsRect(content.bounds,[child convertRect:child.bounds toView:content]));
        NSBitmapImageRep *fallback=[content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [content cacheDisplayInRect:content.bounds toBitmapImageRep:fallback];
        [[fallback representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@"build/setup-retry.png" atomically:YES];
        [retry performClick:nil];
        assert(setup.pageLoad && setup.pageLoad!=failed);
        [setup webView:setup.web didFailNavigation:failed withError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
        deadline=[NSDate dateWithTimeIntervalSinceNow:10];
        while(!setup.loaded && deadline.timeIntervalSinceNow>0)
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(setup.loaded && !setup.web.hidden && !setup.loadFailure && !setup.recording && [setup.pageURL isEqual:expectedPage]);
        // A document that never reaches the script bridge also has a way out.
        setup.loaded=NO; setup.loadDeadline=NSProcessInfo.processInfo.systemUptime-1;
        [setup refresh:nil];
        assert(setup.loadFailure && setup.web.hidden && !setup.pageURL);
        [setup close:nil];
        (void)tana_installed_desktop_preferences;
        (void)tana_prepare_startup;
        puts("setup policy, step order, preferences, and setup page tests passed");
    }
    return 0;
}
