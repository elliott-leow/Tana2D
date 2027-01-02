/* The usable workspace rectangle, cached for hover and the event tap. */
#import <Cocoa/Cocoa.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <time.h>

/* NSScreen works the visible frame out again on every call, decoding a
 * WindowServer reply about the Dock and menu bar, and hover asks for it on
 * every pointer move. It changes only with the display, Dock or menu bar, so
 * it is kept as the usable screen rectangle is (hwm_screen): until one of
 * them reports a change, which bumps this epoch, or for two seconds. Declared
 * again before horizontal_event_timed, which bumps it. Any thread. */
static _Atomic unsigned hwm_workspace_frame_epoch;
static os_unfair_lock hwm_workspace_frame_lock=OS_UNFAIR_LOCK_INIT;
/* With several displays, the live plane's (plane_displays.m); 0 with one,
 * where the screen with the menu bar and keyboard focus is the plane's. */
static _Atomic uint32_t hwm_live_display;
static NSScreen *hwm_workspace_screen(void)
{
    uint32_t live=atomic_load(&hwm_live_display);
    if(live) for(NSScreen *screen in NSScreen.screens)
        if([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]==live) return screen;
    return NSScreen.mainScreen;
}
static NSRect hwm_workspace_visible_frame(void)
{
    static NSScreen *screen; // Compared, never dereferenced.
    static NSRect visible; static uint64_t stamp; static unsigned epoch; static bool known;
    NSScreen *main=hwm_workspace_screen();
    uint64_t now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    unsigned current=atomic_load(&hwm_workspace_frame_epoch);
    os_unfair_lock_lock(&hwm_workspace_frame_lock);
    if(!known || main!=screen || current!=epoch || now-stamp>2*NSEC_PER_SEC) {
        visible=main.visibleFrame; screen=main; epoch=current; stamp=now; known=true;
    }
    NSRect frame=visible;
    os_unfair_lock_unlock(&hwm_workspace_frame_lock);
    return frame;
}
static bool hwm_zoom_workspace_contains(CGPoint point)
{
    double height=NSScreen.screens.firstObject.frame.size.height;
    return NSPointInRect(NSMakePoint(point.x,height-point.y),hwm_workspace_visible_frame());
}
