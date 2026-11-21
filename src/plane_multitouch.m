/* MultitouchSupport ABI used by TrackMagic and Kivy's macOS provider.
 * Touches are consumed only in memory; no finger positions are logged. The
 * pinch recogniser's decisions are logged with the distances the fingers
 * moved (`log show --predicate 'process == "tana2d" AND eventMessage
 * CONTAINS "pinch"'`), never where they were. */
#include <dlfcn.h>
#include <pthread.h>
#include <pthread/qos.h>
typedef struct { float x,y; } HWM_MTPoint;
typedef struct { HWM_MTPoint position,velocity; } HWM_MTVector;
typedef struct {
    int frame; double timestamp; int identifier,state,finger,hand;
    HWM_MTVector normalized; float size; int reserved;
    float angle,major,minor; HWM_MTVector absolute; int reserved2,reserved3; float density;
} HWM_MTTouch;
typedef struct {
    uintptr_t device; HWMPlaneContact contacts[4]; int count;
    double time,aspect,arrival_time;
    uint64_t generation; bool allowed;
    bool native_scroll; /* a cancel because the system is scrolling an application with these contacts */
} HWMPlaneTouchFrame;
static CFArrayRef hwm_mt_devices;
static CFArrayRef (*hwm_mt_list)(void);
static CFIndex hwm_mt_device_count;
static _Atomic bool hwm_mt_available;
static uint64_t hwm_mt_frames;
static int (*hwm_mt_dimensions)(void *,int *,int *);
static void (*hwm_mt_stop_device)(void *);
static void (*hwm_mt_unregister)(void *,void *);
/* When the trackpad made a report, on this process's clock. Reports reach this
 * callback bunched and late by varying amounts; stamping them on arrival put
 * that jitter into the pan's speed and its release glide. The device clock is
 * mapped by the smallest delay seen lately, so a report is never placed
 * later than it arrived; a jump of more than a second (sleep, a new device
 * clock) starts the mapping again.
 *
 * The device clock can run slow: a MacBook Air's built-in trackpad counts
 * 8.00 ms between reports this clock measures as 8.07, 0.9% fewer seconds.
 * Mapped by the smallest delay ever seen, reports fell behind the frame
 * clock by up to a second before the jump reset it. Past 50 ms the pan stopped predicting
 * where the fingers were at each vsync; past 0.8 s every frame took the pan
 * for one whose lift was lost and restarted it, dropping every other
 * report's motion, or all of a slow pan's. The smallest delay is therefore
 * allowed to rise, by up to HWM_MT_CLOCK_SLEW of the time between reports:
 * faster than any drift, and a fraction of a millisecond per report, too
 * little for a late report to shift those after it. */
#define HWM_MT_CLOCK_SLEW .05
static double hwm_mt_report_time(uintptr_t device,double timestamp,double now)
{
    typedef struct { uintptr_t device; double offset,last,seen; bool known; } Clock;
    static Clock clocks[8];
    Clock *clock=NULL;
    for(size_t i=0;i<8;i++) if(clocks[i].known && clocks[i].device==device) { clock=&clocks[i]; break; }
    if(!clock) for(size_t i=0;i<8;i++) if(!clocks[i].known) { clock=&clocks[i]; break; }
    if(!clock) clock=&clocks[device%8];
    if(!isfinite(timestamp) || timestamp<=0) return now;
    double delay=now-timestamp;
    if(!clock->known || clock->device!=device) *clock=(Clock){.device=device,.offset=delay,.last=now,.seen=now,.known=true};
    else if(delay<clock->offset || delay-clock->offset>1) clock->offset=delay;
    else clock->offset=fmin(delay,clock->offset+HWM_MT_CLOCK_SLEW*fmax(0,now-clock->seen));
    clock->seen=now;
    // A better delay estimate must never put a newer report before the
    // preceding one. That used to discard motion and reset pan recognition.
    double mapped=fmin(now,fmax(clock->last,timestamp+clock->offset));
    clock->last=mapped;
    return mapped;
}
static int hwm_mt_callback(void *device,HWM_MTTouch *touches,int count,double timestamp,int frame)
{
    (void)frame;
    static uintptr_t owner_device;
    static bool tracking,blocked;
    static uint64_t owner_generation;
    static double owner_seen; // When the owning device last reported.
    static double three_since=-1; // When this sequence first had three contacts.
    /* Whose a two-finger pair is, decided as it lands (see below). Reset on
     * every path that skips the decision, or the next pair that lands in one
     * report inherited the previous gesture's owner: after a two-finger
     * click in Maps, a pinch over a web page stayed Maps'. */
    static bool app_pair; static int last_count;

    /* The framework calls back on a thread of its own at the default
     * priority, where a busy CPU holds the reports up and hands them over
     * bunched: the pan then stepped and its speed read wrong. Every report
     * feeds a frame, so the thread is raised to the frame thread's class. */
    qos_class_t qos=QOS_CLASS_DEFAULT;
    if(pthread_get_qos_class_np(pthread_self(),&qos,NULL)==0 && qos!=QOS_CLASS_USER_INTERACTIVE)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0);
    if(!hwm_ready || hwm_paused || hwm_suspended || hwm_overview_active) {
        hwm_contact_pinch=(HWMPlanePinch){0}; atomic_store(&hwm_contact_pinch_state,0);
        atomic_store(&hwm_workspace_touch_owned,false);
        atomic_store(&hwm_pinch_app_pair,false);
        blocked=true; app_pair=false; last_count=0; three_since=-1;
        if(count>0) { tracking=true; owner_device=(uintptr_t)device; owner_seen=hwm_now(); }
        else tracking=false;
        atomic_store(&hwm_native_touch_active,count>0);
        return 0;
    }
    double now=hwm_now();
    HWMPlaneTouchFrame sample={.device=(uintptr_t)device,.time=hwm_mt_report_time((uintptr_t)device,timestamp,now),.aspect=.625,.arrival_time=now};
    for(int i=0;i<count;i++) if(touches[i].state==3 || touches[i].state==4) {
        if(sample.count<4) sample.contacts[sample.count]=(HWMPlaneContact){touches[i].identifier,touches[i].normalized.position.x,touches[i].normalized.position.y};
        ++sample.count;
    }
    /* Decide ownership at first contact, and keep native input native through
     * full lift. Releasing the clutch or any mouse interaction cancels every
     * kind of workspace motion, not just pinch. Queued frames carry the same
     * generation fence as queued magnify reports. */
    /* A device that stops reporting mid-touch (a Bluetooth trackpad that
     * drops out) never sends its lift: without this every other trackpad
     * stayed locked out until relaunch. */
    if(tracking && owner_device!=sample.device) {
        if(now-owner_seen<.3) return 0;
        tracking=false; blocked=false; three_since=-1; last_count=0; app_pair=false;
        hwm_contact_pinch=(HWMPlanePinch){0}; atomic_store(&hwm_contact_pinch_state,0);
        atomic_store(&hwm_pinch_app_pair,false); atomic_store(&hwm_native_touch_active,false);
        if(atomic_exchange(&hwm_workspace_touch_owned,false)) {
            uint64_t fenced=atomic_fetch_add(&hwm_pinch_interrupt_generation,1)+1;
            HWMPlaneTouchFrame *cancel=malloc(sizeof(*cancel));
            if(cancel) { *cancel=(HWMPlaneTouchFrame){.device=owner_device,.time=now,.aspect=.625,.arrival_time=now,.generation=fenced}; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,cancel,HWM_TOUCH_FRAME); }
        }
    }
    if(sample.count) owner_seen=now;
    if(!sample.count) three_since=-1;
    else if(sample.count>=3 && three_since<0) three_since=now;
    uint64_t interrupt=atomic_load(&hwm_pinch_interrupt_generation);
    bool eligible=hwm_workspace_gesture_allowed() && !hwm_pinch_button_down();
    if(!tracking && sample.count) {
        tracking=true; owner_device=sample.device;
        owner_generation=interrupt; blocked=!eligible;
    }
    bool was_owned=atomic_load(&hwm_workspace_touch_owned);
    if(tracking && (!eligible || owner_generation!=interrupt)) blocked=true;
    /* Three contacts the system is scrolling an application with are a
     * two-finger scroll beside a resting thumb (or a brushing finger):
     * macOS ignores the still contact and scrolls, and it is not a
     * three-finger pan or zoom. Two fingers moving against a still thumb
     * look exactly like the thumb-anchored zoom, so it zoomed the plane after
     * panning it. Native until every finger lifts. A real three-finger swipe
     * produces no scroll events. Momentum from an earlier scroll stops as
     * fingers land, hence the short grace. Only while three are still down:
     * the pair left as a pan's fingers lift unevenly can scroll a little,
     * and that must not undo the pan. */
    static bool native_scrolling;
    if(!sample.count) native_scrolling=false;
    else if(sample.count>=3 && tracking && three_since>=0 && atomic_load(&hwm_native_scroll_seen)>three_since+.05) native_scrolling=true;
    bool native_scroll=native_scrolling;
    if(native_scroll) blocked=true;
    sample.allowed=tracking && !blocked;
    sample.generation=interrupt;
    atomic_store(&hwm_native_touch_active,tracking && blocked && sample.count>0);
    atomic_store(&hwm_workspace_touch_owned,sample.allowed && sample.count>0);
    if(!sample.allowed) {
        atomic_store(&hwm_pinch_app_pair,false);
        app_pair=false; last_count=0;
        hwm_contact_pinch=(HWMPlanePinch){0};
        atomic_store(&hwm_contact_pinch_state,0);
        atomic_store(&hwm_contact_pinch_system,0);
        if(was_owned) {
            atomic_fetch_add(&hwm_pinch_interrupt_generation,1);
            HWMPlaneTouchFrame *cancel=malloc(sizeof(*cancel));
            if(cancel) { *cancel=sample; cancel->native_scroll=native_scroll; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,cancel,HWM_TOUCH_FRAME); }
        }
        if(!sample.count) { tracking=false; blocked=false; }
        return 0;
    }
    if(!sample.count) { tracking=false; blocked=false; }
    int width=0,height=0;
    static double sensor_mm; // The sensor's width; the framework reports hundredths of a millimetre.
    if(sample.count>=2 && hwm_mt_dimensions && !hwm_mt_dimensions(device,&width,&height) && width>0 && height>0) {
        sample.aspect=(double)height/width; sensor_mm=width/100.0;
    }
    /* Gestures here need three fingers or more. Ordinary pointing and
     * two-finger scrolling would otherwise post an event at the trackpad's
     * report rate, interleaving with frames. Keep forwarding briefly after a
     * three-finger frame (the gesture's lift tolerance is .2 s) and the
     * first empty frame, so every gesture still sees its end. */
    static double last_gesture_frame=-10; static bool owes_lift;
    if(sample.count>=3) { last_gesture_frame=sample.time; owes_lift=true; }
    /* Two fingers are the pinch, read here from the contacts (plane_pinch.h)
     * and posted only while they zoom. A pair left over from a three-finger
     * pan (one finger lifted early) is not a pinch. */
    {
        int pair=sample.count==2 && sample.time-last_gesture_frame<.25 ? 0 : sample.count;
        /* Whose the pair is, decided as it lands: over an application's own
         * content it is the application's, and is not read here at all. */
        if(sample.count==2 && last_count!=2) app_pair=!hwm_contact_pinch.engaged && hwm_pinch_pointer_app();
        last_count=sample.count;
        bool app=app_pair && sample.count==2;
        atomic_store(&hwm_pinch_app_pair,app);
        if(app) { atomic_store(&hwm_pinch_app_seen,now); pair=0; }
        double delta=0;
        static uint64_t last_interrupt;
        uint64_t generation=atomic_load(&hwm_pinch_interrupt_generation);
        if(!hwm_contact_pinch.blocked && ((sample.count && hwm_pinch_button_down()) ||
           (generation!=last_interrupt && hwm_contact_pinch.tracking))) {
            hwm_plane_pinch_cancel(&hwm_contact_pinch);
            // Also fence frames when the raw callback observes the held button
            // before (or without) its down event reaching our event tap.
            generation=atomic_fetch_add(&hwm_pinch_interrupt_generation,1)+1;
        }
        last_interrupt=generation;
        bool was_scroll=hwm_contact_pinch.scroll;
        /* What the recogniser cannot see in the contacts: whether there is
         * anything to zoom in to, how large the sensor is, and when a scroll
         * was last under way (a pair decided one, or the system's own scroll
         * and momentum events reaching an application). */
        static double last_scroll_pair=-10;
        if(was_scroll && sample.count==2) last_scroll_pair=sample.time;
        hwm_contact_pinch.system_pinch=atomic_load(&hwm_contact_pinch_system);
        hwm_contact_pinch.at_full=!(hwm_plane_scale<1);
        hwm_contact_pinch.sensor_mm=sensor_mm;
        hwm_contact_pinch.scroll_seen=fmax(last_scroll_pair,atomic_load(&hwm_native_scroll_seen));
        // A partial lift after a pan must not clear a native gesture's lock.
        if(hwm_contact_pinch.blocked || hwm_contact_pinch.scroll) pair=sample.count;
        int result=hwm_plane_pinch_sample(&hwm_contact_pinch,sample.device,sample.contacts,pair,sample.time,sample.aspect,&delta);
        atomic_store(&hwm_contact_pinch_state,hwm_contact_pinch.blocked ? 4 : hwm_contact_pinch.engaged ? 2 : hwm_contact_pinch.scroll ? 3 : hwm_contact_pinch.tracking ? 1 : 0);
        /* A zoom's own first millimetres scrolled the application before it
         * engaged: that is not scrolling for the next pair to inherit. */
        if(result==HWM_PINCH_BEGIN) { last_scroll_pair=-10; atomic_store(&hwm_native_scroll_seen,-10); }
        static bool held_logged;
        if(!hwm_contact_pinch.tracking) held_logged=false;
        bool held=hwm_contact_pinch.reading.held && !held_logged && result!=HWM_PINCH_BEGIN;
        if(result==HWM_PINCH_BEGIN || (hwm_contact_pinch.scroll && !was_scroll) || held) {
            const HWMPlanePinchReading *r=&hwm_contact_pinch.reading;
            if(held) held_logged=true;
            /* Distances are kept as fractions of the sensor's width: logged in
             * millimetres of this trackpad (122 mm on a 14-inch MacBook, not
             * the 160 mm once assumed, which overstated them by a third). */
            double mm=sensor_mm>0 ? sensor_mm : 160;
            NSLog(@"Tana2D pinch: %s after %.0f ms: spread %.1f mm, travel %.1f mm, recent %.1f/%.1f mm, opposed %d, share %d, recent %d, system %d, %s from %.0f mm, context %d, full %d",
                  result==HWM_PINCH_BEGIN ? "zoom" : held ? "held" : "scroll",r->since_rest*1000,r->spread*mm,r->travel*mm,r->recent_spread*mm,r->recent_travel*mm,
                  r->opposed,r->share,r->recent,r->system,r->signed_spread<0 ? "closing" : "parting",r->origin_mm,r->context,hwm_contact_pinch.at_full);
        }
        /* Fingers down that the contacts are read for: the system's own
         * magnify events for them must not zoom a second time. Three
         * contacts too: a pinch beside a resting thumb is reported by the
         * system as an ordinary pinch, and zoomed twice after 0.3 s. */
        if(sample.count>=2 && !app) atomic_store(&hwm_contact_pinch_seen,now);
        if(result==HWM_PINCH_BEGIN || result==HWM_PINCH_CHANGE || result==HWM_PINCH_END) {
            HWMPlanePinchFrame *frame=malloc(sizeof(*frame));
            if(frame) {
                *frame=(HWMPlanePinchFrame){.time=sample.time,.delta=delta,.phase=result==HWM_PINCH_BEGIN ? 1 : result==HWM_PINCH_CHANGE ? 2 : 4,.generation=generation};
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,frame,HWM_PINCH_FRAME);
            }
        }
    }
    if(sample.count<3 && sample.time-last_gesture_frame>=.25 && !(sample.count==0 && owes_lift)) return 0;
    if(sample.count==0) owes_lift=false;
    HWMPlaneTouchFrame *copy=malloc(sizeof(*copy));
    if(copy) { *copy=sample; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,copy,HWM_TOUCH_FRAME); }
    __atomic_fetch_add(&hwm_mt_frames,1,__ATOMIC_RELAXED);
    return 0;
}
static void hwm_mt_begin(void)
{
    void *library=dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",RTLD_NOW|RTLD_LOCAL);
    if(!library) return;
    CFArrayRef (*list)(void)=dlsym(library,"MTDeviceCreateList");
    hwm_mt_list=list;
    void (*register_callback)(void *,void *)=dlsym(library,"MTRegisterContactFrameCallback");
    void (*start)(void *,int)=dlsym(library,"MTDeviceStart");
    hwm_mt_stop_device=dlsym(library,"MTDeviceStop");
    hwm_mt_unregister=dlsym(library,"MTUnregisterContactFrameCallback");
    hwm_mt_dimensions=dlsym(library,"MTDeviceGetSensorSurfaceDimensions");
    if(!list || !register_callback || !start) return;
    hwm_mt_devices=list();
    if(!hwm_mt_devices) return;
    hwm_mt_device_count=CFArrayGetCount(hwm_mt_devices);
    for(CFIndex i=0;i<CFArrayGetCount(hwm_mt_devices);i++) {
        void *device=(void *)CFArrayGetValueAtIndex(hwm_mt_devices,i);
        register_callback(device,hwm_mt_callback); start(device,0); hwm_mt_available=true;
    }
}
static void hwm_mt_end(void)
{
    if(!hwm_mt_devices) return;
    for(CFIndex i=0;i<CFArrayGetCount(hwm_mt_devices);i++) {
        void *device=(void *)CFArrayGetValueAtIndex(hwm_mt_devices,i);
        if(hwm_mt_unregister) hwm_mt_unregister(device,hwm_mt_callback);
        if(hwm_mt_stop_device) hwm_mt_stop_device(device);
    }
    CFRelease(hwm_mt_devices); hwm_mt_devices=NULL; hwm_mt_available=false; hwm_mt_device_count=0;
}
/* Trackpads were found once, at launch: one connected later, or one that
 * stopped reporting across sleep, had no three-finger pan or zoom until
 * relaunch. Main thread. `force` registers afresh (after unlock or wake);
 * otherwise only when the number of devices changed. */
static void hwm_mt_refresh(bool force)
{
    if(!force) {
        if(!hwm_mt_list) return;
        CFArrayRef current=hwm_mt_list();
        CFIndex count=current ? CFArrayGetCount(current) : 0;
        if(current) CFRelease(current);
        if(count==hwm_mt_device_count) return;
    }
    hwm_mt_end(); hwm_mt_begin();
}
