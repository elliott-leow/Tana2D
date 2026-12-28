/* Accessibility requests that must never stall an animation frame.
 *
 * An AX call is a synchronous round trip to the target application: it returns
 * when that app's main thread gets around to answering, which for a busy app
 * is tens or hundreds of milliseconds. The strip's event loop also produces
 * every animation frame, so one slow app used to freeze every window in motion.
 *
 * Everything here runs the AX call on a background queue instead. Requests for
 * the same window are coalesced: while one is in flight only the newest pending
 * size is kept, so a slow app is asked for fewer, later sizes rather than
 * falling ever further behind. Elements are retained for the life of a job, so
 * a window closing mid-request is harmless. */
#include <os/lock.h>

@interface TanaAXJob : NSObject {
@public
    AXUIElementRef window, app;
    CGSize size;
    /* `epoch` identifies the newest coalesced request.  A native interaction
     * advances `cancel_through` without waiting for this queue: a runner that
     * has claimed but not issued that epoch drops it at the final fence. */
    uint64_t epoch, claimed_epoch, cancel_through;
    BOOL pending, claimed, issued, running;
}
@end
@implementation TanaAXJob
- (void)dealloc { if(window) CFRelease(window); if(app) CFRelease(app); [super dealloc]; }
@end

static os_unfair_lock hwm_ax_lock=OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary *hwm_ax_jobs;   /* window id -> TanaAXJob */
static NSMutableDictionary *hwm_ax_titles; /* window id -> @[title, @(time), @(fetching)]; time -INFINITY: expired */
static NSMutableDictionary *hwm_ax_title_waiters; /* window id -> callers to tell when the fetch in flight lands */
static _Atomic uint64_t hwm_ax_resizes_sent, hwm_ax_resizes_coalesced;
static _Atomic double hwm_ax_resize_max_ms;

#ifdef HWM_AX_TESTING
/* Test-only deterministic gap between dequeue and the final issue fence. */
static void (^hwm_ax_test_before_issue)(uint64_t epoch);
#endif

static dispatch_queue_t hwm_ax_queue(void)
{
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("tana2d.accessibility",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT,QOS_CLASS_USER_INTERACTIVE,0)); });
    return queue;
}

/* The enhanced UI attribute belongs to an app, not a window. Keep one
 * independent gate per app while any of its resize runners is using it. */
@interface TanaAXAppBurst : NSObject {
@public
    AXUIElementRef app;
    NSLock *lock;
    NSUInteger runners, users;
    BOOL restore;
}
@end
@implementation TanaAXAppBurst
- (void)dealloc { if(app) CFRelease(app); [lock release]; [super dealloc]; }
@end
static NSMutableArray *hwm_ax_app_bursts;

static TanaAXAppBurst *hwm_ax_app_begin(AXUIElementRef app)
{
    if(!app) return nil;
    os_unfair_lock_lock(&hwm_ax_lock);
    if(!hwm_ax_app_bursts) hwm_ax_app_bursts=[NSMutableArray new];
    TanaAXAppBurst *burst=nil;
    for(TanaAXAppBurst *candidate in hwm_ax_app_bursts)
        if(CFEqual(candidate->app,app)) { burst=candidate; break; }
    if(!burst) {
        burst=[TanaAXAppBurst new];
        burst->app=CFRetain(app); burst->lock=[NSLock new];
        [hwm_ax_app_bursts addObject:burst];
        [burst release]; /* The registry retains it through every reservation. */
    }
    ++burst->runners; /* Reserve before releasing the registry lock. */
    os_unfair_lock_unlock(&hwm_ax_lock);
    [burst->lock lock];
    if(!burst->users) {
        burst->restore=ax_enhanced_userinterface(app);
        if(burst->restore && AXUIElementSetAttributeValue(app,kAXEnhancedUserInterface,kCFBooleanFalse)!=kAXErrorSuccess)
            burst->restore=NO;
    }
    ++burst->users;
    [burst->lock unlock];
    return burst;
}

static void hwm_ax_app_end(TanaAXAppBurst *burst)
{
    if(!burst) return;
    [burst->lock lock];
    if(!--burst->users && burst->restore) {
        AXUIElementSetAttributeValue(burst->app,kAXEnhancedUserInterface,kCFBooleanTrue);
        burst->restore=NO;
    }
    [burst->lock unlock];
    os_unfair_lock_lock(&hwm_ax_lock);
    if(!--burst->runners) [hwm_ax_app_bursts removeObjectIdenticalTo:burst];
    os_unfair_lock_unlock(&hwm_ax_lock);
}

static void hwm_ax_run(TanaAXJob *job)
{
    // Electron and friends resize in slow steps while "enhanced UI" is on.
    // It is switched off once for the whole burst rather than around every size.
    for(;;) {
        TanaAXAppBurst *burst=hwm_ax_app_begin(job->app);
        for(;;) {
            os_unfair_lock_lock(&hwm_ax_lock);
            if(!job->pending) { os_unfair_lock_unlock(&hwm_ax_lock); break; }
            CGSize size=job->size;
            uint64_t epoch=job->epoch;
            job->pending=NO; job->claimed=YES; job->claimed_epoch=epoch;
            os_unfair_lock_unlock(&hwm_ax_lock);
#ifdef HWM_AX_TESTING
            if(hwm_ax_test_before_issue) hwm_ax_test_before_issue(epoch);
#endif
            /* AXValue creation is local.  The lock below is the issue boundary:
             * cancellation can still win until `issued` becomes true, but never
             * waits for an AX round trip that has already crossed that boundary. */
            CFTypeRef value=AXValueCreate(kAXValueTypeCGSize,(void *)&size);
            os_unfair_lock_lock(&hwm_ax_lock);
            bool cancelled=epoch<=job->cancel_through;
            if(job->claimed && job->claimed_epoch==epoch) job->claimed=NO;
            if(!cancelled && value) job->issued=YES;
            os_unfair_lock_unlock(&hwm_ax_lock);
            if(cancelled || !value) { if(value) CFRelease(value); continue; }
            uint64_t began=read_os_timer();
            AXUIElementSetAttributeValue(job->window,kAXSizeAttribute,value); CFRelease(value);
            double ms=(double)(read_os_timer()-began)*1000/(double)read_os_freq();
            ++hwm_ax_resizes_sent; if(ms>hwm_ax_resize_max_ms) hwm_ax_resize_max_ms=ms;
            os_unfair_lock_lock(&hwm_ax_lock);
            job->issued=NO;
            os_unfair_lock_unlock(&hwm_ax_lock);
        }
        hwm_ax_app_end(burst);
        /* Keep the runner's ownership until restoration finishes. Otherwise a new
         * runner can observe the temporary setting and race the old restore. */
        os_unfair_lock_lock(&hwm_ax_lock);
        bool again=job->pending;
        if(!again) job->running=NO;
        os_unfair_lock_unlock(&hwm_ax_lock);
        if(!again) break;
    }
}

/* Ask a window for a size. Returns at once; position is never set here, because
 * AX placement clamps to the visible screen and the strip lives beyond it. */
static void hwm_ax_resize(uint32_t wid,AXUIElementRef window,AXUIElementRef app,CGSize size)
{
    if(!wid || !window) return;
    os_unfair_lock_lock(&hwm_ax_lock);
    if(!hwm_ax_jobs) hwm_ax_jobs=[NSMutableDictionary new];
    TanaAXJob *job=hwm_ax_jobs[@(wid)];
    if(job && !CFEqual(job->window,window)) { job=nil; } // The id was reused by a new window.
    if(!job) {
        if(hwm_ax_jobs.count>128) {
            for(NSNumber *key in hwm_ax_jobs.allKeys) if(!((TanaAXJob *)hwm_ax_jobs[key])->running) [hwm_ax_jobs removeObjectForKey:key];
        }
        job=[[TanaAXJob new] autorelease];
        job->window=CFRetain(window); job->app=app ? CFRetain(app) : NULL;
        hwm_ax_jobs[@(wid)]=job;
    }
    if(job->pending) ++hwm_ax_resizes_coalesced;
    job->size=size; job->pending=YES; ++job->epoch;
    bool start=!job->running;
    if(start) { job->running=YES; [job retain]; }
    os_unfair_lock_unlock(&hwm_ax_lock);
    if(start) dispatch_async(hwm_ax_queue(),^{ hwm_ax_run(job); [job release]; });
}

/* Discard a queued/coalesced resize when native interaction takes ownership.
 * Returns false only when an AX SetSize has already passed the issue fence and
 * therefore cannot be interrupted without blocking the caller. */
static bool hwm_ax_cancel_resize(uint32_t wid)
{
    if(!wid) return true;
    os_unfair_lock_lock(&hwm_ax_lock);
    TanaAXJob *job=hwm_ax_jobs[@(wid)];
    if(!job) { os_unfair_lock_unlock(&hwm_ax_lock); return true; }
    job->cancel_through=job->epoch;
    job->pending=NO;
    bool cancellable=!job->issued;
    os_unfair_lock_unlock(&hwm_ax_lock);
    return cancellable;
}

/* True while a size request for this window has not been answered yet. */
static bool hwm_ax_resize_busy(uint32_t wid)
{
    os_unfair_lock_lock(&hwm_ax_lock);
    TanaAXJob *job=hwm_ax_jobs[@(wid)];
    bool busy=job && (job->running || job->pending);
    os_unfair_lock_unlock(&hwm_ax_lock);
    return busy;
}

/* Press a window's close button. AXPress can wait on a save sheet or a busy
 * app for a long time; nothing in the strip waits with it. */
static void hwm_ax_close(AXUIElementRef window)
{
    if(!window) return;
    CFRetain(window);
    dispatch_async(hwm_ax_queue(),^{
        CFTypeRef button=NULL;
        AXUIElementCopyAttributeValue(window,kAXCloseButtonAttribute,&button);
        if(button) { AXUIElementPerformAction(button,kAXPressAction); CFRelease(button); }
        CFRelease(window);
    });
}

/* A window's title without waiting for its app. The first request returns the
 * fallback and starts a fetch; `ready` runs (on the AX queue) when a new title
 * arrives so the caller can redraw. Titles are refreshed at most every 2 s. */
static NSString *hwm_ax_title(uint32_t wid,AXUIElementRef window,NSString *fallback,double now,void (^ready)(uint32_t wid,NSString *title))
{
    NSString *result=fallback ?: @"";
    if(!wid || !window) return result;
    os_unfair_lock_lock(&hwm_ax_lock);
    if(!hwm_ax_titles) hwm_ax_titles=[NSMutableDictionary new];
    NSArray *entry=hwm_ax_titles[@(wid)];
    if(entry && [entry[0] length]) result=[[entry[0] retain] autorelease];
    bool fetching=entry && [entry[2] boolValue];
    bool fetch=!entry || (!fetching && now-[entry[1] doubleValue]>2);
    if(!hwm_ax_title_waiters) hwm_ax_title_waiters=[NSMutableDictionary new];
    if(fetch) {
        if(hwm_ax_titles.count>256) { [hwm_ax_titles removeAllObjects]; [hwm_ax_title_waiters removeAllObjects]; }
        hwm_ax_titles[@(wid)]=@[entry ? entry[0] : @"",@(now),@YES];
    }
    /* Every caller that asked while the fetch is in flight is told when it
     * lands, not only the one that started it. */
    if((fetch || fetching) && ready) {
        NSMutableArray *waiters=hwm_ax_title_waiters[@(wid)];
        if(!waiters) { waiters=[NSMutableArray array]; hwm_ax_title_waiters[@(wid)]=waiters; }
        void (^copied)(uint32_t,NSString *)=[ready copy];
        [waiters addObject:copied];
        [copied release];
    }
    os_unfair_lock_unlock(&hwm_ax_lock);
    if(fetch) {
        CFRetain(window);
        dispatch_async(hwm_ax_queue(),^{
            CFTypeRef value=NULL;
            AXUIElementCopyAttributeValue(window,kAXTitleAttribute,&value);
            NSString *title=value && CFGetTypeID(value)==CFStringGetTypeID() ? [[(NSString *)value copy] autorelease] : @"";
            if(value) CFRelease(value);
            CFRelease(window);
            os_unfair_lock_lock(&hwm_ax_lock);
            NSArray *previous=hwm_ax_titles[@(wid)];
            bool changed=!previous || ![previous[0] isEqual:title];
            /* A title change reported while this was in flight may be newer
             * than what was read: it stays expired, so it is fetched again. */
            bool expired=previous && [previous[1] doubleValue]==-INFINITY;
            hwm_ax_titles[@(wid)]=@[title,expired ? @(-INFINITY) : @(now),@NO];
            NSArray *waiters=[[hwm_ax_title_waiters[@(wid)] retain] autorelease];
            [hwm_ax_title_waiters removeObjectForKey:@(wid)];
            os_unfair_lock_unlock(&hwm_ax_lock);
            if(changed || expired) for(void (^done)(uint32_t,NSString *) in waiters) done(wid,title);
        });
    }
    return result;
}
/* The title last fetched for a window, without asking its app: nil when none
 * was ever requested. *stale is set once the window has reported a new title
 * that has not been fetched yet. */
static NSString *hwm_ax_title_peek(uint32_t wid,bool *stale)
{
    os_unfair_lock_lock(&hwm_ax_lock);
    NSArray *entry=hwm_ax_titles[@(wid)];
    NSString *title=entry ? [[entry[0] retain] autorelease] : nil;
    if(stale) *stale=entry && ![entry[2] boolValue] && [entry[1] doubleValue]==-INFINITY;
    os_unfair_lock_unlock(&hwm_ax_lock);
    return title;
}
/* The window says its title changed: the next request fetches it afresh. */
static void hwm_ax_title_expire(uint32_t wid)
{
    os_unfair_lock_lock(&hwm_ax_lock);
    NSArray *entry=hwm_ax_titles[@(wid)];
    // Also while a fetch is in flight: it may have read the old title.
    if(entry) hwm_ax_titles[@(wid)]=@[entry[0],@(-INFINITY),entry[2]];
    os_unfair_lock_unlock(&hwm_ax_lock);
}
