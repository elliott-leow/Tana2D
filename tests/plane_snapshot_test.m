#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
struct window { uint32_t id; };
typedef struct { struct window *window; CGRect desired,native,shown; } HWMNativeTile;
static dispatch_semaphore_t gate,woke;
static _Atomic unsigned reads;
static _Atomic int hold_read, sample_marker, invalid_sample, invalid_drag;
static dispatch_semaphore_t entered;
static void hwm_wake(void) { dispatch_semaphore_signal(woke); }
static void hwm_zoom_read_bounds(uint32_t *ids,int n,CGRect *native,CGRect *shown,bool *found)
{
    int marker=atomic_load(&sample_marker);
    if(!atomic_fetch_add(&reads,1) || atomic_exchange(&hold_read,0)) {
        dispatch_semaphore_signal(entered);
        dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);
    }
    for(int i=0;i<n;i++) { native[i]=shown[i]=CGRectMake(ids[i]+marker,0,200,300); found[i]=true; }
    if(n && atomic_load(&invalid_sample)==1) native[0].size.width=0;
    if(n && atomic_load(&invalid_sample)==2) shown[0].origin.x=NAN;
    if(n && atomic_load(&invalid_sample)==3) found[0]=false;
}
static _Atomic int drag_reads;
static bool hwm_plane_window_frames(uint32_t id,CGRect *native,CGRect *shown)
{
    if(!atomic_fetch_add(&drag_reads,1)) dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);
    *native=*shown=CGRectMake(id,0,100,100);
    if(atomic_load(&invalid_drag)) native->origin.x=NAN;
    return true;
}
#include "../src/plane_snapshot.m"
int main(void) {
    gate=dispatch_semaphore_create(0);woke=dispatch_semaphore_create(0);entered=dispatch_semaphore_create(0);
    struct window windows[100];HWMNativeTile tiles[100];
    for(int i=0;i<100;i++) {
        windows[i].id=i+1;
        tiles[i]=(HWMNativeTile){&windows[i],CGRectMake(i,0,200,300),CGRectNull,CGRectNull};
    }
    assert(!hwm_zoom_snapshot(tiles,100,1));
    for(int i=0;i<100;i++) assert(!hwm_zoom_snapshot(tiles,100,1));
    dispatch_semaphore_signal(gate);
    assert(!dispatch_semaphore_wait(woke,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)));
    assert(reads==2);
    windows[0].id=300; // A new camera and membership invalidate the old read.
    for(int i=0;!hwm_zoom_snapshot(tiles,100,2);i++) {
        assert(i<4); assert(!dispatch_semaphore_wait(woke,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)));
    }
    assert(tiles[0].native.origin.x==300 && tiles[99].shown.origin.x==100);
    assert(reads==4);
    // An ID can be reused while a WindowServer query is outstanding. Even
    // unchanged geometry and epoch cannot make the old object's sample safe.
    struct window replacement={.id=300};
    atomic_store(&sample_marker,1000); atomic_store(&hold_read,1);
    assert(!hwm_zoom_snapshot(tiles,1,3));
    assert(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))); // initial read
    assert(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))); // held read
    tiles[0].window=&replacement;
    atomic_store(&sample_marker,2000); dispatch_semaphore_signal(gate);
    assert(!dispatch_semaphore_wait(woke,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)));
    for(int i=0;!hwm_zoom_snapshot(tiles,1,3);i++) {
        assert(i<4); assert(!dispatch_semaphore_wait(woke,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)));
    }
    assert(tiles[0].native.origin.x==2300);
    for(int invalid=1;invalid<=3;invalid++) {
        atomic_store(&invalid_sample,invalid);
        for(int i=0;!hwm_zoom_snapshot(tiles,1,4+invalid);i++) {
            assert(i<4); assert(!dispatch_semaphore_wait(woke,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)));
        }
        if(invalid==2) assert(!CGRectIsNull(tiles[0].native) && CGRectIsNull(tiles[0].shown));
        else assert(CGRectIsNull(tiles[0].native));
    }
    CGRect native=CGRectNull,shown=CGRectNull;
    for(int i=0;i<100;i++) assert(hwm_drag_read_frames(1,&native,&shown)==-1);
    assert(CGRectIsNull(native) && CGRectIsNull(shown) && drag_reads<=1);
    dispatch_semaphore_signal(gate);
    for(int i=0;hwm_drag_read_frames(2,&native,&shown)!=1;i++) {
        assert(i<200); usleep(1000);
    }
    assert(native.origin.x==2 && shown.origin.x==2 && drag_reads>=2);
    atomic_store(&invalid_drag,1);
    int bad;
    for(int i=0;(bad=hwm_drag_read_frames(2,&native,&shown))<0;i++) { assert(i<200); usleep(1000); }
    assert(bad==0);
    dispatch_release(gate); dispatch_release(woke); dispatch_release(entered);
    puts("bounded native snapshot and stale read rejection passed");
}
