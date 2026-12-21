#ifndef TANA_PLANE_MOUSE_H
#define TANA_PLANE_MOUSE_H

/* Mouse Mode changes explicit workspace browsing only. Neither a zoomed
 * camera nor the preference alone gives Tana2D an application's input. */
static _Atomic bool hwm_mouse_mode,hwm_spring_active;
static bool hwm_mouse_browsing(void)
{
    return (atomic_load(&hwm_mouse_mode) || atomic_load(&hwm_spring_active)) && atomic_load(&hwm_workspace_browsing);
}

static int hwm_mouse_history_direction(unsigned button)
{
    if(!hwm_mouse_browsing() || atomic_load(&hwm_spring_active)) return 0;
    return button==3 ? -1 : button==4 ? 1 : 0;
}

/* A wheel has no gesture phases. Keep trackpad gestures (including momentum)
 * and horizontal wheels on the existing pan path. Normal wheels use lines,
 * high-resolution wheels may report only pixels. Bound accelerated bursts. */
static double hwm_mouse_wheel_steps(CGEventRef event)
{
    if(!hwm_mouse_browsing() ||
       CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase) ||
       CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase) ||
       (CGEventGetFlags(event)&(kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|
                                kCGEventFlagMaskCommand|kCGEventFlagMaskShift|kCGEventFlagMaskSecondaryFn))) return 0;
    double y=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1);
    double x=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis2);
    if(!isfinite(x) || !isfinite(y) || fabs(x)>fabs(y)) return 0;
    double lines=CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1);
    double steps=CGEventGetIntegerValueField(event,kCGScrollWheelEventIsContinuous) || !lines ? y/12.0 : lines;
    return fmax(-3,fmin(3,steps));
}

static double hwm_mouse_wheel_scale(double scale,double steps,double floor_scale)
{
    // Five notches double the size. Never pull a fitted view up to the floor.
    return fmin(1,fmax(fmin(scale,floor_scale),scale*exp2(steps/5)));
}
#endif
