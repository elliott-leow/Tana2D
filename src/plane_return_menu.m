/* An event tap cannot give an app a keystroke and later find out whether
 * the app used it. Read only menu shortcut metadata ahead of time instead.
 * An incomplete menu, or one still being read, leaves the key with the app. */
#import <Carbon/Carbon.h>

typedef enum { HWM_RETURN_UNKNOWN, HWM_RETURN_FREE, HWM_RETURN_CLAIMED } HWMReturnMenu;

static bool hwm_menu_claims_return(id character,id key,id glyph,id modifiers)
{
    // AX reports Command as zero. NoCommand has its own nonzero bit.
    return [modifiers isEqual:@(kAXMenuItemModifierNone)] &&
        ([character isEqual:@"\r"] || [character isEqual:@"\003"] ||
         [key isEqual:@36] || [key isEqual:@76] ||
         [glyph isEqual:@(kMenuReturnGlyph)] || [glyph isEqual:@(kMenuEnterGlyph)]);
}

static bool hwm_menu_complete(NSArray *values)
{
    if(values.count!=5) return false;
    for(id value in values) {
        if(CFGetTypeID((CFTypeRef)value)!=AXValueGetTypeID()) continue;
        AXError error;
        if(!AXValueGetValue((AXValueRef)value,kAXValueAXErrorType,&error) ||
           (error!=kAXErrorAttributeUnsupported && error!=kAXErrorNoValue)) return false;
    }
    return true;
}

static HWMReturnMenu hwm_read_return_menu(AXUIElementRef item,CFArrayRef attributes,
                                          unsigned depth,unsigned *budget,double deadline)
{
    if(depth>12 || !*budget || NSProcessInfo.processInfo.systemUptime>=deadline) return HWM_RETURN_UNKNOWN;
    --*budget;
    AXUIElementSetMessagingTimeout(item,.08);
    CFArrayRef values=NULL;
    if(AXUIElementCopyMultipleAttributeValues(item,attributes,0,&values)!=kAXErrorSuccess || !values)
        return HWM_RETURN_UNKNOWN;
    NSArray *v=(NSArray *)values;
    HWMReturnMenu result=HWM_RETURN_FREE;
    if(!hwm_menu_complete(v)) result=HWM_RETURN_UNKNOWN;
    // A disabled command may become enabled while editing the same document.
    else if(hwm_menu_claims_return(v[0],v[1],v[2],v[3])) result=HWM_RETURN_CLAIMED;
    else if([v[4] isKindOfClass:NSArray.class]) {
        if(!depth && ![v[4] count]) result=HWM_RETURN_UNKNOWN;
        for(id child in v[4]) {
            if(CFGetTypeID((CFTypeRef)child)!=AXUIElementGetTypeID()) { result=HWM_RETURN_UNKNOWN; break; }
            result=hwm_read_return_menu((AXUIElementRef)child,attributes,depth+1,budget,deadline);
            if(result!=HWM_RETURN_FREE) break;
        }
    } else if(!depth) result=HWM_RETURN_UNKNOWN;
    CFRelease(values);
    return result;
}

static HWMReturnMenu hwm_app_return_menu(pid_t pid)
{
    AXUIElementRef app=AXUIElementCreateApplication(pid);
    if(!app) return HWM_RETURN_UNKNOWN;
    AXUIElementSetMessagingTimeout(app,.08);
    CFTypeRef bar=NULL;
    HWMReturnMenu result=HWM_RETURN_UNKNOWN;
    if(AXUIElementCopyAttributeValue(app,kAXMenuBarAttribute,&bar)==kAXErrorSuccess && bar) {
        NSArray *attrs=@[(id)kAXMenuItemCmdCharAttribute,(id)kAXMenuItemCmdVirtualKeyAttribute,
                         (id)kAXMenuItemCmdGlyphAttribute,(id)kAXMenuItemCmdModifiersAttribute,(id)kAXChildrenAttribute];
        unsigned budget=1024;
        if(CFGetTypeID(bar)==AXUIElementGetTypeID())
            result=hwm_read_return_menu((AXUIElementRef)bar,(CFArrayRef)attrs,0,&budget,NSProcessInfo.processInfo.systemUptime+.45);
        CFRelease(bar);
    }
    CFRelease(app);
    return result;
}

/* Web pages and editors can consume Return without publishing a menu item.
 * Keep their built-in bindings, including page breaks in Google Docs. */
static bool hwm_return_browser(NSString *bundle)
{
    static NSSet *reserved;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        reserved=[[NSSet alloc] initWithArray:@[
            @"com.apple.safari",@"com.apple.safaritechnologypreview",@"org.mozilla.firefox",
            @"org.mozilla.nightly",@"org.mozilla.firefoxdeveloperedition",@"com.google.chrome",
            @"org.chromium.chromium",@"com.microsoft.edgemac",@"com.brave.browser",@"company.thebrowser.browser",
            @"company.thebrowser.dia",@"com.vivaldi.vivaldi",@"com.operasoftware.opera",@"app.zen-browser.zen",
            @"org.mozilla.firefoxbeta",@"com.duckduckgo.macos.browser",@"com.sigmaos.sigmaos"]];
    });
    NSString *identifier=bundle.lowercaseString;
    return identifier.length && ([reserved containsObject:identifier] ||
        [identifier hasPrefix:@"com.google.chrome."] || [identifier hasPrefix:@"com.apple.safari.webapp."] ||
        [identifier hasPrefix:@"com.microsoft.edgemac."] || [identifier hasPrefix:@"com.brave.browser."]);
}

static bool hwm_app_reserves_return(NSString *bundle)
{
    static NSSet *reserved;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        reserved=[[NSSet alloc] initWithArray:@[
            @"com.apple.mail",@"com.microsoft.outlook",@"com.tinyspeck.slackmacgap",@"com.apple.ichat",
            @"com.microsoft.vscode",@"com.microsoft.vscodeinsiders",@"com.todesktop.230313mzl4w4u92",
            @"com.apple.dt.xcode",@"com.sublimetext.4",@"dev.zed.zed"]];
    });
    NSString *identifier=bundle.lowercaseString;
    return !identifier.length || hwm_return_browser(identifier) || [reserved containsObject:identifier] ||
        [identifier hasPrefix:@"com.jetbrains."];
}

static bool hwm_return_listed(TanaConfigSnapshot *snapshot,NSString *key,NSString *bundle)
{
    id list=[snapshot valueAt:key];
    if([list isKindOfClass:NSArray.class]) for(id app in list)
        if([app isKindOfClass:NSString.class] && [app caseInsensitiveCompare:bundle]==NSOrderedSame) return true;
    return false;
}

/* NSRunningApplication identifies a particular launch, even after PID reuse.
 * NSCache is thread-safe and bounded. The tap never waits for Accessibility. */
static NSCache *hwm_return_menus(void)
{
    static NSCache *menus;
    static dispatch_once_t once;
    dispatch_once(&once,^{ menus=[NSCache new]; menus.countLimit=64; });
    return menus;
}

static HWMReturnMenu hwm_return_cached(NSArray *entry,double now)
{
    return entry && now<[entry[1] doubleValue] ? [entry[0] intValue] : HWM_RETURN_UNKNOWN;
}

static bool hwm_auto_terminal(TanaConfigSnapshot *snapshot)
{
    // Respect a previous opt-out until the user explicitly enables it in apps.
    return [snapshot boolAt:@"autoTerminal" fallback:snapshot.shortcuts[@"terminal"]!=nil &&
            [snapshot boolAt:@"desktopTerminal" fallback:YES]];
}

static dispatch_queue_t hwm_return_queue;
static unsigned hwm_return_generation; // main thread
static void hwm_return_prepare(NSRunningApplication *app,unsigned generation,unsigned retry)
{
    if(generation!=hwm_return_generation || app.terminated || !app.active) return;
    NSArray *entry=[hwm_return_menus() objectForKey:app];
    double remaining=[entry[1] doubleValue]-NSProcessInfo.processInfo.systemUptime;
    // Refresh just before expiry. One chain per foreground app, cancelled
    // on a focus or settings change. Never poll applications in the background.
    if(remaining>5) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)((remaining-5)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            hwm_return_prepare(app,generation,1);
        });
        return;
    }
    dispatch_async(hwm_return_queue,^{ @autoreleasepool {
        if(app.terminated || !app.active) return;
        HWMReturnMenu menu=hwm_app_return_menu(app.processIdentifier);
        dispatch_async(dispatch_get_main_queue(),^{
            if(generation!=hwm_return_generation || app.terminated || !app.active) return;
            double lifetime=menu==HWM_RETURN_UNKNOWN ? 0 : 35;
            [hwm_return_menus() setObject:@[@(menu),@(NSProcessInfo.processInfo.systemUptime+lifetime)] forKey:app];
            unsigned delay=menu==HWM_RETURN_UNKNOWN ? retry : 30;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                hwm_return_prepare(app,generation,menu==HWM_RETURN_UNKNOWN ? MIN(30u,2*retry) : 1);
            });
        });
    }});
}

static void hwm_return_menu_refresh(void)
{
    if(!hwm_return_queue) return;
    unsigned generation=++hwm_return_generation;
    NSRunningApplication *app=NSWorkspace.sharedWorkspace.frontmostApplication;
    NSString *bundle=app.bundleIdentifier;
    if(!app || app.processIdentifier==getpid() || app.activationPolicy!=NSApplicationActivationPolicyRegular ||
       hwm_app_reserves_return(bundle)) return;
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    bool automatic=hwm_auto_terminal(snapshot) && !hwm_return_listed(snapshot,@"terminalApps",bundle) &&
                   !hwm_return_listed(snapshot,@"appReturnApps",bundle);
    [snapshot release];
    if(automatic) hwm_return_prepare(app,generation,1);
}

static void hwm_return_menu_begin(void)
{
    hwm_return_queue=dispatch_queue_create("Tana2D.return-menu",DISPATCH_QUEUE_SERIAL);
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note;
            hwm_return_menu_refresh();
        }];
    hwm_return_menu_refresh();
}

static bool hwm_return_opens_terminal(TanaConfigSnapshot *snapshot,NSString *bundle,HWMReturnMenu menu,bool knownPage)
{
    if(!bundle.length || hwm_return_listed(snapshot,@"appReturnApps",bundle)) return false;
    if(hwm_return_listed(snapshot,@"terminalApps",bundle)) return true;
    if(!hwm_auto_terminal(snapshot)) return false;
    // Firefox skips the menu scan like other browsers. Only use its shortcut
    // after the focused tab has a fresh title and has passed the Docs check.
    if([bundle caseInsensitiveCompare:@"org.mozilla.firefox"]==NSOrderedSame)
        return knownPage && menu!=HWM_RETURN_CLAIMED;
    return !hwm_app_reserves_return(bundle) && menu==HWM_RETURN_FREE;
}

static bool hwm_focused_app_terminal(TanaConfigSnapshot *snapshot,bool knownPage)
{
    NSRunningApplication *app=NSWorkspace.sharedWorkspace.frontmostApplication;
    if(!app || app.terminated || app.processIdentifier==getpid() ||
       app.activationPolicy!=NSApplicationActivationPolicyRegular) return false;
    NSArray *cached=[hwm_return_menus() objectForKey:app];
    return hwm_return_opens_terminal(snapshot,app.bundleIdentifier,hwm_return_cached(cached,NSProcessInfo.processInfo.systemUptime),knownPage);
}
