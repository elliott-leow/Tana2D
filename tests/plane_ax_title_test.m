/* Deterministic AX title reads; never queries another application's UI. */
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>
static AXError fake_copy(AXUIElementRef element,CFStringRef attr,CFTypeRef *out);
static bool fake_enhanced(AXUIElementRef app) { (void)app; return false; }
static uint64_t fake_timer(void) { return 0; }
static uint64_t fake_freq(void) { return 1; }
static const CFStringRef kAXEnhancedUserInterface=CFSTR("AXEnhancedUserInterface");
#define HWM_AX_TESTING 1
#define AXUIElementCopyAttributeValue fake_copy
#define ax_enhanced_userinterface fake_enhanced
#define read_os_timer fake_timer
#define read_os_freq fake_freq
#include "../src/strip_ax_async.m"
#undef AXUIElementCopyAttributeValue

static dispatch_semaphore_t old_started,old_continue,new_completed;
static _Atomic bool block_old, block_new, fail_read;
static _Atomic unsigned old_calls,new_calls,reads,retry_calls;
struct window {
    uint32_t id;
    AXUIElementRef ref;
    CFStringRef title;
    bool title_stale,strip_ruled,strip_rule_waiting;
    double strip_added;
};
static double rule_time=100;
static _Atomic unsigned rule_posts;
#define hwm_now() rule_time
#define event_loop_post(loop,type,context,param) do { assert((uintptr_t)(context)==71); ++rule_posts; } while(0)
#include "../src/plane_rule_title.m"
#undef event_loop_post
#undef hwm_now
static dispatch_block_t retry_work;
static dispatch_semaphore_t retry_scheduled;
static void capture_retry(dispatch_block_t retry) {
    assert(!retry_work); retry_work=[retry copy]; dispatch_semaphore_signal(retry_scheduled);
}
static void run_retry(void) { assert(retry_work); dispatch_block_t work=retry_work; retry_work=nil; work(); [work release]; }
static AXError fake_copy(AXUIElementRef element,CFStringRef attr,CFTypeRef *out)
{
    assert(CFEqual(attr,kAXTitleAttribute)); ++reads;
    if(CFEqual(element,CFSTR("old-window"))) {
        if(atomic_load(&block_old)) {
            dispatch_semaphore_signal(old_started);
            dispatch_semaphore_wait(old_continue,DISPATCH_TIME_FOREVER);
        }
        *out=CFRetain(CFSTR("Old title")); return kAXErrorSuccess;
    }
    if(atomic_load(&block_new)) { dispatch_semaphore_signal(old_started); dispatch_semaphore_wait(old_continue,DISPATCH_TIME_FOREVER); }
    if(atomic_load(&fail_read)) { *out=NULL; return kAXErrorFailure; }
    *out=(CFTypeRef)[[NSString alloc] initWithFormat:@"New %@",@"title"]; return kAXErrorSuccess;
}
static void wait_signal(dispatch_semaphore_t sem) { assert(!dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))); }
static void idle(uint32_t wid)
{
    for(int i=0;i<2000;i++) {
        os_unfair_lock_lock(&hwm_ax_lock);
        NSArray *entry=hwm_ax_titles[@(wid)]; bool running=entry && [entry[2] boolValue];
        os_unfair_lock_unlock(&hwm_ax_lock);
        if(!running) return;
        usleep(1000);
    }
    assert(!"title did not finish");
}
int main(void)
{
    @autoreleasepool {
        old_started=dispatch_semaphore_create(0);old_continue=dispatch_semaphore_create(0);new_completed=dispatch_semaphore_create(0);
        AXUIElementRef old=(AXUIElementRef)CFSTR("old-window"),fresh=(AXUIElementRef)CFSTR("new-window");
        atomic_store(&block_old,true);
        hwm_ax_title(42,old,@"old fallback",0,^(uint32_t wid,NSString *title) { (void)wid;(void)title;++old_calls; });
        wait_signal(old_started);
        NSString *initial=hwm_ax_title(42,fresh,@"new fallback",.1,^(uint32_t wid,NSString *title) {
            assert(wid==42 && [title isEqual:@"New title"]); ++new_calls; dispatch_semaphore_signal(new_completed);
        });
        assert([initial isEqual:@"new fallback"]);
        wait_signal(new_completed); idle(42);
        dispatch_semaphore_signal(old_continue);
        /* Wait for the stale worker to finish, then verify it cannot replace
         * the new entry or deliver its old callback. */
        dispatch_barrier_sync(hwm_ax_queue(),^{});
        assert([hwm_ax_title_peek(42,NULL) isEqual:@"New title"]);
        assert(old_calls==0 && new_calls==1);
        assert(!hwm_ax_title_peek_window(42,old,NULL));
        assert([hwm_ax_title_peek_window(42,fresh,NULL) isEqual:@"New title"]);
        atomic_store(&fail_read,true);
        assert([hwm_ax_title(42,fresh,@"fallback",3,nil) isEqual:@"New title"]);
        idle(42); assert([hwm_ax_title_peek(42,NULL) isEqual:@"New title"]);
        hwm_ax_title_expire(42); bool stale=false;
        assert([hwm_ax_title_peek_window(42,fresh,&stale) isEqual:@"New title"] && stale);
        unsigned before=reads;
        hwm_ax_title(42,fresh,@"fallback",3.5,nil);
        dispatch_barrier_sync(hwm_ax_queue(),^{}); assert(reads==before);
        hwm_ax_title(42,fresh,@"fallback",5.1,nil); idle(42);
        assert(reads==before+1);
        assert([hwm_ax_title_peek_window(42,fresh,&stale) isEqual:@"New title"] && stale);
        atomic_store(&fail_read,false);
        dispatch_semaphore_t refreshed=dispatch_semaphore_create(0);
        hwm_ax_title(42,fresh,@"fallback",7.2,^(uint32_t wid,NSString *title) {
            assert(wid==42 && [title isEqual:@"New title"]); dispatch_semaphore_signal(refreshed);
        });
        wait_signal(refreshed); idle(42);
        assert([hwm_ax_title_peek_window(42,fresh,&stale) isEqual:@"New title"] && !stale);
        /* Cache capacity eviction must not let an already-running read
         * repopulate or overwrite a later entry for the same id. */
        hwm_ax_title(43,old,@"",10,^(uint32_t wid,NSString *title) { (void)wid;(void)title; ++old_calls; });
        wait_signal(old_started);
        os_unfair_lock_lock(&hwm_ax_lock);
        TanaAXTitleIdentity *dummy=[[[TanaAXTitleIdentity alloc] init] autorelease];
        dummy->window=CFRetain(fresh);
        for(unsigned i=1000;i<1260;i++) hwm_ax_titles[@(i)]=@[@"x",@0,@NO,dummy];
        os_unfair_lock_unlock(&hwm_ax_lock);
        hwm_return_browser_window=42;
        hwm_ax_title(44,fresh,@"",10,nil);
        assert([hwm_ax_title_peek(42,NULL) isEqual:@"New title"]);
        hwm_return_browser_window=0;
        hwm_ax_title(43,fresh,@"",10,nil); idle(43);
        dispatch_semaphore_signal(old_continue); dispatch_barrier_sync(hwm_ax_queue(),^{});
        assert([hwm_ax_title_peek_window(43,fresh,NULL) isEqual:@"New title"] && old_calls==0);
        /* A first-read failure remains stale and its waiter retries once the
         * backoff fires; it never delivers an empty placeholder as a title. */
        retry_scheduled=dispatch_semaphore_create(0); hwm_ax_test_title_retry=^(dispatch_block_t work) { capture_retry(work); };
        atomic_store(&fail_read,true); dispatch_semaphore_t recovered=dispatch_semaphore_create(0);
        hwm_ax_title(52,fresh,@"fallback",20,^(uint32_t wid,NSString *title) {
            assert(wid==52 && [title isEqual:@"New title"]); ++retry_calls; dispatch_semaphore_signal(recovered);
        });
        wait_signal(retry_scheduled); idle(52);
        assert([hwm_ax_title_peek_window(52,fresh,&stale) isEqual:@""] && stale);
        before=reads; hwm_ax_title(52,fresh,@"fallback",21,nil);
        dispatch_barrier_sync(hwm_ax_queue(),^{}); assert(reads==before);
        atomic_store(&fail_read,false); run_retry(); wait_signal(recovered); idle(52);
        assert(retry_calls==1 && [hwm_ax_title_peek_window(52,fresh,&stale) isEqual:@"New title"] && !stale);
        /* A newer invalidation or eviction invalidates a previously queued
         * retry, including its retained prior title and callbacks. */
        for(int mode=0;mode<2;mode++) {
            hwm_ax_title_expire(52); atomic_store(&fail_read,true);
            hwm_ax_title(52,fresh,@"",30+mode*10,^(uint32_t wid,NSString *title) { (void)wid;(void)title;++retry_calls; });
            wait_signal(retry_scheduled); idle(52);
            if(mode==0) hwm_ax_title_expire(52);
            else { os_unfair_lock_lock(&hwm_ax_lock); [hwm_ax_titles removeObjectForKey:@52]; os_unfair_lock_unlock(&hwm_ax_lock); }
            atomic_store(&fail_read,false); run_retry(); dispatch_barrier_sync(hwm_ax_queue(),^{});
            assert(retry_calls==1);
            if(mode==0) { hwm_ax_title(52,fresh,@"",35,nil); idle(52); }
        }
        atomic_store(&block_new,true);
        hwm_ax_title(53,fresh,@"",50,^(uint32_t wid,NSString *title) {
            assert(wid==53 && [title isEqual:@"New title"]); ++retry_calls; dispatch_semaphore_signal(recovered);
        });
        wait_signal(old_started); hwm_ax_title_expire(53);
        atomic_store(&block_new,false); dispatch_semaphore_signal(old_continue);
        wait_signal(retry_scheduled); idle(53); assert(retry_calls==1);
        run_retry(); wait_signal(recovered); idle(53); assert(retry_calls==2);
        // A focused browser title is prefetched without a UI callback.
        // A second tab change during the request must still refresh it.
        atomic_store(&block_new,true);
        hwm_ax_title(55,fresh,nil,55,nil);
        wait_signal(old_started); hwm_ax_title_expire(55);
        atomic_store(&block_new,false); dispatch_semaphore_signal(old_continue);
        wait_signal(retry_scheduled); idle(55);
        (void)hwm_ax_title_peek(55,&stale); assert(stale);
        run_retry(); idle(55);
        assert([hwm_ax_title_peek(55,&stale) isEqual:@"New title"] && !stale);
        // Rapid switches may also invalidate the retry. An ordinary page
        // must eventually stop looking like an unavailable Docs title.
        atomic_store(&block_new,true);
        hwm_ax_title(56,fresh,nil,56,nil);
        for(int i=0;i<3;i++) {
            wait_signal(old_started);
            hwm_ax_title_expire(56);
            hwm_ax_title(56,fresh,nil,56+i*.02,nil);
            dispatch_semaphore_signal(old_continue);
            wait_signal(retry_scheduled);
            if(i==2) atomic_store(&block_new,false);
            run_retry();
        }
        idle(56);
        assert([hwm_ax_title_peek(56,&stale) isEqual:@"New title"] && !stale);

        // A title change while a failed read is backing off supersedes
        // its callbacks. It must not discard the next request as well.
        atomic_store(&fail_read,true);
        hwm_ax_title(57,fresh,nil,60,nil);
        wait_signal(retry_scheduled); idle(57);
        hwm_ax_title_expire(57);
        run_retry(); dispatch_barrier_sync(hwm_ax_queue(),^{});
        before=reads;
        hwm_ax_title(57,fresh,nil,60.1,^(uint32_t wid,NSString *title) {
            assert(wid==57 && [title isEqual:@"New title"]); dispatch_semaphore_signal(recovered);
        });
        wait_signal(retry_scheduled);
        assert(reads==before);
        atomic_store(&fail_read,false);
        run_retry(); wait_signal(recovered); idle(57);
        assert([hwm_ax_title_peek(57,&stale) isEqual:@"New title"] && !stale);
        // Closing and reusing an ID while its title is pending must
        // neither notify the old caller nor evict the replacement title.
        atomic_store(&block_old,true);
        hwm_ax_title(58,old,nil,64,^(uint32_t wid,NSString *title) { (void)wid; (void)title; ++old_calls; });
        wait_signal(old_started);
        hwm_ax_retire(58,old);
        hwm_ax_title(58,fresh,nil,65,nil); idle(58);
        hwm_ax_retire(58,old);
        dispatch_semaphore_signal(old_continue);
        dispatch_barrier_sync(hwm_ax_queue(),^{});
        assert(!old_calls && [hwm_ax_title_peek(58,&stale) isEqual:@"New title"] && !stale);
        hwm_ax_retire(58,fresh);
        assert(!hwm_ax_title_peek(58,NULL));

        // A permanently inaccessible window cannot queue retries forever.
        atomic_store(&fail_read,true); before=reads;
        hwm_ax_title(54,fresh,@"fallback",60,^(uint32_t wid,NSString *title) { (void)wid; (void)title; assert(false); });
        wait_signal(retry_scheduled); idle(54); run_retry();
        dispatch_barrier_sync(hwm_ax_queue(),^{});
        assert(reads==before+2 && !retry_work);
        hwm_ax_test_title_retry=nil;
        // A rule must never wait for a busy app or use an old AX title.
        atomic_store(&fail_read,false);
        struct window w={.id=71,.ref=fresh,.title=CFSTR("Original"),.strip_added=99};
        before=reads;
        assert([hwm_rule_title(&w,false) isEqual:@"Original"] && reads==before);
        w.title_stale=true;
        atomic_store(&block_new,true);
        assert(!hwm_rule_title(&w,false));
        wait_signal(old_started);
        assert(!hwm_rule_title(&w,false) && !hwm_rule_title(&w,true));
        assert(reads==before+1 && !rule_posts);
        hwm_rule_applied(&w,true,false);
        assert(w.strip_ruled && hwm_rule_can_refresh(&w));
        dispatch_semaphore_signal(old_continue);
        dispatch_barrier_sync(hwm_ax_queue(),^{});
        assert(rule_posts==1 && [hwm_rule_title(&w,true) isEqual:@"New title"]);
        w.ref=old;
        assert(!hwm_rule_title(&w,true));
        w.ref=fresh;
        rule_time=103;
        assert(!hwm_rule_can_refresh(&w));
        rule_time=100;
        hwm_rule_applied(&w,true,true);
        assert(!hwm_rule_can_refresh(&w));
        hwm_ax_retire(71,fresh);
        puts("AX title identity, rule admission and failure tests passed");
    }
}
