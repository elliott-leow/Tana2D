// A real NSThread and CFRunLoop per link. Delay link creation to reproduce
// switching screens before the old display's first callback, without a GUI.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <os/lock.h>
#include <stdatomic.h>
#include <assert.h>
#include <unistd.h>
#include "../src/plane_clock_policy.h"
static _Atomic double hwm_ca_target_time,hwm_display_hz,hwm_surface_scale=1;
static _Atomic unsigned hwm_surface_scale_generation;
static _Atomic bool hwm_ca_clock_running;
static bool hwm_active,hwm_tick_pending;
static int hwm_stop_requested;
static uint64_t hwm_space=1;
static _Atomic unsigned ticks,created,invalidated,callbacks;
static _Atomic bool stalled,ready,fail,timeout;
static dispatch_semaphore_t entered,proceed;
static uint32_t space_display_id(uint64_t space) { return (uint32_t)space; }
static void hwm_display_tick(void *a,void *b,void *c,int d,void *e,void *f)
{
    (void)a;(void)b;(void)c;(void)d;(void)e;(void)f;
    if(__atomic_load_n(&hwm_active,__ATOMIC_ACQUIRE)) ++ticks;
}
static void hwm_wake(void);
@class TestScreen;
@interface TestClockLink : NSObject
@property(nonatomic) CFTimeInterval timestamp,targetTimestamp;
@property(nonatomic) CAFrameRateRange preferredFrameRateRange;
@property(nonatomic) BOOL paused;
@property(nonatomic,retain) NSTimer *timer;
@property(nonatomic,retain) id target;
- (void)addToRunLoop:(NSRunLoop *)loop forMode:(NSRunLoopMode)mode;
- (void)invalidate;
@end
@interface TestScreen : NSObject
@property(nonatomic) int number;
@property(nonatomic,readonly) NSDictionary *deviceDescription;
@property(nonatomic,readonly) NSInteger maximumFramesPerSecond;
@property(nonatomic,readonly) CGFloat backingScaleFactor;
+ (NSArray<TestScreen *> *)screens;
+ (TestScreen *)mainScreen;
- (TestClockLink *)displayLinkWithTarget:(id)target selector:(SEL)selector;
@end
#define CADisplayLink TestClockLink
#define NSScreen TestScreen
#include "../src/plane_clock.m"
#undef NSScreen
#undef CADisplayLink
static void hwm_wake(void)
{
    __atomic_store_n(&hwm_active,true,__ATOMIC_SEQ_CST);
    hwm_ca_resume();
}
@implementation TestClockLink
- (void)addToRunLoop:(NSRunLoop *)loop forMode:(NSRunLoopMode)mode
{
    self.timer=[NSTimer timerWithTimeInterval:.002 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        if(!self.paused) { ++callbacks; [(TanaPlaneClock *)self.target frame:self]; }
    }];
    [loop addTimer:self.timer forMode:mode];
}
- (void)invalidate
{
    [self.timer invalidate]; self.timer=nil;
    self.target=nil;
    ++invalidated;
}
@end
@implementation TestScreen
+ (NSArray<TestScreen *> *)screens
{
    static NSArray *list;
    if(!list) {
        TestScreen *a=[TestScreen new], *b=[TestScreen new]; a.number=1; b.number=2;
        list=@[a,b].copy; [a release]; [b release];
    }
    return list;
}
+ (TestScreen *)mainScreen { return self.screens.firstObject; }
- (NSDictionary *)deviceDescription { return @{@"NSScreenNumber":@(self.number)}; }
- (NSInteger)maximumFramesPerSecond { return self.number==1 ? 120 : 60; }
- (CGFloat)backingScaleFactor { return self.number==1 ? 2 : 1; }
- (TestClockLink *)displayLinkWithTarget:(id)target selector:(SEL)selector
{
    assert(selector==@selector(frame:));
    if(stalled && self.number==1) {
        dispatch_semaphore_signal(entered);
        timeout=dispatch_semaphore_wait(proceed,dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC))!=0;
    }
    if(fail) { ready=true; return nil; }
    TestClockLink *link=[[[TestClockLink alloc] init] autorelease]; ++created;
    link.target=target;
    link.timestamp=100; link.targetTimestamp=100+1.0/self.maximumFramesPerSecond;
    return link;
}
@end
#define AWAIT(condition) do { for(int n=0;n<1500 && !(condition);++n) usleep(1000); assert(condition); } while(0)
int main(void)
{
    @autoreleasepool {
        HWMClockWatch watch={0};
        HWMClockPlan plan=hwm_clock_plan(&watch,10,1,0,false,false,false,false);
        assert(plan.hz==4 && !plan.tick && plan.retry && !plan.restart);
        plan=hwm_clock_plan(&watch,11,1,0,false,true,false,false);
        assert(plan.hz==120 && plan.tick && !plan.retry);
        plan=hwm_clock_plan(&watch,50,1,0,false,false,true,false);
        assert(!plan.retry && !plan.tick && plan.hz==4);
        plan=hwm_clock_plan(&watch,60,1,20,true,false,false,false);
        assert(!plan.tick && !plan.retry);
        plan=hwm_clock_plan(&watch,80,1,20,true,true,false,false);
        assert(!plan.tick && !plan.retry && plan.hz==10);
        plan=hwm_clock_plan(&watch,80.2,1,20,true,true,false,false);
        assert(plan.tick && !plan.retry);
        plan=hwm_clock_plan(&watch,80.6,1,20,true,true,false,false);
        assert(plan.tick && plan.retry && plan.restart);
        plan=hwm_clock_plan(&watch,81,80,81,true,true,false,false);
        assert(!plan.tick && !plan.retry && plan.hz==10);
        plan=hwm_clock_plan(&watch,81.6,80,81,true,true,false,false);
        assert(plan.tick && !plan.restart); // limit repeated failures
        plan=hwm_clock_plan(&watch,90,80,81,true,false,true,true);
        assert(plan.tick && plan.hz==120);
        entered=dispatch_semaphore_create(0); proceed=dispatch_semaphore_create(0);
        stalled=true;
        hwm_ca_start();
        assert(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        hwm_space=2; hwm_ca_rebind(); // Must not wait for creation of the old clock.
        dispatch_semaphore_signal(proceed); stalled=false;
        AWAIT(ticks>3);
        assert(!timeout);
        assert(fabs(hwm_display_hz-60)<.01 && hwm_surface_scale==1);
        AWAIT(invalidated>=1);
        // An idle display must pause and then resume from a background wake.
        __atomic_store_n(&hwm_active,false,__ATOMIC_SEQ_CST);
        AWAIT(__atomic_load_n(&hwm_ca_paused,__ATOMIC_SEQ_CST));
        unsigned before=callbacks;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ hwm_wake(); });
        AWAIT(callbacks>=before+3);
        hwm_ca_stop();
        AWAIT(invalidated==created);
        assert(!hwm_ca_clock_running);
        fail=true; hwm_ca_start(); AWAIT(ready);
        hwm_ca_stop(); fail=false; hwm_ca_start();
        AWAIT(hwm_ca_clock_running);
        dispatch_group_t wakes=dispatch_group_create();
        for(int i=0;i<4;i++) dispatch_group_async(wakes,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            for(int j=0;j<150;j++) { hwm_wake(); usleep(90); }
        });
        for(int i=0;i<64;i++) {
            __atomic_store_n(&hwm_active,false,__ATOMIC_SEQ_CST);
            hwm_space=hwm_space==1 ? 2 : 1; hwm_ca_rebind();
            usleep(500);
        }
        dispatch_group_wait(wakes,DISPATCH_TIME_FOREVER); dispatch_release(wakes);
        hwm_space=1; hwm_ca_rebind(); hwm_wake();
        AWAIT(hwm_ca_clock_running && fabs(hwm_display_hz-120)<.01 && invalidated+1==created);
        assert(hwm_surface_scale==2);
        hwm_ca_stop(); AWAIT(invalidated==created); assert(!hwm_ca_clock_running);
        dispatch_release(entered); dispatch_release(proceed);
        puts("Display clock handoff, pause, wake, creation failure and concurrent rebind passed.");
    }
}
