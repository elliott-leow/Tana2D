#ifndef TANA2D_PLANE_PINCH_ZONE_H
#define TANA2D_PLANE_PINCH_ZONE_H
#include "plane_geometry.h"
/* Whose a two-finger pinch is, decided once as the pair lands from what the
 * pointer is over. It is the plane's everywhere, with one exception: over
 * the content of an application that takes a pinch itself (a map, a page of
 * a document, a canvas) it is that application's, and the plane neither
 * reads the contacts nor takes the system's magnify events.
 *
 * macOS has no way to ask whether what is under the pointer responds to a
 * pinch, so which applications do is a list (settings.pinchApps, with a
 * default of the usual ones; "Two-finger pinch: this app / the workspace"
 * edits it for the focused application). Even there the plane keeps the
 * pair over the title bar (the band a window is dragged by) and resize
 * edges, and whenever the plane is zoomed out or being browsed, where
 * windows are cards to move among and the way back in must always work.
 * Three fingers zoom the plane everywhere (plane_gesture.h). */
#define HWM_PINCH_TITLE_BAND 32.0
typedef struct {
    bool browsing;       // explicit workspace mode
    double scale;        // the plane's zoom
    bool found;          // a window is under the pointer
    bool takes;          // ...and its application takes a pinch itself
    bool managed;        // ...and it is a window on the plane
    HWMPlaneRect frame;  // a managed window's displayed frame
    bool edge;           // the pointer is in a managed window's resize band
} HWMPinchZone;
static inline bool hwm_pinch_zone_app(HWMPinchZone z,HWMPlanePoint pointer)
{
    if(z.browsing || !(z.scale>=1) || !z.found || !z.takes) return false;
    if(z.managed) return !z.edge && pointer.y>=z.frame.y+HWM_PINCH_TITLE_BAND;
    return true; // one of its panels or popovers
}
#endif
