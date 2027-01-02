/* Exercise overview keyboard handling without real user windows. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdio.h>

#include "../src/window_overview.m"

static NSArray *test_windows(void)
{
    return @[
        @{@"id":@11, @"pid":@101, @"title":@"Project Notes", @"app":@"Safari",
          @"source":[NSValue valueWithRect:NSMakeRect(10,10,300,200)], @"grid":[NSValue valueWithRect:NSMakeRect(20,20,300,200)]},
        @{@"id":@12, @"pid":@102, @"title":@"Layout", @"app":@"Figma",
          @"source":[NSValue valueWithRect:NSMakeRect(320,10,300,200)], @"grid":[NSValue valueWithRect:NSMakeRect(340,20,300,200)]},
        @{@"id":@13, @"pid":@103, @"title":@"Shell", @"app":@"Ghostty",
          @"source":[NSValue valueWithRect:NSMakeRect(630,10,300,200)], @"grid":[NSValue valueWithRect:NSMakeRect(660,20,300,200)]}
    ];
}

static void begin(HorizontalWindowOverview *overview, uint32_t *selected, int *cancelled)
{
    [overview beginWithWindows:test_windows() screenFrame:CGRectMake(0,0,1000,700)
                     selection:^(uint32_t wid, pid_t pid) { assert(pid > 0); *selected=wid; }
                  cancellation:^{ ++*cancelled; }];
}

static void type(HorizontalWindowOverview *overview, NSString *text)
{
    for (NSUInteger index=0U; index<[text length]; ++index) {
        NSString *character=[text substringWithRange:NSMakeRange(index,1U)];
        assert([overview keyCode:0 characters:character modifiers:0]);
    }
}

int main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        HorizontalWindowOverview *overview=[HorizontalWindowOverview sharedOverview];
        uint32_t selected=0U;
        int cancelled=0;

        /* Queued progress updates during the opening animation retain selection. */
        begin(overview,&selected,&cancelled);
        assert([overview keyCode:124 characters:nil modifiers:0]);
        [overview setProgress:.8];
        HWMOverviewView *view=[overview valueForKey:@"_view"];
        NSArray *cards=[view accessibilityChildren];
        assert(cards.count==3U);
        HWMOverviewCardAccessibilityElement *card=cards[0];
        assert([[card accessibilityRole] isEqual:NSAccessibilityButtonRole]);
        assert([[card accessibilityLabel] isEqual:@"Project Notes, Safari"]);
        assert([card accessibilitySelected]);
        assert([card accessibilityPerformPress]);
        assert(selected==11U && cancelled==0);

        /* Retained AX elements remain safe when a runtime regrid changes cards. */
        selected=0U; begin(overview,&selected,&cancelled);
        view=[overview valueForKey:@"_view"]; cards=[view accessibilityChildren]; card=cards[2];
        [overview updateWindows:[test_windows() subarrayWithRange:NSMakeRange(0,2)]];
        assert([[card accessibilityLabel] isEqual:@"Window"]);
        assert([view accessibilityChildren].count==2U);

        /* A retained accessibility card must not target a replacement card. */
        selected=0U; begin(overview,&selected,&cancelled);
        view=[overview valueForKey:@"_view"]; card=[[[view accessibilityChildren] objectAtIndex:0] retain];
        NSArray *reordered=@[test_windows()[1],test_windows()[0],test_windows()[2]];
        [overview updateWindows:reordered];
        assert(![card accessibilityPerformPress] && selected==0U);
        [card release];

        /* Search matches title and app names without regard to case. */
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"pRoJeCt");
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==11U);
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"fIgMa");
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==12U);

        /* A title arriving after search must not leave a hidden card selected. */
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"project");
        [overview setTitle:@"Renamed" forWindow:11U];
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==0U);

        /* Delete removes one user-perceived character, including surrogate pairs. */
        selected=0U; begin(overview,&selected,&cancelled);
        assert([overview keyCode:0 characters:@"😀" modifiers:0]);
        assert([overview keyCode:51 characters:@"\x7f" modifiers:0]);
        assert([[overview valueForKey:@"_query"] length]==0U);

        /* Return while carrying a card must not activate it mid-drag. */
        selected=0U; begin(overview,&selected,&cancelled);
        [overview setDragHandler:^(uint32_t wid, int phase, NSPoint point) { (void)wid; (void)phase; (void)point; }];
        [overview setProgress:1.0];
        [overview pressAt:NSMakePoint(50,50)];
        [overview dragAt:NSMakePoint(70,50)];
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==0U);
        [overview keyCode:53 characters:@"\033" modifiers:0];
        [overview setDragHandler:nil];

        /* Arrow navigation applies to the filtered order. */
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"a");
        assert([overview keyCode:124 characters:nil modifiers:0]);
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==12U);

        /* Escape clears a query first, then a second Escape cancels. */
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"fig");
        assert([overview keyCode:53 characters:@"\033" modifiers:0]);
        assert(cancelled==0);
        assert([overview keyCode:124 characters:nil modifiers:0]);
        assert([overview keyCode:36 characters:@"\r" modifiers:0]);
        assert(selected==11U);
        selected=0U; begin(overview,&selected,&cancelled);
        type(overview,@"fig");
        assert([overview keyCode:53 characters:@"\033" modifiers:0]);
        assert([overview keyCode:53 characters:@"\033" modifiers:0]);
        assert(cancelled==1);

        [overview dismissImmediately];
        puts("overview input tests passed");
    }
    return 0;
}
