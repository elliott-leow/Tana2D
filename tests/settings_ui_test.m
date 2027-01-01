/* Real WebKit, offscreen, with the page's mock configuration. Never operates
 * the window manager, changes the login item, or edits user preferences. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
static WKWebView *web;
static void spin(void) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.015]]; }
static id evaluate(NSString *js)
{
    __block BOOL done=NO;
    __block id value;
    [web evaluateJavaScript:js completionHandler:^(id result,NSError *error) {
        if(error) { NSLog(@"%@\n%@",js,error); exit(2); }
        value=result; done=YES;
    }];
    while(!done) spin();
    return value;
}
static void check(NSString *body)
{
    NSString *script=[NSString stringWithFormat:@"(()=>{const find=q=>document.querySelector(q), click=q=>find(q).click(), input=(q,v)=>{const el=find(q); el.value=v; el.dispatchEvent(new Event('input',{bubbles:true}))}; %@ })()",body];
    if(![evaluate(script) boolValue]) { NSLog(@"Failed: %@",body); exit(3); }
}
static void snapshot(NSString *name)
{
    for(int i=0;i<5;i++) spin();
    check(@"const s=find('#pref-scroll'),side=find('#pref-side'); return s.clientWidth>450 && s.scrollWidth<=s.clientWidth && side.scrollHeight<=side.clientHeight && find('footer').getBoundingClientRect().bottom<=innerHeight+1");
    if(!getenv("TANA_UI_SNAPSHOTS")) return;
    __block BOOL done=NO;
    WKSnapshotConfiguration *cfg=[WKSnapshotConfiguration new];
    cfg.snapshotWidth=@(web.frame.size.width);
    [web takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *shot,NSError *error) {
        if(!shot || error) { NSLog(@"%@",error); exit(4); }
        NSData *png=[[[NSBitmapImageRep alloc] initWithData:shot.TIFFRepresentation] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *path=[NSString stringWithFormat:@"build/settings/%@.png",name];
        if(![png writeToFile:path atomically:YES]) exit(5);
        done=YES;
    }];
    while(!done) spin();
}
int main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{exit(6);});
        web=[[WKWebView alloc] initWithFrame:NSMakeRect(0,0,920,640) configuration:[WKWebViewConfiguration new]];
        web.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSString *dir=NSProcessInfo.processInfo.environment[@"TANA_UI_DIR"] ?: @"src/setup_ui";
        NSURL *root=[NSURL fileURLWithPath:dir isDirectory:YES].absoluteURL;
        NSURL *page=[NSURL URLWithString:@"onboarding.html?mock=settings" relativeToURL:root].absoluteURL;
        [web loadFileURL:page allowingReadAccessToURL:root];
        while(web.loading) spin();
        check(@"return find('#pref-heading').textContent==='General' && find('[data-switch=mouseMode]').getAttribute('aria-checked')==='true'");
        snapshot(@"general");
        for(NSString *tab in @[@"displays",@"navigation",@"appearance",@"shortcuts",@"apps"]) {
            check([NSString stringWithFormat:@"click('[data-tab=%@]'); return true",tab]);
            snapshot(tab);
        }
        web.frame=NSMakeRect(0,0,760,560);
        web.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
        for(NSString *tab in @[@"general",@"displays",@"navigation",@"appearance",@"shortcuts",@"apps"]) {
            check([NSString stringWithFormat:@"click('[data-tab=%@]'); return true",tab]);
            snapshot([tab stringByAppendingString:@"-small"]);
        }
        NSString *tests=[NSString stringWithContentsOfFile:@"tests/settings_ui.js" encoding:NSUTF8StringEncoding error:NULL];
        if(!tests || ![evaluate(tests) boolValue]) return 7;
        NSString *tour=[NSString stringWithContentsOfFile:@"tests/tour_ui.js" encoding:NSUTF8StringEncoding error:NULL];
        if(!tour || ![evaluate(tour) boolValue]) return 8;
        NSString *layout=[NSString stringWithContentsOfFile:@"tests/setup_layout.js" encoding:NSUTF8StringEncoding error:NULL];
        if(!layout || ![evaluate(layout) boolValue]) return 9;
        puts("Settings, tour and minimum-size setup WebKit UI passed.");
    }
    return 0;
}
