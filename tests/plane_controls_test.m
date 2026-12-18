#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_controls.m"
int main(void) { @autoreleasepool {
    [NSApplication sharedApplication];
    NSRect visible=NSScreen.mainScreen.visibleFrame;
    double screenHeight=NSScreen.screens.firstObject.frame.size.height;
    assert(hwm_zoom_workspace_contains(CGPointMake(NSMidX(visible),screenHeight-NSMidY(visible))));
    assert(!hwm_zoom_workspace_contains(CGPointMake(-100,-100)));
    puts("plane controls tests passed");
} return 0; }
