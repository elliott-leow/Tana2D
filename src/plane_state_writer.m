#include "plane_values.h"
#include <os/lock.h>

/* The model owns all live windows. Only a completed snapshot crosses to the
 * writer. When disk I/O stalls, keep at most one newer snapshot waiting. */
static os_unfair_lock hwm_save_lock=OS_UNFAIR_LOCK_INIT;
static NSDictionary *hwm_save_waiting;
static bool hwm_save_scheduled;
static _Atomic bool hwm_save_failed;

static dispatch_queue_t hwm_save_queue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=dispatch_queue_create("tana2d.state",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    });
    return queue;
}

static void hwm_save_drain(void)
{
    for(;;) @autoreleasepool {
        os_unfair_lock_lock(&hwm_save_lock);
        NSDictionary *state=hwm_save_waiting;
        hwm_save_waiting=nil;
        if(!state) hwm_save_scheduled=false;
        os_unfair_lock_unlock(&hwm_save_lock);
        if(!state) return;

        NSError *error=nil;
        NSData *data=hwm_encode_json(state);
        [state release];
        bool saved=data && tana_atomic_replace(hwm_state_path(),data,&error);
        if(!saved && !atomic_exchange(&hwm_save_failed,true))
            warn("Tana2D: layout could not be saved: %s\n",error ? error.localizedDescription.UTF8String : "invalid layout data");
        if(saved) atomic_store(&hwm_save_failed,false);
    }
}

/* Model thread only. A quit without an active view must still flush any
 * save that was handed off before the display disappeared. */
static void hwm_save_submit(NSDictionary *state,bool wait)
{
    if(state) {
        [state retain];
        os_unfair_lock_lock(&hwm_save_lock);
        NSDictionary *previous=hwm_save_waiting;
        hwm_save_waiting=state;
        bool start=!hwm_save_scheduled;
        hwm_save_scheduled=true;
        os_unfair_lock_unlock(&hwm_save_lock);
        [previous release];
        if(start) dispatch_async(hwm_save_queue(),^{ hwm_save_drain(); });
    }
    if(wait) dispatch_sync(hwm_save_queue(),^{});
}
