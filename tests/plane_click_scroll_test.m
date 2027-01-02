/* Exercise real scroll attribution and click admission with deterministic SLS. */
#define main strip_runtime_test_main
#include "strip_runtime_test.m"
#undef main

static void scroll(CGPoint p,int line,int point,int phase,int momentum)
{
    CGEventRef e=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitLine,1,0);
    assert(e); CGEventSetLocation(e,p);
    CGEventSetIntegerValueField(e,kCGScrollWheelEventDeltaAxis1,line);
    CGEventSetDoubleValueField(e,kCGScrollWheelEventPointDeltaAxis1,point);
    CGEventSetIntegerValueField(e,kCGScrollWheelEventScrollPhase,phase);
    CGEventSetIntegerValueField(e,kCGScrollWheelEventMomentumPhase,momentum);
    hwm_plane_click_native_scroll(e); CFRelease(e);
}
static void set_hits(void)
{
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    hwm_resize_hits[0]=(HWMPlaneResizeHit){.id=1,.frame=CGRectMake(0,0,300,300),.camera_scale=.7};
    hwm_resize_hits[1]=(HWMPlaneResizeHit){.id=2,.frame=CGRectMake(400,0,300,300),.camera_scale=.7};
    hwm_resize_hit_count=2; ++hwm_resize_hit_revision;
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
}
int main(void)
{
    @autoreleasepool {
        reset(); hwm_plane_scale=.7; set_hits();
        hwm_click_navigation(clock_now);
        test_hit_id=1; scroll(CGPointMake(100,100),0,4,0,0);
        assert(hwm_click_history.interacted_window==1);
        test_hit_id=2; clock_now+=.01;
        scroll(CGPointMake(500,100),1,0,0,0); /* line-only and within 250 ms */
        assert(hwm_click_history.interacted_window==2);
        assert(!center_click_at(CGPointMake(500,100),0,1));
        /* A stable point reuses the hit, but still refreshes history after
         * workspace navigation. It must not use an unrelated new test hit. */
        test_hit_id=1; clock_now+=.01; hwm_click_navigation(clock_now);
        scroll(CGPointMake(500,100),1,0,0,0);
        assert(hwm_click_history.interacted_window==2 && !hwm_click_history.browsing);
        /* A changed front window or a fresh phase forces a new hit even at
         * the same pointer position. */
        test_hit_id=1; atomic_store(&hwm_click_published_focus,9); clock_now+=.01;
        scroll(CGPointMake(500,100),1,0,0,0);
        assert(hwm_click_history.interacted_window==2); /* ID 1 is outside its frame */
        test_hit_id=2; scroll(CGPointMake(500,100),1,0,1,0);
        assert(hwm_click_history.interacted_window==2);
        /* Changed geometry invalidates the hit; hidden windows cannot be
         * revived by the scroll cache or by a stale WindowServer response. */
        os_unfair_lock_lock(&hwm_resize_hit_lock);
        hwm_resize_hit_count=1; ++hwm_resize_hit_revision;
        os_unfair_lock_unlock(&hwm_resize_hit_lock);
        test_hit_id=2; hwm_click_history_reset(); clock_now+=.01;
        scroll(CGPointMake(500,100),1,0,0,0);
        assert(!hwm_click_history.has_interaction);
        assert(!center_click_at(CGPointMake(500,100),0,1));
        set_hits(); test_hit_id=2;
        assert(!center_click_at(CGPointMake(100,100),0,1));
        /* Momentum may remain routed to the original app despite the pointer
         * moving, so it must not claim deliberate interaction in another. */
        hwm_click_history_reset(); scroll(CGPointMake(500,100),1,0,0,2);
        assert(!hwm_click_history.has_interaction);
        puts("plane click scroll history tests passed");
    }
}
