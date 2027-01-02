#import <Cocoa/Cocoa.h>
#import <assert.h>
#import <sys/stat.h>
#import <unistd.h>
#import "../src/tana_config.h"
#import "../src/plane_shortcuts.h"

static NSString *test_path(void) { NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo].globallyUniqueString stringByAppendingString:@".tana2d-config"]]; return [directory stringByAppendingPathComponent:@"config.json"]; }
static void write_text(NSString *path, NSString *text) { assert([[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL]); assert([text dataUsingEncoding:NSUTF8StringEncoding]); assert([[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:YES]); }
static NSDictionary *defaults(void) { return @{ @"toggle-strip": @"ctrl+alt+t", @"focus-left": @"ctrl+alt+left", @"focus-right": @"ctrl+alt+right" }; }
static void test_defaults(void) { NSString *path=test_path(); TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot]; assert(s.motionStrength==1 && !s.showStripMap && s.autofocusMode==TanaAutofocusOff && [s.stripWidths count]==4); assert([[s actionForKeyCode:17 modifiers:(NSEventModifierFlagControl|NSEventModifierFlagOption)] isEqual:@"toggle-strip"]); [s release]; }
static void test_malformed_is_atomic(void) { NSString *path=test_path(); write_text(path,@"{\"settings\":{\"motionStrength\":0.2}}"); TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]); write_text(path,@"{ bad json"); NSError *error=nil; assert(![config reload:&error] && error); TanaConfigSnapshot *s=[config copySnapshot]; assert(s.motionStrength==.2); [s release]; [[NSFileManager defaultManager] removeItemAtPath:path error:NULL]; }
static void test_duplicates_and_invalid_numbers(void) { NSString *path=test_path(); write_text(path,@"{\"settings\":{\"motionStrength\":2,\"stripWidths\":[0,-1,1.2]},\"shortcuts\":{\"focus-left\":\"ctrl+alt+t\"}}"); TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot]; assert(s.motionStrength==1 && [s.stripWidths count]==4); assert([[s.shortcutConflicts objectAtIndex:0] isEqual:@"toggle-strip"]); assert([[s actionForKeyCode:17 modifiers:(NSEventModifierFlagControl|NSEventModifierFlagOption)] isEqual:@"focus-left"]); [s release]; [[NSFileManager defaultManager] removeItemAtPath:path error:NULL]; }
static void test_wrong_types_are_ignored(void) { NSString *path=test_path(); write_text(path,@"{\"settings\":{\"motionStrength\":true,\"autofocus\":5,\"showStripMap\":\"yes\",\"stripWidths\":\"bad\"},\"shortcuts\":{\"x\":\"keycode:garbage\",\"y\":\"keycode:128\"},\"appRules\":{\"com.example.App\":{\"floating\":true}}}"); TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot]; assert(s.motionStrength==1 && !s.showStripMap && s.autofocusMode==TanaAutofocusOff && [s.stripWidths count]==4); assert(![s.shortcuts objectForKey:@"x"] && ![s.shortcuts objectForKey:@"y"]); TanaAppRule *rule=[s ruleForBundleIdentifier:@"com.example.App"]; assert(rule && rule.width==0 && rule.floating); [s release]; [[NSFileManager defaultManager] removeItemAtPath:[path stringByDeletingLastPathComponent] error:NULL]; }
static void test_persistence(void) { NSString *path=test_path(); TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config rememberRuleForBundleIdentifier:@"com.example.App" width:720 floating:YES openBesideCurrent:NO error:NULL]); NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL]; assert(([attrs filePosixPermissions] & 0777)==0600); NSDictionary *dirAttrs=[[NSFileManager defaultManager] attributesOfItemAtPath:[path stringByDeletingLastPathComponent] error:NULL]; assert(([dirAttrs filePosixPermissions] & 0777)==0700); TanaConfig *again=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([again reload:NULL]); TanaConfigSnapshot *s=[again copySnapshot]; TanaAppRule *rule=[s ruleForBundleIdentifier:@"com.example.App"]; assert(rule && rule.width==720 && !rule.widthIsFraction && rule.floating && !rule.openBesideCurrent); [s release]; assert([again rememberRuleForBundleIdentifier:@"com.example.Floating" width:0 floating:YES openBesideCurrent:YES error:NULL]); s=[again copySnapshot]; rule=[s ruleForBundleIdentifier:@"com.example.Floating"]; assert(rule && rule.width==0 && rule.floating); [s release]; [[NSFileManager defaultManager] removeItemAtPath:path error:NULL]; [[NSFileManager defaultManager] removeItemAtPath:[path stringByDeletingLastPathComponent] error:NULL]; }
static void test_extended_settings(void) {
    NSString *path=test_path();
    write_text(path,@"{\"settings\":{\"mod\":\"ctrl+alt\",\"gaps\":{\"inner\":20,\"top\":\"x\"},\"border\":{\"enabled\":true,\"active\":\"#ff8800\"},\"snap\":\"none\"},\"shortcuts\":{\"focus-left\":\"mod+h\",\"focus-right\":\"mod+nonsense\"},\"exec\":{\"mod+e\":\"open -a Finder\",\"bad+key\":\"true\",\"mod+x\":5}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]);
    TanaConfigSnapshot *s=[config copySnapshot]; NSUInteger mod=NSEventModifierFlagControl|NSEventModifierFlagOption;
    assert([[s actionForKeyCode:4 modifiers:mod] isEqual:@"focus-left"]);
    /* An unreadable override keeps the default binding and is reported. */
    assert([[s actionForKeyCode:124 modifiers:mod] isEqual:@"focus-right"]);
    assert([[s actionForKeyCode:14 modifiers:mod] isEqual:@"exec:open -a Finder"]);
    assert([s.diagnostics count]==3);
    assert([s numberAt:@"gaps.inner" fallback:12 minimum:0 maximum:200]==20);
    assert([s numberAt:@"gaps.top" fallback:14 minimum:0 maximum:200]==14);
    assert([s numberAt:@"gaps.inner" fallback:12 minimum:0 maximum:10]==12);
    assert([s boolAt:@"border.enabled" fallback:NO] && ![s hasValueAt:@"border.width"] && [s hasValueAt:@"border.enabled"]);
    assert([[s stringAt:@"snap" fallback:@"column"] isEqual:@"none"] && [[s stringAt:@"missing.key" fallback:@"d"] isEqual:@"d"]);
    double c[4]={9,9,9,9};
    assert(TanaParseColor([s stringAt:@"border.active" fallback:nil],c) && c[0]==1 && fabs(c[1]-136/255.0)<1e-9 && c[2]==0 && c[3]==1);
    assert(TanaParseColor(@"#0f08",c) && c[1]==1 && fabs(c[3]-8/15.0)<1e-9);
    assert(!TanaParseColor(@"red",c) && !TanaParseColor(@"#12345",c) && !TanaParseColor(@"#gggggg",c));
    assert([TanaBindingDescription([s.shortcuts objectForKey:@"focus-left"]) isEqual:@"⌃⌥H"]);
    [s release]; [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}
static void test_rules_and_jump(void) {
    NSString *path=test_path();
    write_text(path,@"{\"appRules\":{\"com.a\":{\"width\":0.5},\"com.b\":{\"width\":\"auto\",\"opacity\":5,\"strip\":\"web\"}},"
        "\"windowRules\":[{\"app\":\"com.a\",\"title\":\"^Mini\",\"floating\":true,\"sticky\":true,\"corner\":\"bottom-right\"},"
        "{\"title\":\"Inspector$\",\"tabbed\":true,\"strip\":2},{\"title\":\"(\"},{\"floating\":true}],"
        "\"jump\":{\"ctrl+alt+b\":\"org.mozilla.firefox\",\"ctrl+alt+g\":{\"app\":\"com.g\",\"launch\":\"open -na G\"},\"ctrl+alt+x\":7}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease]; assert([config reload:NULL]);
    TanaConfigSnapshot *s=[config copySnapshot]; NSUInteger mod=NSEventModifierFlagControl|NSEventModifierFlagOption;
    assert(s.hasTitleRules);
    /* An application rule alone: the two properties it has always decided are filled in. */
    NSDictionary *plain=[s propertiesForBundleIdentifier:@"com.a" title:@"Document"];
    assert([plain[@"width"] doubleValue]==.5 && ![plain[@"floating"] boolValue] && [plain[@"openBesideCurrent"] boolValue] && !plain[@"titleMatched"]);
    /* The first matching window rule overlays it. */
    NSDictionary *mini=[s propertiesForBundleIdentifier:@"com.a" title:@"Mini Player"];
    assert([mini[@"floating"] boolValue] && [mini[@"sticky"] boolValue] && [mini[@"corner"] isEqual:@"bottom-right"] && [mini[@"width"] doubleValue]==.5 && [mini[@"titleMatched"] boolValue]);
    /* A rule with no "app" applies to any application; strip numbers are one-based in the file. */
    NSDictionary *inspector=[s propertiesForBundleIdentifier:@"com.z" title:@"Web Inspector"];
    assert([inspector[@"tabbed"] boolValue] && [inspector[@"strip"] intValue]==1);
    assert(![s propertiesForBundleIdentifier:@"com.z" title:@"Other"] && ![s propertiesForBundleIdentifier:@"com.z" title:nil]);
    NSDictionary *named=[s propertiesForBundleIdentifier:@"com.b" title:nil];
    assert([named[@"autoWidth"] boolValue] && [named[@"strip"] isEqual:@"web"] && !named[@"opacity"]);
    assert([[s actionForKeyCode:11 modifiers:mod] isEqual:@"jump:org.mozilla.firefox\t"]);
    assert([[s actionForKeyCode:5 modifiers:mod] isEqual:@"jump:com.g\topen -na G"]);
    /* Bad opacity, bad pattern, a rule naming nothing, and a jump with no application. */
    assert([s.diagnostics count]==4);
    [s release]; [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}
/* The example in the repository is what people copy: it must load without a complaint. */
static void test_example_is_clean(void) {
    /* No defaults: this test's stand-in ones would collide with the example's own bindings. */
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:@"config.example.json" defaultShortcuts:@{}] autorelease]; assert([config reload:NULL]);
    TanaConfigSnapshot *s=[config copySnapshot];
    if([s.diagnostics count]) NSLog(@"%@",s.diagnostics);
    assert([s.diagnostics count]==0 && s.hasTitleRules && [[s propertiesForBundleIdentifier:@"com.apple.Safari" title:nil][@"openBesideCurrent"] boolValue]);
    [s release];
}
static void test_plane_bindings(void) {
    NSString *path=test_path();
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:hwm_default_shortcuts()] autorelease];
    assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot];
    NSUInteger mod=NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagCommand;
    assert(s.shortcutConflicts.count==0);
    assert([[s actionForKeyCode:36 modifiers:mod] isEqual:@"select-window"]);
    assert([[s actionForKeyCode:1 modifiers:mod] isEqual:@"select-window-alt"]);
    assert([[s actionForKeyCode:17 modifiers:mod] isEqual:@"terminal"]);
    assert([[s actionForKeyCode:31 modifiers:mod] isEqual:@"browser"]);
    for(TanaShortcutBinding *binding in s.shortcuts.allValues) {
        // Reserve Command and Command-Shift for apps unless explicitly rebound.
        if(binding.modifiers&NSEventModifierFlagCommand)
            assert(binding.modifiers&(NSEventModifierFlagControl|NSEventModifierFlagOption));
    }
    assert([[s actionForKeyCode:11 modifiers:mod] isEqual:@"view-back"]);
    assert([[s actionForKeyCode:7 modifiers:mod] isEqual:@"maximize"]);
    assert([[s actionForKeyCode:46 modifiers:mod] isEqual:@"mark-window"]);
    assert([[s actionForKeyCode:45 modifiers:mod] isEqual:@"view-forward"]);
    assert([[s actionForKeyCode:14 modifiers:mod|NSEventModifierFlagShift] isEqual:@"tile-marked"]);
    assert([[s actionForKeyCode:46 modifiers:mod|NSEventModifierFlagShift] isEqual:@"clear-marks"]);
    assert([[s actionForKeyCode:2 modifiers:mod] isEqual:@"save-view"]);
    assert([[s actionForKeyCode:38 modifiers:mod] isEqual:@"recall-view"]);
    assert([[s actionForKeyCode:5 modifiers:mod] isEqual:@"group-windows"]);
    assert([[s actionForKeyCode:32 modifiers:mod] isEqual:@"return-window"]);
    assert(![s actionForKeyCode:12 modifiers:NSEventModifierFlagCommand]); /* Cmd-Q */
    assert(![s actionForKeyCode:49 modifiers:NSEventModifierFlagCommand]); /* Spotlight */
    assert(![s actionForKeyCode:36 modifiers:NSEventModifierFlagCommand]);
    assert(![s actionForKeyCode:126 modifiers:NSEventModifierFlagControl]); /* Mission Control */
    /* F11 toggles native fullscreen. The event's Function flag is stripped
     * by the event tap, as for arrows; Control-Command-F stays the app's. */
    assert([[s actionForKeyCode:103 modifiers:0] isEqual:@"fullscreen"]);
    assert([TanaBindingDescription(s.shortcuts[@"fullscreen"]) isEqual:@"F11"]);
    assert(![s actionForKeyCode:3 modifiers:NSEventModifierFlagControl|NSEventModifierFlagCommand]);
    assert(s.autofocusMode==TanaAutofocusOff); [s release];
    write_text(path,@"{\"shortcuts\":{\"fullscreen\":\"fn+f12\",\"commands\":\"shift+f5\"}}");
    assert([config reload:NULL]); s=[config copySnapshot];
    assert([[s actionForKeyCode:111 modifiers:NSEventModifierFlagFunction] isEqual:@"fullscreen"]);
    assert([[s actionForKeyCode:96 modifiers:NSEventModifierFlagShift] isEqual:@"commands"]);
    assert(![s actionForKeyCode:103 modifiers:0] && s.diagnostics.count==0); [s release];
    write_text(path,@"{\"shortcuts\":{\"terminal\":\"cmd+return\"}}");
    assert([config reload:NULL]); s=[config copySnapshot];
    assert([[s actionForKeyCode:36 modifiers:NSEventModifierFlagCommand] isEqual:@"terminal"]);
    assert(![s actionForKeyCode:17 modifiers:mod]);
    [s release];
    NSString *legacy=@"{\"commands\":{\"terminal\":\"old-launcher\",\"browser\":\"old-browser\"},\"settings\":{\"commands\":{\"browser\":\"new-browser\"}}}";
    write_text(path,legacy);
    assert([config reload:NULL]); s=[config copySnapshot];
    assert([[s stringAt:@"commands.terminal" fallback:nil] isEqual:@"old-launcher"]);
    assert([[s stringAt:@"commands.browser" fallback:nil] isEqual:@"new-browser"]);
    assert([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] isEqual:legacy]);
    [s release];
    write_text(path,@"{\"commands\":{\"terminal\":\"old-launcher\"},\"settings\":{\"commands\":{\"terminal\":null}}}");
    assert([config reload:NULL]); s=[config copySnapshot];
    assert(![s stringAt:@"commands.terminal" fallback:nil]);
    [s release]; [[NSFileManager defaultManager] removeItemAtPath:[path stringByDeletingLastPathComponent] error:NULL];
}

static void test_section_validation(void) {
    NSString *path=test_path();
    write_text(path,@"{\"settings\":{\"wheelZoomDirection\":\"reverse\"},\"shortcuts\":{\"toggle-strip\":false}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease];
    assert([config reload:NULL]);
    for(NSString *key in @[@"settings",@"shortcuts",@"exec",@"jump",@"commands",@"appRules",@"windowRules"]) {
        NSString *text=[NSString stringWithFormat:@"{\"%@\":false}",key];
        write_text(path,text);
        NSError *error=nil;
        assert(![config reload:&error] && [error.localizedDescription containsString:key]);
        TanaConfigSnapshot *snapshot=[config copySnapshot];
        assert([[snapshot valueAt:@"wheelZoomDirection"] isEqual:@"reverse"] && !snapshot.shortcuts[@"toggle-strip"]);
        [snapshot release];
        assert(![config setSetting:@YES forKey:@"mouseMode" error:&error] && error);
        assert([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] isEqual:text]);
    }
    write_text(path,@"{\"appRules\":{\"test.app\":{\"width\":1e300}},\"windowRules\":[{\"app\":\"test.app\",\"width\":20001}]}");
    assert([config reload:NULL] && !config.lastError);
    TanaConfigSnapshot *snapshot=[config copySnapshot];
    assert(![snapshot propertiesForBundleIdentifier:@"test.app" title:nil][@"width"]);
    assert([snapshot ruleForBundleIdentifier:@"test.app"].width==0 && snapshot.diagnostics.count==2);
    [snapshot release];
    assert(![config rememberRuleForBundleIdentifier:@"test.app" width:1e300 floating:NO openBesideCurrent:NO error:NULL]);
    [NSFileManager.defaultManager removeItemAtPath:path.stringByDeletingLastPathComponent error:NULL];
}

static void test_regressions(void) {
    NSString *path=test_path();
    write_text(path,@"{\"settings\":{\"mod\":5},\"shortcuts\":{\"toggle-strip\":\"ctrl+typo+t\"},\"exec\":{\"alt+a\":\"true\",\"alt+b\":\"true\"},\"jump\":{\"alt+c\":\"com.a\",\"alt+d\":\"com.a\"}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:defaults()] autorelease];
    assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot];
    assert([[s actionForKeyCode:17 modifiers:NSEventModifierFlagControl|NSEventModifierFlagOption] isEqual:@"toggle-strip"]);
    assert([[s actionForKeyCode:0 modifiers:NSEventModifierFlagOption] isEqual:@"exec:true"]);
    assert([[s actionForKeyCode:11 modifiers:NSEventModifierFlagOption] isEqual:@"exec:true"]);
    assert([[s actionForKeyCode:8 modifiers:NSEventModifierFlagOption] isEqual:@"jump:com.a\t"]);
    assert([[s actionForKeyCode:2 modifiers:NSEventModifierFlagOption] isEqual:@"jump:com.a\t"]);
    assert(s.diagnostics.count==2); [s release];
    write_text(path,@"{\"appRules\":{\"com.a\":{\"width\":\"auto\"},\"com.b\":{\"width\":600}},\"windowRules\":[{\"app\":\"com.a\",\"width\":700},{\"app\":\"com.b\",\"width\":\"auto\"}]}");
    assert([config reload:NULL]); s=[config copySnapshot];
    NSDictionary *a=[s propertiesForBundleIdentifier:@"com.a" title:nil];
    NSDictionary *b=[s propertiesForBundleIdentifier:@"com.b" title:nil];
    assert([a[@"width"] intValue]==700 && !a[@"autoWidth"]);
    assert([b[@"autoWidth"] boolValue] && !b[@"width"]); [s release];
    NSMutableArray *callerApps=[NSMutableArray arrayWithObject:@"com.a"];
    assert([config setSetting:callerApps forKey:@"pinchApps" error:NULL]);
    s=[config copySnapshot]; [callerApps addObject:@"com.b"];
    assert([[s valueAt:@"pinchApps"] isEqual:@[@"com.a"]]); [s release];
    NSString *directory=[path stringByDeletingLastPathComponent];
    assert(chmod([directory fileSystemRepresentation],0755)==0);
    assert([config setSetting:@YES forKey:@"example" error:NULL]);
    assert(([[[NSFileManager defaultManager] attributesOfItemAtPath:directory error:NULL] filePosixPermissions]&0777)==0755);
    for (NSString *bad in @[@"{\"settings\":[]}", @"{\"appRules\":[]}", @"{\"appRules\":{\"com.a\":[]}}"] ) {
        write_text(path,bad); NSError *error=nil;
        BOOL ok=[bad containsString:@"settings"] ? [config setSetting:@YES forKey:@"x" error:&error] : [config rememberRuleForBundleIdentifier:@"com.a" width:10 floating:NO openBesideCurrent:NO error:&error];
        assert(!ok && error && [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] isEqual:bad]);
    }
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    NSString *target=[directory stringByAppendingPathComponent:@"target.json"];
    write_text(target,@"{\"settings\":{\"original\":true}}");
    assert(symlink("target.json",[path fileSystemRepresentation])==0);
    assert([config setSetting:@YES forKey:@"new" error:NULL]);
    struct stat linked; assert(lstat([path fileSystemRepresentation],&linked)==0 && S_ISLNK(linked.st_mode));
    NSDictionary *saved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:target] options:0 error:NULL];
    assert([saved[@"settings"][@"original"] boolValue] && [saved[@"settings"][@"new"] boolValue]);
    [[NSFileManager defaultManager] removeItemAtPath:target error:NULL];

    NSError *error=nil; assert(![config reload:&error] && error && config.lastError);
    error=nil; assert(![config setSetting:@YES forKey:@"x" error:&error] && error);
    struct stat st; assert(lstat([path fileSystemRepresentation],&st)==0 && S_ISLNK(st.st_mode));
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
}

static void test_implicit_function_collisions(void)
{
    NSString *path=test_path();
    /* An explicit override has priority over the default F11 binding. */
    write_text(path,@"{\"shortcuts\":{\"commands\":\"fn+keycode:103\"},\"exec\":{\"f11\":\"true\"},\"jump\":{\"fn+f11\":\"com.a\"}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:hwm_default_shortcuts()] autorelease];
    assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot];
    assert([[s actionForKeyCode:103 modifiers:NSEventModifierFlagFunction] isEqual:@"commands"]);
    assert(![s actionForKeyCode:103 modifiers:0] && [s.shortcutConflicts containsObject:@"fullscreen"]);
    assert(s.diagnostics.count==3); [s release];
    /* On ordinary keys Fn is a real distinction and must stay bindable. */
    write_text(path,@"{\"shortcuts\":{\"one\":\"cmd+a\",\"two\":\"cmd+fn+keycode:0\"}}");
    assert([config reload:NULL]); s=[config copySnapshot];
    assert([[s actionForKeyCode:0 modifiers:NSEventModifierFlagCommand] isEqual:@"one"]);
    assert([[s actionForKeyCode:0 modifiers:NSEventModifierFlagCommand|NSEventModifierFlagFunction] isEqual:@"two"]);
    [s release]; [[NSFileManager defaultManager] removeItemAtPath:[path stringByDeletingLastPathComponent] error:NULL];
}

static void test_invalid_and_duplicate_override_fallback(void)
{
    NSString *path=test_path();
    NSDictionary *bindings=@{@"a":@"ctrl+a",@"b":@"ctrl+b",@"c":@"ctrl+c"};
    write_text(path,@"{\"shortcuts\":{\"a\":\"alt+x\",\"b\":\"alt+x\",\"c\":0}}");
    TanaConfig *config=[[[TanaConfig alloc] initWithPath:path defaultShortcuts:bindings] autorelease];
    assert([config reload:NULL]); TanaConfigSnapshot *s=[config copySnapshot];
    assert([[s actionForKeyCode:7 modifiers:NSEventModifierFlagOption] isEqual:@"a"]);
    assert([[s actionForKeyCode:11 modifiers:NSEventModifierFlagControl] isEqual:@"b"]);
    assert([[s actionForKeyCode:8 modifiers:NSEventModifierFlagControl] isEqual:@"c"]);
    assert([s.shortcutConflicts containsObject:@"b"] && s.diagnostics.count==2); [s release];
    write_text(path,@"{\"shortcuts\":{\"c\":false}}");
    assert([config reload:NULL]); s=[config copySnapshot];
    assert(![s actionForKeyCode:8 modifiers:NSEventModifierFlagControl]); [s release];
    [[NSFileManager defaultManager] removeItemAtPath:[path stringByDeletingLastPathComponent] error:NULL];
}

// A settings save can block on disk. The event tap must still get the last
// complete snapshot, and a snapshot it already owns must remain usable.
@interface TanaConfig (DiskRead)
- (NSMutableDictionary *)copyDocumentOnDisk:(NSError **)error;
@end
@interface PausedSaveConfig : TanaConfig {
@public dispatch_semaphore_t started, resume;
}
@end
@implementation PausedSaveConfig
- (NSMutableDictionary *)copyDocumentOnDisk:(NSError **)error
{
    dispatch_semaphore_signal(started);
    dispatch_semaphore_wait(resume,DISPATCH_TIME_FOREVER);
    return [super copyDocumentOnDisk:error];
}
@end

static void test_reader_during_save(void)
{
    NSString *path=test_path();
    PausedSaveConfig *config=[[PausedSaveConfig alloc] initWithPath:path defaultShortcuts:hwm_default_shortcuts()];
    config->started=dispatch_semaphore_create(0);
    config->resume=dispatch_semaphore_create(0);
    dispatch_group_t writes=dispatch_group_create();
    dispatch_queue_t queue=dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0);
    dispatch_group_async(writes,queue,^{ @autoreleasepool {
        assert([config setSetting:@YES forKey:@"mouseMode" error:NULL]);
    }});
    assert(!dispatch_semaphore_wait(config->started,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
    dispatch_semaphore_t read=dispatch_semaphore_create(0);
    __block TanaConfigSnapshot *prior=nil;
    dispatch_async(queue,^{ @autoreleasepool {
        prior=[config copySnapshot];
        dispatch_semaphore_signal(read);
    }});
    long blocked=dispatch_semaphore_wait(read,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
    dispatch_semaphore_signal(config->resume);
    assert(!dispatch_group_wait(writes,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)));
    assert(!blocked);
    TanaConfigSnapshot *current=[config copySnapshot];
    assert([current boolAt:@"mouseMode" fallback:NO]);
    assert(![prior hasValueAt:@"mouseMode"]);
    for(TanaShortcutBinding *binding in prior.shortcuts.allValues) {
        assert([[prior actionForKeyCode:binding.keyCode modifiers:binding.modifiers|NSEventModifierFlagCapsLock] isEqual:binding.action]);
        assert([[current actionForKeyCode:binding.keyCode modifiers:binding.modifiers|NSEventModifierFlagNumericPad] isEqual:binding.action]);
    }
    [current release]; [prior release];
    dispatch_release(read); dispatch_release(writes);
    dispatch_release(config->started); dispatch_release(config->resume);
    [config release];
    [[NSFileManager defaultManager] removeItemAtPath:path.stringByDeletingLastPathComponent error:NULL];
}

int main(void) { @autoreleasepool { test_section_validation(); test_reader_during_save(); test_invalid_and_duplicate_override_fallback(); test_implicit_function_collisions(); test_regressions(); test_plane_bindings(); test_rules_and_jump(); test_example_is_clean(); test_defaults(); test_malformed_is_atomic(); test_duplicates_and_invalid_numbers(); test_wrong_types_are_ignored(); test_persistence(); test_extended_settings(); puts("tana_config_test: OK"); } return 0; }
