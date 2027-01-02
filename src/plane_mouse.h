#ifndef TANA_PLANE_MOUSE_H
#define TANA_PLANE_MOUSE_H

/* Mouse Mode also enables two explicit gestures outside browsing. Plain
 * wheel events, left drags and side buttons still belong to the app. */
static _Atomic bool hwm_mouse_mode,hwm_spring_active;
static bool hwm_mouse_browsing(void)
{
    return (atomic_load(&hwm_mouse_mode) || atomic_load(&hwm_spring_active)) && atomic_load(&hwm_workspace_browsing);
}

static CGEventFlags hwm_mouse_modifiers(CGEventRef event)
{
    return CGEventGetFlags(event)&(kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|
        kCGEventFlagMaskCommand|kCGEventFlagMaskShift|kCGEventFlagMaskSecondaryFn);
}

static int hwm_mouse_history_direction(unsigned button,CGEventRef event)
{
    if(hwm_mouse_modifiers(event) || !hwm_mouse_browsing() || atomic_load(&hwm_spring_active)) return 0;
    return button==3 ? -1 : button==4 ? 1 : 0;
}

/* A wheel has no gesture phases. Leave trackpad gestures (including momentum)
 * and horizontal wheels on their existing paths. High-resolution wheels may
 * report only pixels. Bound accelerated bursts. */
static bool hwm_scroll_unphased(CGEventRef event)
{
    return !CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase) &&
           !CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase);
}
/* Some wheel drivers deliver only integral lines. Keep the same scale
 * used by the zoom path without treating the two representations as
 * additional movement. Phased lifts and cancellations carry no fallback. */
static CGPoint hwm_mouse_pan_points(CGEventRef event)
{
    double x=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2);
    double y=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1);
    if(!x && !y && hwm_scroll_unphased(event)) {
        x=12*fmax(-12,fmin(12,CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2)));
        y=12*fmax(-12,fmin(12,CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1)));
    }
    return CGPointMake(x,y);
}
static double hwm_mouse_wheel_steps(CGEventRef event)
{
    CGEventFlags mods=hwm_mouse_modifiers(event);
    if(!(mods==kCGEventFlagMaskCommand && atomic_load(&hwm_mouse_mode)) &&
       !(mods==0 && hwm_mouse_browsing())) return 0;
    if(!hwm_scroll_unphased(event)) return 0;
    double y=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1);
    double x=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2);
    if(!isfinite(x) || !isfinite(y)) return 0;
    double lines=CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1);
    double sideways=CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2);
    // Compare deltas in a single unit. Some continuous wheels report only
    // integer lines. Do not drop those events or capture horizontal tilts.
    bool pixels=x || y;
    if(pixels ? fabs(x)>fabs(y) : fabs(sideways)>fabs(lines)) return 0;
    double steps=pixels && (CGEventGetIntegerValueField(event,kCGScrollWheelEventIsContinuous) || !lines) ? y/12.0 : lines;
    return fmax(-3,fmin(3,steps));
}

/* CG scroll deltas include Natural Scrolling. A physical wheel should
 * normally zoom in when rolled forward with either macOS preference.
 * Drivers that rewrite the deltas may not report inversion reliably, so
 * allow the signed scroll direction to be chosen explicitly as well. */
typedef enum { HWM_WHEEL_DEVICE, HWM_WHEEL_FOLLOW, HWM_WHEEL_REVERSE } HWMWheelDirection;
static HWMWheelDirection hwm_wheel_direction;
static bool hwm_invert_command_wheel;
static double hwm_wheel_directed(double steps,HWMWheelDirection direction,bool inverted)
{
    bool reverse=direction==HWM_WHEEL_DEVICE ? inverted : direction==HWM_WHEEL_REVERSE;
    return reverse ? -steps : steps;
}
static double hwm_mouse_zoom_steps(CGEventRef event)
{
    // On the model loop only. The tap checks ownership without creating an NSEvent.
    double steps=hwm_mouse_wheel_steps(event);
    if(!steps) return 0;
    bool inverted=hwm_wheel_direction==HWM_WHEEL_DEVICE && [NSEvent eventWithCGEvent:event].isDirectionInvertedFromDevice;
    steps=hwm_wheel_directed(steps,hwm_wheel_direction,inverted);
    return hwm_invert_command_wheel && (CGEventGetFlags(event)&kCGEventFlagMaskCommand) ? -steps : steps;
}

static double hwm_mouse_wheel_scale(double scale,double steps,double floor_scale)
{
    // Five notches double the size. Never pull a fitted view up to the floor.
    double next=fmin(1,fmax(fmin(scale,floor_scale),scale*exp2(steps/5)));
    return steps>0 && next>1-1e-9 ? 1 : next;
}

/* A free-spinning wheel can keep reporting after the camera lands.
 * One spin over a stationary point should choose only one destination,
 * even if a different window ends up underneath it. */
typedef struct {
    uint64_t space;
    CGPoint point;
    double last;
} HWMWheelLanding;
static HWMWheelLanding hwm_wheel_landing;
static bool hwm_wheel_same_landing(HWMWheelLanding *landing,uint64_t space,CGPoint point,double now)
{
    if(!space || landing->space!=space || now<landing->last || now-landing->last>.25 ||
       hypot(point.x-landing->point.x,point.y-landing->point.y)>4) return false;
    landing->last=now;
    return true;
}
// Keep the projected image through the final wheel sample and a short
// quiet interval, including at 100% with Reduce Motion enabled.
static double hwm_wheel_project_until;
static bool hwm_wheel_projecting(double now) { return now<hwm_wheel_project_until; }

/* Hold the native middle down until the pointer moves past the click slop.
 * Only the tap touches the retained event. A lifecycle interruption invalidates
 * the press and queued movement, while its remaining events stay consumed. */
typedef struct {
    CGEventRef down;
    uint64_t press;
    unsigned epoch;
    bool dragged;
} HWMMiddlePress;
static HWMMiddlePress hwm_middle;
static CGEventRef hwm_middle_replay;
static _Atomic unsigned hwm_middle_epoch;
enum { HWM_MIDDLE_IDLE, HWM_MIDDLE_HELD, HWM_MIDDLE_PANNING };
static _Atomic int hwm_middle_state;
// A release on the tap can precede delivery of the last position. Keep
// ownership until the model loop has taken every outstanding batch.
static _Atomic unsigned hwm_middle_batches;
static bool hwm_middle_panning(void)
{
    return atomic_load(&hwm_middle_state)==HWM_MIDDLE_PANNING || atomic_load(&hwm_middle_batches)>0;
}
/* Activation and focus callbacks can trail a release. Keep pan intent
 * independent of the generic last-input timer that activation resets.
 * A deliberate press always ends this guard immediately. */
static _Atomic double hwm_middle_released_until;
static bool hwm_middle_protects_camera(double now)
{
    return atomic_load(&hwm_middle_state)!=HWM_MIDDLE_IDLE || atomic_load(&hwm_middle_batches)>0 ||
           now<atomic_load(&hwm_middle_released_until);
}
static void hwm_middle_scroll_intent(CGEventRef event)
{
    // Tail events from an earlier trackpad scroll can arrive after a pan.
    if(hwm_scroll_unphased(event) || (CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase)&1))
        atomic_store(&hwm_middle_released_until,0);
}
static bool hwm_plane_background_dragged;
static double hwm_scroll_pan_until;
static bool hwm_scroll_pan_held;
static bool hwm_scroll_pan_active(double now)
{
    return hwm_scroll_pan_held || now<hwm_scroll_pan_until;
}

/* Direct pans set the camera without starting a spring. At 100% they must
 * still use motion frames until release. Otherwise each sample starts an AX
 * placement and AppKit repeatedly clamps windows to the menu bar. A wheel
 * has no button release, so wait for a short quiet interval. */
static bool hwm_mouse_pan_active(double now)
{
    return hwm_middle_panning() || hwm_scroll_pan_active(now) ||
           (hwm_plane_background_dragged && atomic_load(&hwm_workspace_browsing));
}

static void hwm_middle_cancel(void)
{
    atomic_fetch_add(&hwm_middle_epoch,1);
    atomic_store(&hwm_middle_released_until,0);
    atomic_store(&hwm_middle_state,HWM_MIDDLE_IDLE);
}
static void hwm_middle_clear(void)
{
    if(hwm_middle.down) CFRelease(hwm_middle.down);
    hwm_middle=(HWMMiddlePress){0};
    atomic_store(&hwm_middle_state,HWM_MIDDLE_IDLE);
}
static bool hwm_middle_begin(CGEventRef event)
{
    if(!atomic_load(&hwm_mouse_mode) || hwm_mouse_modifiers(event)) return false;
    static uint64_t sequence;
    hwm_middle=(HWMMiddlePress){.down=CGEventCreateCopy(event),.press=++sequence,
                                .epoch=atomic_load(&hwm_middle_epoch)};
    if(hwm_middle.down) atomic_store(&hwm_middle_state,HWM_MIDDLE_HELD);
    return hwm_middle.down!=NULL;
}
static bool hwm_middle_motion(CGPoint point,CGPoint *delta)
{
    if(hwm_middle.epoch!=atomic_load(&hwm_middle_epoch)) return false;
    CGPoint origin=CGEventGetLocation(hwm_middle.down);
    double dx=point.x-origin.x,dy=point.y-origin.y;
    if(!isfinite(dx) || !isfinite(dy) || (!hwm_middle.dragged && hypot(dx,dy)<5)) return false;
    if(!hwm_middle.dragged) {
        int held=HWM_MIDDLE_HELD;
        if(!atomic_compare_exchange_strong(&hwm_middle_state,&held,HWM_MIDDLE_PANNING)) return false;
        hwm_middle.dragged=true;
    }
    *delta=CGPointMake(dx,dy);
    return true;
}
static bool hwm_middle_release(void)
{
    bool click=!hwm_middle.dragged && hwm_middle.epoch==atomic_load(&hwm_middle_epoch);
    if(click) { hwm_middle_replay=hwm_middle.down; hwm_middle.down=NULL; }
    hwm_middle_clear();
    return !click;
}
#endif
