/* NSScreen's display link follows ProMotion; the legacy CoreVideo callback
 * can stay at 60 Hz on a 120 Hz screen. All callbacks only enqueue a tick.
 *
 * The link runs on its own real-time-ish thread, so AppKit work on the main
 * thread (HUD, menus, feedback layers) can never delay a frame. It pauses
 * whenever a tick ends idle, letting a ProMotion panel drop its refresh rate,
 * and hwm_wake() resumes it for the next vsync. */
#import <os/lock.h>
@interface TanaPlaneClock : NSObject {
@public
    CFRunLoopRef loop; // Owned by the clock thread. Published under hwm_ca_lock.
    CADisplayLink *link;
    BOOL failed;
}
- (void)frame:(CADisplayLink *)sender;
@end
static os_unfair_lock hwm_ca_lock=OS_UNFAIR_LOCK_INIT;
static TanaPlaneClock *hwm_ca_target;
static bool hwm_ca_paused;

@implementation TanaPlaneClock
- (void)frame:(CADisplayLink *)sender
{
    double target=sender.targetTimestamp, interval=target-sender.timestamp;
    os_unfair_lock_lock(&hwm_ca_lock);
    if(hwm_ca_target!=self) { os_unfair_lock_unlock(&hwm_ca_lock); return; }
    hwm_ca_target_time=target;
    if(interval>0 && isfinite(interval)) hwm_display_hz=1.0/interval;
    if(!__atomic_load_n(&hwm_active,__ATOMIC_SEQ_CST) && !hwm_stop_requested && !__atomic_load_n(&hwm_tick_pending,__ATOMIC_SEQ_CST)) {
        // Publish the pause before re-checking. Resume is enqueued on this
        // same thread, so it cannot run before paused=YES takes effect.
        __atomic_store_n(&hwm_ca_paused,true,__ATOMIC_SEQ_CST);
        if(!__atomic_load_n(&hwm_active,__ATOMIC_SEQ_CST)) {
            os_unfair_lock_unlock(&hwm_ca_lock);
            sender.paused=YES;
            return;
        }
        __atomic_store_n(&hwm_ca_paused,false,__ATOMIC_SEQ_CST);
    }
    os_unfair_lock_unlock(&hwm_ca_lock);
    hwm_display_tick(NULL,NULL,NULL,0,NULL,NULL);
}
- (void)run:(NSScreen *)screen
{
    BOOL current=NO;
    @autoreleasepool {
        link=[[screen displayLinkWithTarget:self selector:@selector(frame:)] retain];
        if(link) {
            float rate=fmax(1,screen.maximumFramesPerSecond);
            link.preferredFrameRateRange=CAFrameRateRangeMake(fmin(rate,60),rate,rate);
            [link addToRunLoop:NSRunLoop.currentRunLoop forMode:NSRunLoopCommonModes];
        }
        // Creation can finish after a different display has taken over.
        // Never publish a retired link, even for its first tick.
        os_unfair_lock_lock(&hwm_ca_lock);
        current=hwm_ca_target==self && link!=nil;
        if(current) {
            loop=CFRunLoopGetCurrent();
            hwm_ca_clock_running=true;
        }
        os_unfair_lock_unlock(&hwm_ca_lock);
    }
    while(current && !NSThread.currentThread.isCancelled) @autoreleasepool {
        if(CFRunLoopRunInMode(kCFRunLoopDefaultMode,1e10,false)==kCFRunLoopRunFinished) break;
    }
    @autoreleasepool {
        os_unfair_lock_lock(&hwm_ca_lock);
        loop=NULL;
        if(hwm_ca_target==self) {
            failed=YES;
            hwm_ca_clock_running=false;
            __atomic_store_n(&hwm_ca_paused,false,__ATOMIC_SEQ_CST);
        }
        os_unfair_lock_unlock(&hwm_ca_lock);
        [link invalidate]; [link release]; link=nil;
    }
}
@end
/* Resume a paused link. Safe from any thread; costs one atomic when running. */
static void hwm_ca_resume(void)
{
    if(!__atomic_exchange_n(&hwm_ca_paused,false,__ATOMIC_SEQ_CST)) return;
    os_unfair_lock_lock(&hwm_ca_lock);
    TanaPlaneClock *clock=hwm_ca_target;
    if(clock && clock->loop) {
        CFRunLoopPerformBlock(clock->loop,kCFRunLoopCommonModes,^{ clock->link.paused=NO; });
        CFRunLoopWakeUp(clock->loop);
    }
    os_unfair_lock_unlock(&hwm_ca_lock);
    /* Draw the first frame immediately. Unpausing can take several vsyncs. */
    hwm_display_tick(NULL,NULL,NULL,0,NULL,NULL);
}
/* The panel the plane is drawn on, which paces every frame. */
static NSScreen *hwm_ca_screen(void)
{
    uint32_t did=hwm_space ? space_display_id(hwm_space) : 0;
    for(NSScreen *screen in NSScreen.screens)
        if(did && [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]==did) return screen;
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}
static CGDirectDisplayID hwm_ca_display;
static void hwm_ca_start(void)
{
    if(hwm_ca_target) return;
    NSScreen *screen=hwm_ca_screen();
    if(!screen) return;
    hwm_ca_display=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    double scale=fmax(1,screen.backingScaleFactor);
    if(scale!=hwm_surface_scale) { hwm_surface_scale=scale; ++hwm_surface_scale_generation; }
    TanaPlaneClock *clock=[TanaPlaneClock new];
    os_unfair_lock_lock(&hwm_ca_lock);
    hwm_ca_target=clock;
    os_unfair_lock_unlock(&hwm_ca_lock);
    NSThread *thread=[[NSThread alloc] initWithTarget:clock selector:@selector(run:) object:screen];
    thread.name=@"Tana2D frame clock";
    thread.qualityOfService=NSQualityOfServiceUserInteractive;
    [thread start]; [thread release];
}
static void hwm_ca_stop(void)
{
    os_unfair_lock_lock(&hwm_ca_lock);
    TanaPlaneClock *clock=hwm_ca_target;
    hwm_ca_target=nil;
    hwm_ca_clock_running=false;
    hwm_ca_target_time=0;
    hwm_display_hz=0;
    __atomic_store_n(&hwm_ca_paused,false,__ATOMIC_SEQ_CST);
    if(clock && clock->loop) {
        // Stop on the owning thread. Never wait for display creation or
        // for a blocked run loop on the main thread.
        CFRunLoopPerformBlock(clock->loop,kCFRunLoopCommonModes,^{
            [NSThread.currentThread cancel];
            CFRunLoopStop(CFRunLoopGetCurrent());
        });
        CFRunLoopWakeUp(clock->loop);
    }
    os_unfair_lock_unlock(&hwm_ca_lock);
    [clock release];
}
/* Main thread only. A failed creation may be retried on the same display. */
static void hwm_ca_rebind(void)
{
    NSScreen *screen=hwm_ca_screen();
    CGDirectDisplayID did=screen ? [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] : 0;
    os_unfair_lock_lock(&hwm_ca_lock);
    BOOL usable=hwm_ca_target && !hwm_ca_target->failed;
    os_unfair_lock_unlock(&hwm_ca_lock);
    if(usable && did==hwm_ca_display && fmax(1,screen.backingScaleFactor)==hwm_surface_scale) return;
    hwm_ca_stop();
    hwm_ca_start();
    hwm_wake();
}
