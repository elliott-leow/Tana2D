/* Cancellation boundary tests for coalesced asynchronous AX resizes. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

static AXError test_AXUIElementSetAttributeValue(AXUIElementRef element,CFStringRef attribute,CFTypeRef value);
static bool test_ax_enhanced_userinterface(AXUIElementRef app);
static uint64_t test_read_os_timer(void);
static uint64_t test_read_os_freq(void);
static const CFStringRef kAXEnhancedUserInterface=CFSTR("AXEnhancedUserInterface");

#define HWM_AX_TESTING 1
#define AXUIElementSetAttributeValue test_AXUIElementSetAttributeValue
#define ax_enhanced_userinterface test_ax_enhanced_userinterface
#define read_os_timer test_read_os_timer
#define read_os_freq test_read_os_freq
#include "../src/strip_ax_async.m"
#undef read_os_freq
#undef read_os_timer
#undef ax_enhanced_userinterface
#undef AXUIElementSetAttributeValue

static dispatch_semaphore_t claimed,allow_claim,issued,allow_issue;
static _Atomic unsigned size_calls;
static CGSize last_size;
static os_unfair_lock size_lock=OS_UNFAIR_LOCK_INIT;
static dispatch_semaphore_t restoring,allow_restore;
static _Atomic bool enhanced_state,block_restore,fail_disable,second_state;
static AXUIElementRef second_app;
static _Atomic unsigned restore_calls;

static AXError test_AXUIElementSetAttributeValue(AXUIElementRef element,CFStringRef attribute,CFTypeRef value)
{
    (void)element;
    if(CFEqual(attribute,kAXEnhancedUserInterface)) {
        bool enabled=CFEqual(value,kCFBooleanTrue);
        if(second_app && CFEqual(element,second_app)) { atomic_store(&second_state,enabled); return kAXErrorSuccess; }
        if(!enabled && atomic_load(&fail_disable)) return kAXErrorFailure;
        if(enabled) ++restore_calls;
        if(enabled && atomic_load(&block_restore)) {
            dispatch_semaphore_signal(restoring);
            dispatch_semaphore_wait(allow_restore,DISPATCH_TIME_FOREVER);
        }
        atomic_store(&enhanced_state,enabled);
    }
    if(CFEqual(attribute,kAXSizeAttribute)) {
        CGSize size; assert(AXValueGetValue((AXValueRef)value,kAXValueTypeCGSize,&size));
        os_unfair_lock_lock(&size_lock); last_size=size; os_unfair_lock_unlock(&size_lock);
        ++size_calls;
        dispatch_semaphore_signal(issued);
        dispatch_semaphore_wait(allow_issue,DISPATCH_TIME_FOREVER);
    }
    return kAXErrorSuccess;
}

static bool test_ax_enhanced_userinterface(AXUIElementRef app) { return second_app && CFEqual(app,second_app) ? atomic_load(&second_state) : atomic_load(&enhanced_state); }
static uint64_t test_read_os_timer(void) { return 0; }
static uint64_t test_read_os_freq(void) { return 1; }

static void expect_signal(dispatch_semaphore_t semaphore)
{
    assert(dispatch_semaphore_wait(semaphore,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0);
}

static void wait_idle(uint32_t wid)
{
    for(unsigned attempt=0;attempt<2000;attempt++) {
        if(!hwm_ax_resize_busy(wid)) return;
        usleep(1000);
    }
    assert(!"AX worker did not drain");
}

static void reset_ax(void)
{
    hwm_ax_test_before_issue=nil;
    os_unfair_lock_lock(&hwm_ax_lock);
    [hwm_ax_jobs release]; hwm_ax_jobs=nil;
    os_unfair_lock_unlock(&hwm_ax_lock);
    claimed=dispatch_semaphore_create(0);
    allow_claim=dispatch_semaphore_create(0);
    issued=dispatch_semaphore_create(0);
    allow_issue=dispatch_semaphore_create(0);
    atomic_store(&size_calls,0);
    last_size=CGSizeZero;
    restoring=dispatch_semaphore_create(0); allow_restore=dispatch_semaphore_create(0);
    atomic_store(&enhanced_state,false); atomic_store(&block_restore,false);
    atomic_store(&fail_disable,false); atomic_store(&second_state,false); atomic_store(&restore_calls,0); second_app=NULL;
}

static void submit(uint32_t wid,CGSize size)
{
    AXUIElementRef window=AXUIElementCreateApplication(getpid());
    assert(window);
    hwm_ax_resize(wid,window,NULL,size);
    CFRelease(window);
}

static void test_pending_cancel(void)
{
    reset_ax();
    const uint32_t wid=91;
    os_unfair_lock_lock(&hwm_ax_lock);
    hwm_ax_jobs=[NSMutableDictionary new];
    TanaAXJob *job=[TanaAXJob new];
    job->epoch=1; job->pending=YES;
    hwm_ax_jobs[@(wid)]=job;
    [job release];
    os_unfair_lock_unlock(&hwm_ax_lock);
    assert(hwm_ax_cancel_resize(wid));
    os_unfair_lock_lock(&hwm_ax_lock);
    job=hwm_ax_jobs[@(wid)];
    assert(!job->pending && job->cancel_through==1 && !job->issued);
    os_unfair_lock_unlock(&hwm_ax_lock);
}

static void test_dequeued_cancel(void)
{
    reset_ax();
    hwm_ax_test_before_issue=^(uint64_t epoch) {
        assert(epoch==1); dispatch_semaphore_signal(claimed);
        dispatch_semaphore_wait(allow_claim,DISPATCH_TIME_FOREVER);
    };
    submit(92,CGSizeMake(410,300));
    expect_signal(claimed);
    assert(hwm_ax_cancel_resize(92));
    dispatch_semaphore_signal(allow_claim);
    wait_idle(92);
    assert(atomic_load(&size_calls)==0);
}

static void test_retire_while_claimed(void)
{
    reset_ax();
    AXUIElementRef old=AXUIElementCreateApplication(getpid());
    AXUIElementRef replacement=AXUIElementCreateApplication(getpid()+1);
    hwm_ax_test_before_issue=^(uint64_t epoch) {
        (void)epoch; dispatch_semaphore_signal(claimed);
        dispatch_semaphore_wait(allow_claim,DISPATCH_TIME_FOREVER);
    };
    hwm_ax_resize(1001,old,NULL,CGSizeMake(420,300));
    expect_signal(claimed);
    hwm_ax_retire(1001,replacement);
    assert(hwm_ax_resize_busy(1001)); // A mismatched destroy is stale.
    hwm_ax_retire(1001,old);
    assert(!hwm_ax_resize_busy(1001));
    dispatch_semaphore_signal(allow_claim);
    dispatch_barrier_sync(hwm_ax_queue(),^{});
    assert(!atomic_load(&size_calls));
    hwm_ax_test_before_issue=nil;
    hwm_ax_resize(1001,replacement,NULL,CGSizeMake(700,480));
    expect_signal(issued);
    hwm_ax_retire(1001,old);
    assert(hwm_ax_resize_busy(1001));
    dispatch_semaphore_signal(allow_issue); wait_idle(1001);
    assert(atomic_load(&size_calls)==1);
    CFRelease(replacement); CFRelease(old);
}

static void test_new_resize_after_cancel(void)
{
    reset_ax();
    hwm_ax_test_before_issue=^(uint64_t epoch) {
        assert(epoch==1 || epoch==2); dispatch_semaphore_signal(claimed);
        dispatch_semaphore_wait(allow_claim,DISPATCH_TIME_FOREVER);
    };
    submit(93,CGSizeMake(410,300));
    expect_signal(claimed);
    assert(hwm_ax_cancel_resize(93));
    submit(93,CGSizeMake(620,480));
    dispatch_semaphore_signal(allow_claim); // Let the cancelled epoch reach its fence.
    expect_signal(claimed);                 // The new epoch must survive cancellation.
    dispatch_semaphore_signal(allow_claim);
    expect_signal(issued);
    dispatch_semaphore_signal(allow_issue);
    wait_idle(93);
    assert(atomic_load(&size_calls)==1);
    assert(CGSizeEqualToSize(last_size,CGSizeMake(620,480)));
}

static void test_issued_resize_is_not_cancellable(void)
{
    reset_ax();
    submit(94,CGSizeMake(700,500));
    expect_signal(issued); // The worker set `issued` before entering this stub.
    assert(!hwm_ax_cancel_resize(94));
    dispatch_semaphore_signal(allow_issue);
    wait_idle(94);
    assert(atomic_load(&size_calls)==1);
}

static void test_new_request_waits_for_enhanced_ui_restore(void)
{
    reset_ax();
    atomic_store(&enhanced_state,true); atomic_store(&block_restore,true);
    AXUIElementRef window=AXUIElementCreateApplication(getpid());
    hwm_ax_resize(95,window,window,CGSizeMake(410,300));
    expect_signal(issued); dispatch_semaphore_signal(allow_issue);
    expect_signal(restoring);
    hwm_ax_resize(95,window,window,CGSizeMake(620,480));
    /* The previous worker still owns the app setting until restore returns. */
    assert(dispatch_semaphore_wait(issued,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC))!=0);
    atomic_store(&block_restore,false); dispatch_semaphore_signal(allow_restore);
    expect_signal(issued);
    assert(!atomic_load(&enhanced_state));
    dispatch_semaphore_signal(allow_issue); wait_idle(95);
    assert(atomic_load(&enhanced_state));
    CFRelease(window);
}

static void test_two_windows_share_enhanced_ui_lifetime(void)
{
    reset_ax(); atomic_store(&enhanced_state,true);
    AXUIElementRef app=AXUIElementCreateApplication(getpid());
    hwm_ax_resize(96,app,app,CGSizeMake(410,300));
    expect_signal(issued);
    hwm_ax_resize(97,app,app,CGSizeMake(620,480));
    expect_signal(issued);
    dispatch_semaphore_signal(allow_issue); wait_idle(96);
    assert(!atomic_load(&enhanced_state));
    dispatch_semaphore_signal(allow_issue); wait_idle(97);
    assert(atomic_load(&enhanced_state));
    CFRelease(app);
}

static void test_cancelled_window_does_not_restore_while_other_is_active(void)
{
    reset_ax(); atomic_store(&enhanced_state,true);
    AXUIElementRef app=AXUIElementCreateApplication(getpid());
    hwm_ax_resize(98,app,app,CGSizeMake(410,300)); expect_signal(issued);
    hwm_ax_test_before_issue=^(uint64_t epoch) {
        (void)epoch; dispatch_semaphore_signal(claimed);
        dispatch_semaphore_wait(allow_claim,DISPATCH_TIME_FOREVER);
    };
    hwm_ax_resize(99,app,app,CGSizeMake(620,480)); expect_signal(claimed);
    assert(hwm_ax_cancel_resize(99)); dispatch_semaphore_signal(allow_claim); wait_idle(99);
    assert(!atomic_load(&enhanced_state));
    dispatch_semaphore_signal(allow_issue); wait_idle(98);
    assert(atomic_load(&enhanced_state) && atomic_load(&size_calls)==1);
    hwm_ax_test_before_issue=nil; CFRelease(app);
}

static void test_failed_disable_does_not_restore(void)
{
    reset_ax(); atomic_store(&enhanced_state,true); atomic_store(&fail_disable,true);
    AXUIElementRef app=AXUIElementCreateApplication(getpid());
    hwm_ax_resize(100,app,app,CGSizeMake(410,300)); expect_signal(issued);
    dispatch_semaphore_signal(allow_issue); wait_idle(100);
    assert(atomic_load(&enhanced_state) && atomic_load(&restore_calls)==0);
    CFRelease(app);
}

static void test_other_app_proceeds_during_restore(void)
{
    reset_ax(); atomic_store(&enhanced_state,true); atomic_store(&block_restore,true);
    AXUIElementRef app=AXUIElementCreateApplication(getpid());
    second_app=AXUIElementCreateApplication(getpid()+1); atomic_store(&second_state,true);
    hwm_ax_resize(101,app,app,CGSizeMake(410,300)); expect_signal(issued);
    dispatch_semaphore_signal(allow_issue); expect_signal(restoring);
    hwm_ax_resize(102,second_app,second_app,CGSizeMake(620,480)); expect_signal(issued);
    assert(!atomic_load(&second_state));
    dispatch_semaphore_signal(allow_issue); wait_idle(102);
    assert(atomic_load(&second_state));
    atomic_store(&block_restore,false); dispatch_semaphore_signal(allow_restore); wait_idle(101);
    CFRelease(app); CFRelease(second_app); second_app=NULL;
}

static void test_other_window_reenters_during_restore(void)
{
    reset_ax(); atomic_store(&enhanced_state,true); atomic_store(&block_restore,true);
    AXUIElementRef app=AXUIElementCreateApplication(getpid());
    hwm_ax_resize(103,app,app,CGSizeMake(410,300)); expect_signal(issued);
    dispatch_semaphore_signal(allow_issue); expect_signal(restoring);
    hwm_ax_resize(104,app,app,CGSizeMake(620,480));
    assert(dispatch_semaphore_wait(issued,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC))!=0);
    atomic_store(&block_restore,false); dispatch_semaphore_signal(allow_restore);
    expect_signal(issued); assert(!atomic_load(&enhanced_state));
    dispatch_semaphore_signal(allow_issue); wait_idle(103); wait_idle(104);
    assert(atomic_load(&enhanced_state)); CFRelease(app);
}

int main(void)
{
    @autoreleasepool {
        test_pending_cancel();
        test_dequeued_cancel();
        test_retire_while_claimed();
        test_new_resize_after_cancel();
        test_issued_resize_is_not_cancellable();
        test_new_request_waits_for_enhanced_ui_restore();
        test_two_windows_share_enhanced_ui_lifetime();
        test_cancelled_window_does_not_restore_while_other_is_active();
        test_failed_disable_does_not_restore();
        test_other_app_proceeds_during_restore();
        test_other_window_reenters_during_restore();
        puts("plane AX cancel tests passed");
    }
    return 0;
}
