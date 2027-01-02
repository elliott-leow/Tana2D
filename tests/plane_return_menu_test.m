/* Run the real asynchronous menu scan without touching the user's apps. */
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#include <assert.h>
#include <stdatomic.h>
#include "../src/tana_config.m"

static TanaConfig *hwm_config;
static AXUIElementRef child;
static _Atomic unsigned scans;
static dispatch_block_t followup;

@interface TestReturnApp : NSObject
@end
@implementation TestReturnApp
- (BOOL)isActive { return YES; }
- (BOOL)isTerminated { return NO; }
- (pid_t)processIdentifier { return getpid(); }
@end

static AXError test_bar(AXUIElementRef item,CFStringRef attribute,CFTypeRef *bar)
{
    assert(CFEqual(attribute,kAXMenuBarAttribute));
    if(++scans==1) return kAXErrorCannotComplete;
    *bar=CFRetain(item);
    return kAXErrorSuccess;
}
static AXError test_menu(AXUIElementRef item,CFArrayRef keys,AXCopyMultipleAttributeOptions options,CFArrayRef *values)
{
    assert(CFArrayGetCount(keys)==5 && options==0);
    NSArray *v=item!=child ? @[@"",@0,@0,@0,@[(id)child]] :
        scans>=3 ? @[@"\r",@36,@11,@0,@[]] : @[@"",@0,@0,@0,@[]];
    *values=(CFArrayRef)[v retain];
    return kAXErrorSuccess;
}
static void test_after(dispatch_time_t when,dispatch_queue_t queue,dispatch_block_t work)
{
    (void)when;
    assert(queue==dispatch_get_main_queue() && !followup);
    followup=[work copy];
}
#define AXUIElementCopyAttributeValue test_bar
#define AXUIElementCopyMultipleAttributeValues test_menu
#define dispatch_after test_after
#include "../src/plane_return_menu.m"
#undef AXUIElementCopyAttributeValue
#undef AXUIElementCopyMultipleAttributeValues
#undef dispatch_after

static void finish_scan(NSRunningApplication *app,unsigned expected,HWMReturnMenu result)
{
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:2];
    while(!followup && until.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    assert(followup && scans==expected);
    assert(hwm_return_cached([hwm_return_menus() objectForKey:app],NSProcessInfo.processInfo.systemUptime)==result);
}
static void run_followup(void)
{
    dispatch_block_t work=followup;
    followup=nil;
    work();
    [work release];
}
int main(void)
{
    @autoreleasepool {
        child=AXUIElementCreateSystemWide();
        NSRunningApplication *app=(NSRunningApplication *)[TestReturnApp new];
        hwm_return_queue=dispatch_queue_create("Tana2D.test.return",DISPATCH_QUEUE_SERIAL);
        hwm_return_prepare(app,++hwm_return_generation,1);
        finish_scan(app,1,HWM_RETURN_UNKNOWN);
        run_followup();
        finish_scan(app,2,HWM_RETURN_FREE);
        // Expire the menu while the same app stays focused.
        [hwm_return_menus() removeObjectForKey:app];
        run_followup();
        finish_scan(app,3,HWM_RETURN_CLAIMED);
        // A switch during a scheduled refresh must cancel the old chain.
        ++hwm_return_generation;
        [hwm_return_menus() removeObjectForKey:app];
        run_followup();
        dispatch_sync(hwm_return_queue,^{});
        assert(!followup && scans==3);
        dispatch_release(hwm_return_queue);
        CFRelease(child);
        [app release];
        puts("Active app menu retry, nested shortcut and cancellation passed.");
    }
}
