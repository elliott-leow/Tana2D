/* Deterministic legacy-helper opacity failure and retry. */
#import <Cocoa/Cocoa.h>
static void capture_fade_retry(dispatch_block_t work);
#define HWM_FADE_RETRY_WAKE(work) capture_fade_retry(work)
#define main strip_runtime_test_main
#include "strip_runtime_test.m"
#undef main

static dispatch_block_t retry_work;
static unsigned scheduled;
static void capture_fade_retry(dispatch_block_t work)
{
    assert(!retry_work); retry_work=[work copy]; ++scheduled;
}
static void fire_retry(void)
{
    assert(retry_work); dispatch_block_t work=retry_work; retry_work=nil; work(); [work release];
}

int main(void)
{
    @autoreleasepool {
        reset(); struct window *w=&windows[0]; w->floating=true;
        plane_alpha_supported=true; ordered_fade=false;
        w->strip_alpha=0; w->strip_rule_alpha=0; alphas[0]=1;
        assert(hwm_alpha_transition(w,1,.4,.16));
        clock_now+=.05; assert(hwm_render_transitions(clock_now));
        float accepted=alphas[0]; assert(accepted<1 && accepted>.4);
        fail_opacity=true; clock_now+=.02;
        assert(!hwm_render_transitions(clock_now));
        assert(w->strip_fade_duration<0 && scheduled==1 && hwm_transitions_live);
        int writes=opacity_writes[0];
        /* A floating window without a managed alpha owner is skipped by the
         * global resync; the retry must survive that pass. */
        hwm_alpha_resync_flush(); assert(w->strip_fade_duration<0 && alphas[0]==accepted);
        for(int i=0;i<10;i++) { clock_now+=.01; assert(!hwm_render_transitions(clock_now)); }
        assert(opacity_writes[0]==writes && scheduled==1);
        fire_retry(); fail_opacity=false; clock_now+=.16;
        assert(!hwm_render_transitions(clock_now));
        assert(alphas[0]==.4f && w->strip_fade_duration==0 && !hwm_transitions_live);
        /* Repeated failures are spaced, not attempted at display rate. */
        assert(hwm_alpha_transition(w,.4,.8,.16)); fail_opacity=true;
        clock_now+=.02; hwm_render_transitions(clock_now); writes=opacity_writes[0];
        fire_retry(); clock_now+=.26; hwm_render_transitions(clock_now);
        assert(opacity_writes[0]==writes+1 && scheduled==3);
        writes=opacity_writes[0]; clock_now+=.01; hwm_render_transitions(clock_now);
        assert(opacity_writes[0]==writes);
        fire_retry(); fail_opacity=false; clock_now+=.25; hwm_render_transitions(clock_now);
        assert(alphas[0]==.8f && !w->strip_fade_duration);
        /* A helper accepting a record but failing its immediate batch must
         * also preserve the retry; the backend can reconnect later. */
        assert(hwm_alpha_transition(w,.8,.6,.16)); sa_batch_fails=true;
        clock_now+=.02; hwm_render_transitions(clock_now);
        assert(w->strip_fade_duration<0 && !hwm_backend_ok);
        fire_retry(); sa_batch_fails=false; hwm_backend_ok=true;
        clock_now+=.26; hwm_render_transitions(clock_now);
        assert(alphas[0]==.6f && !w->strip_fade_duration);
        /* A newer immediate change supersedes a retry. */
        assert(hwm_alpha_transition(w,.8,.5,.16)); fail_opacity=true;
        clock_now+=.02; hwm_render_transitions(clock_now);
        fail_opacity=false; assert(hwm_alpha_transition(w,.8,1,0));
        fire_retry(); clock_now+=.3; hwm_render_transitions(clock_now);
        assert(alphas[0]==1 && !w->strip_fade_duration);
        // The last sample can succeed locally but fail when the entire
        // frame is released. Preserve the exact custom alpha, even though
        // this floating window has no managed dim or opacity rule.
        hwm_batch_hold=true; assert(hwm_alpha_transition(w,1,.45,.16));
        clock_now+=.17; hwm_render_transitions(clock_now);
        assert(!w->strip_fade_duration && w->strip_fade_delivery==hwm_fade_delivery);
        sa_batch_fails=true; hwm_batch_release(); sa_batch_fails=false;
        assert(!hwm_backend_ok && w->strip_fade_duration<0 && hwm_transitions_live);
        alphas[0]=1; hwm_backend_ok=true; hwm_alpha_resync_flush();
        fire_retry(); clock_now+=.26; hwm_render_transitions(clock_now);
        assert(alphas[0]==.45f && !w->strip_fade_duration);
        hwm_batch_hold=true; assert(hwm_alpha_transition(w,.45,1,.16));
        clock_now+=.17; hwm_render_transitions(clock_now); hwm_batch_release();
        ++hwm_fade_delivery; // Successful settle before an unrelated failure.
        hwm_batch_failed();
        assert(!w->strip_fade_duration && !retry_work);
        puts("window transition retry tests passed");
    }
}
