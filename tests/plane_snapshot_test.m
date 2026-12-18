#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
struct window { uint32_t id; };
typedef struct { struct window *window; CGRect desired,native,shown; } HWMNativeTile;
static dispatch_semaphore_t gate,woke;
static _Atomic unsigned reads;
static void hwm_wake(void) { dispatch_semaphore_signal(woke); }
static void hwm_zoom_read_bounds(uint32_t *ids,int n,CGRect *native,CGRect *shown,bool *found)
{
    if(!atomic_fetch_add(&reads,1)) dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);
    for(int i=0;i<n;i++) { native[i]=shown[i]=CGRectMake(ids[i],0,200,300); found[i]=true; }
}
#include "../src/plane_snapshot.m"
int main(void) {
    gate=dispatch_semaphore_create(0);woke=dispatch_semaphore_create(0);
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
    dispatch_release(gate); dispatch_release(woke);
    puts("bounded native snapshot and stale read rejection passed");
}
