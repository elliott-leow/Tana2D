/* Observe real display links in a windowless process. Never connect to the
 * window manager, send input, move windows or reconfigure a display. */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>
#include <math.h>
static _Atomic double hwm_ca_target_time,hwm_display_hz,hwm_surface_scale=1;
static _Atomic unsigned hwm_surface_scale_generation;
static _Atomic bool hwm_ca_clock_running;
static bool hwm_active,hwm_tick_pending;
static int hwm_stop_requested;
static uint64_t hwm_space;
static _Atomic unsigned callbacks;
static uint32_t space_display_id(uint64_t display) { return (uint32_t)display; }
static void hwm_display_tick(void *a,void *b,void *c,int d,void *e,void *f)
{
    (void)a;(void)b;(void)c;(void)d;(void)e;(void)f;
    ++callbacks;
}
static void hwm_wake(void);
#include "../src/plane_clock.m"
static void hwm_wake(void)
{
    __atomic_store_n(&hwm_active,true,__ATOMIC_SEQ_CST);
    hwm_ca_resume();
}
static BOOL waitFor(BOOL (^condition)(void))
{
    double until=CACurrentMediaTime()+2;
    while(!condition() && CACurrentMediaTime()<until)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    return condition();
}
static BOOL probe(NSScreen *screen,int pass)
{
    hwm_space=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    unsigned start=callbacks;
    double before=CACurrentMediaTime();
    hwm_ca_rebind(); hwm_wake();
    double elapsed=(CACurrentMediaTime()-before)*1000;
    if(!waitFor(^BOOL{ return hwm_ca_clock_running && callbacks-start>=10; }) ||
       hwm_ca_display!=hwm_space || hwm_surface_scale!=screen.backingScaleFactor ||
       !isfinite(hwm_display_hz) || hwm_display_hz<=1) return NO;
    double hz=hwm_display_hz;
    __atomic_store_n(&hwm_active,false,__ATOMIC_SEQ_CST);
    if(!waitFor(^BOOL{ return __atomic_load_n(&hwm_ca_paused,__ATOMIC_SEQ_CST); })) return NO;
    unsigned paused=callbacks;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    if(callbacks!=paused) return NO;
    double wake=CACurrentMediaTime();
    hwm_wake();
    if(!waitFor(^BOOL{ return callbacks-paused>=3; })) return NO;
    printf("pass=%d scale=%.1f panel_max=%ld link_hz=%.2f rebind_ms=%.3f wake_to_3_ticks_ms=%.3f\n",
           pass,hwm_surface_scale,(long)screen.maximumFramesPerSecond,hz,elapsed,(CACurrentMediaTime()-wake)*1000);
    return YES;
}
int main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSArray *screens=NSScreen.screens;
        if(!screens.count) { fprintf(stderr,"No connected display. Run on an unlocked Mac.\n");return 1; }
        for(int pass=1;pass<=5;pass++) for(NSScreen *screen in screens) {
            if(!probe(screen,pass)) {
                fprintf(stderr,"Display clock check failed on pass %d. Check that displays are awake.\n",pass);
                hwm_ca_stop(); return 1;
            }
        }
        hwm_ca_stop();
        printf("Display clock delivered frames, paused and resumed on %lu display(s).\n",(unsigned long)screens.count);
        return 0;
    }
}
