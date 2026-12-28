/* Native accessibility contract for custom-drawn command-palette rows. */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <assert.h>
#include <stdio.h>

#include "../src/strip_hud.m"
#define HWM_GUIDE_UI_ONLY
#include "../src/plane_guides.m"

static void test_passive_guides(void)
{
    NSMutableData *data=[NSMutableData dataWithLength:sizeof(HWMGuideShot)+sizeof(HWMGuideTile)];
    HWMGuideShot *s=data.mutableBytes;
    s->camera=CGRectMake(0,0,400,300); s->extent=CGRectMake(-500,0,900,400);
    s->count=1; s->tile[0]=(HWMGuideTile){CGRectMake(40,50,100,100),2};
    hwm_guide_present(CGRectMake(50,60,400,300),-4,.25,data,true);
    assert(hwm_results_panel.ignoresMouseEvents && hwm_map_panel.ignoresMouseEvents);
    assert(hwm_guide_edges[0].ignoresMouseEvents && hwm_guide_edges[1].ignoresMouseEvents);
    assert(NSWidth(hwm_guide_edges[0].frame)==32 && NSHeight(hwm_guide_edges[1].frame)==32);
    assert(NSEqualRects(hwm_map_view.frame,hwm_map_panel.contentView.bounds));
    assert(NSContainsRect(hwm_results_panel.frame,hwm_map_panel.frame));
    assert(!hwm_map_panel.keyWindow && !hwm_results_panel.keyWindow);
    [hwm_results_view display]; [hwm_map_view display];
    hwm_guide_present(CGRectZero,0,0,nil,false);
    assert(!hwm_results_panel.visible && !hwm_map_panel.visible && !hwm_guide_edges[0].visible && !hwm_guide_edges[1].visible);
}
static void test_search_publication(void)
{
    TanaPalette *palette=[TanaPalette new];
    [palette toggleWithCommands:@[@[@"goto:1",@"Notes One",@""],@[@"goto:2",@"Notes Two",@""]] windows:YES run:^(NSString *name){(void)name;}];
    __block NSUInteger count=0;
    __block NSInteger index=0;
    palette.matches=^(NSArray *rows,NSInteger selected){ count=rows.count; index=selected; };
    palette.field.stringValue=@"notes"; [palette filter]; assert(count==2);
    palette.list.selected=1; assert(index==1);
    palette.field.stringValue=@"missing"; [palette filter]; assert(!count);
    palette.field.stringValue=@"one"; [palette filter]; assert(count==1);
    [palette close]; assert(!count && !palette.matches);
    [palette release];
}


static void test_hud_message_layout(void)
{
    TanaHUD *hud=[TanaHUD shared];
    for(NSString *text in @[@"Drag to pan   ·   Wheel to zoom   ·   ⌥ Drag to move   ·   Click to enter   ·   Esc to return",
                             @"Tana2D resumed",[@"Wide " stringByPaddingToLength:2000 withString:@"message " startingAtIndex:0]]) {
        [hud show:text];
        NSRect bounds=hud.panel.contentView.bounds;
        NSView *glass=hud.label.superview;
        assert(hud.panel.ignoresMouseEvents && NSWidth(bounds)<=NSWidth(hwm_pointer_screen().visibleFrame));
        assert(NSEqualRects(glass.frame,NSInsetRect(bounds,TanaHUDMargin,TanaHUDMargin)));
        assert(NSEqualRects(glass.frame,CGPathGetBoundingBox(hud.panel.contentView.layer.shadowPath)));
        assert(NSEqualRects(hud.label.frame,NSInsetRect(glass.bounds,16,10)));
    }
    [hud.panel orderOut:nil];
}

static void assert_palette_layout(TanaPalette *palette)
{
    NSRect bounds=palette.panel.contentView.bounds;
    assert(NSContainsRect(bounds,palette.field.frame));
    assert(NSMaxY(palette.field.frame)==NSHeight(bounds)-14);
    assert(NSMaxY(palette.list.frame)==NSHeight(bounds)-TanaPaletteHeader-4);
    assert(NSContainsRect(palette.list.frame,palette.highlight.frame));
}

static void test_palette_toggle_filters_commands(void)
{
    TanaPalette *palette=[TanaPalette new];
    NSArray *commands=@[@[@"fit-all",@"Fit all windows",@"Control Return"],
                        @[@"focus-left",@"Focus left",@"Left Arrow"],
                        @[@"overview",@"Window overview",@"Space"]];
    [palette toggleWithCommands:commands run:^(NSString *name) { (void)name; }];
    assert(palette.list.rows.count==3U);
    assert([palette.list.rows[0][0] isEqual:@"fit-all"]);
    assert_palette_layout(palette);

    palette.field.stringValue=@"overview";
    [palette controlTextDidChange:[NSNotification notificationWithName:@"test" object:palette.field]];
    assert(palette.list.rows.count==1U);
    assert([palette.list.rows[0][0] isEqual:@"overview"]);
    // The animation can still be in flight. Every view must fit the current panel.
    assert_palette_layout(palette);
    palette.field.stringValue=@"";
    [palette controlTextDidChange:[NSNotification notificationWithName:@"test" object:palette.field]];
    assert_palette_layout(palette);
    [palette close];
    [palette release];
}

static void test_palette_match_highlight_and_recent(void)
{
    NSMutableIndexSet *matched=[NSMutableIndexSet indexSet];
    assert(hwm_fuzzy_match(@"mvl",@"Move left",matched)>0);
    assert(matched.count==3U && [matched containsIndex:0] && [matched containsIndex:2] && [matched containsIndex:5]);
    assert(hwm_fuzzy_match(@"zz",@"Move left",matched)<0 && matched.count==0U);
    NSString *longTitle=[@"x" stringByPaddingToLength:120 withString:@"a" startingAtIndex:0];
    assert(hwm_fuzzy_match(@"x",longTitle,nil)>=0);

    TanaPalette *longPalette=[TanaPalette new];
    [longPalette toggleWithCommands:@[@[@"goto:1",longTitle,@""]] windows:YES run:^(NSString *name) { (void)name; }];
    longPalette.field.stringValue=@"x"; [longPalette filter];
    assert(longPalette.list.rows.count==1U);
    [longPalette close]; [longPalette release];

    TanaPalette *palette=[TanaPalette new];
    NSArray *commands=@[@[@"fit-all",@"Fit all windows",@"Control Return"],
                        @[@"focus-left",@"Focus left",@"Left Arrow"],
                        @[@"overview",@"Window overview",@"Space"]];
    __block NSString *ran=nil;
    [palette toggleWithCommands:commands run:^(NSString *name) { ran=name; }];
    [palette activate:2];
    assert([ran isEqual:@"overview"]);
    assert(!palette.panel.visible); // Closed before the command ran.
    [palette toggleWithCommands:commands run:^(NSString *name) { (void)name; }];
    assert(palette.panel.visible);
    assert([palette.list.rows[0][0] isEqual:@"overview"]);
    assert([palette.list.rows[1][0] isEqual:@"fit-all"]);
    assert(!palette.highlight.hidden);
    /* Typing still ranks by match, not by recency. */
    palette.field.stringValue=@"focus";
    [palette controlTextDidChange:[NSNotification notificationWithName:@"test" object:palette.field]];
    assert([palette.list.rows[0][0] isEqual:@"focus-left"]);
    [palette close];
    [palette release];
}

static NSEvent *palette_mouse(NSView *view,NSEventType type,CGFloat x,CGFloat y)
{
    return [NSEvent mouseEventWithType:type location:[view convertPoint:NSMakePoint(x,y) toView:nil] modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:1 clickCount:1 pressure:1];
}
static void test_palette_click_commit(void)
{
    TanaPalette *palette=[TanaPalette new];
    palette.list=[[[TanaPaletteList alloc] initWithFrame:NSMakeRect(0,0,400,200)] autorelease];
    palette.list.owner=palette;
    palette.list.rows=@[@[@"first",@"First",@""],@[@"second",@"Second",@""]];
    __block int runs=0; palette.run=^(NSString *name) { (void)name; ++runs; };
    [palette.list mouseDown:palette_mouse(palette.list,NSEventTypeLeftMouseDown,20,12)]; assert(runs==0);
    [palette.list mouseUp:palette_mouse(palette.list,NSEventTypeLeftMouseUp,20,12)]; assert(runs==1);
    [palette.list mouseDown:palette_mouse(palette.list,NSEventTypeLeftMouseDown,20,12)];
    [palette.list mouseUp:palette_mouse(palette.list,NSEventTypeLeftMouseUp,20,46)]; assert(runs==1);
    [palette.list mouseDown:palette_mouse(palette.list,NSEventTypeLeftMouseDown,20,12)];
    [palette.list mouseDragged:palette_mouse(palette.list,NSEventTypeLeftMouseDragged,80,12)];
    [palette.list mouseUp:palette_mouse(palette.list,NSEventTypeLeftMouseUp,20,12)]; assert(runs==1);
    [palette.list mouseDown:palette_mouse(palette.list,NSEventTypeLeftMouseDown,20,12)];
    palette.list.rows=@[@[@"replacement",@"Replacement",@""]];
    [palette.list mouseUp:palette_mouse(palette.list,NSEventTypeLeftMouseUp,20,12)]; assert(runs==1);
    [palette release];
}
static void test_palette_short_screen_navigation(void)
{
    TanaPaletteList *list=[[[TanaPaletteList alloc] initWithFrame:NSMakeRect(0,0,400,102)] autorelease];
    NSMutableArray *rows=[NSMutableArray array];
    for(int i=0;i<9;i++) [rows addObject:@[[NSString stringWithFormat:@"%d",i],@"Window",@""]];
    list.rows=rows; list.selected=8;
    assert([list first]==6);
    assert(NSMaxY([list rectForRow:8])<=NSHeight(list.bounds));
}
int main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        (void)hwm_hud; /* The integrated build calls this private helper. */
        TanaPalette *palette=[TanaPalette shared];
        __block NSString *ran=nil;
        palette.run=^(NSString *name) { ran=[name copy]; };
        palette.list=[[[TanaPaletteList alloc] initWithFrame:NSMakeRect(0,0,400,200)] autorelease];
        palette.list.owner=palette;
        palette.list.rows=@[@[@"focus-left",@"Focus left",@"Left Arrow"],@[@"overview",@"Window overview",@"Space"]];
        palette.list.selected=1;

        assert([[palette.list accessibilityRole] isEqual:NSAccessibilityListRole]);
        assert([[palette.list accessibilityLabel] isEqual:@"Tana2D commands"]);
        NSArray *rows=[palette.list accessibilityChildren];
        assert(rows.count==2U);
        TanaPaletteRowAccessibilityElement *row=rows[1];
        assert([[row accessibilityRole] isEqual:NSAccessibilityButtonRole]);
        assert([[row accessibilityLabel] isEqual:@"Window overview, Space"]);
        assert([row accessibilitySelected]);
        assert([row accessibilityPerformPress]);
        assert([ran isEqual:@"overview"]);
        /* A VoiceOver client can retain an old element while filtering replaces rows. */
        palette.list.rows=@[@[@"focus-right",@"Focus right",@"Right Arrow"]];
        assert([[row accessibilityLabel] isEqual:@""]);
        assert([palette.list accessibilityChildren].count==1U);
        [ran release];
        /* Retained accessibility rows must not activate replacement results. */
        TanaPalette *replacement=[TanaPalette new];
        replacement.list=[[[TanaPaletteList alloc] initWithFrame:NSMakeRect(0,0,400,200)] autorelease];
        replacement.list.owner=replacement;
        replacement.list.rows=@[@[@"first",@"First",@""]];
        __block int staleRuns=0; replacement.run=^(NSString *name) { (void)name; ++staleRuns; };
        TanaPaletteRowAccessibilityElement *stale=[[replacement.list accessibilityChildren][0] retain];
        replacement.list.rows=@[@[@"second",@"Second",@""]];
        assert(![stale accessibilityPerformPress] && staleRuns==0);
        [stale release]; [replacement release];
        test_passive_guides(); test_search_publication();
        test_hud_message_layout();
        test_palette_click_commit();
        test_palette_short_screen_navigation();
        test_palette_toggle_filters_commands();
        test_palette_match_highlight_and_recent();
        puts("accessibility tests passed");
    }
    return 0;
}
