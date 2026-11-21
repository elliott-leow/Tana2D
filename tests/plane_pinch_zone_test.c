#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include "../src/plane_pinch_zone.h"

int main(void)
{
    HWMPlaneRect frame={100,80,800,600};
    HWMPlanePoint middle={500,400};
    // An application that does not take a pinch: the plane's, anywhere on it.
    HWMPinchZone plain={.scale=1,.found=true,.managed=true,.frame=frame};
    assert(!hwm_pinch_zone_app(plain,middle));
    assert(!hwm_pinch_zone_app(plain,(HWMPlanePoint){500,90}));
    // One that does, such as a map: its content at 100% is its own.
    HWMPinchZone map=plain; map.takes=true;
    assert(hwm_pinch_zone_app(map,middle));
    assert(hwm_pinch_zone_app(map,(HWMPlanePoint){500,80+32}));
    // Its title bar and resize edges stay the plane's.
    assert(!hwm_pinch_zone_app(map,(HWMPlanePoint){500,80+31}));
    assert(!hwm_pinch_zone_app(map,(HWMPlanePoint){500,81}));
    HWMPinchZone edge=map; edge.edge=true;
    assert(!hwm_pinch_zone_app(edge,(HWMPlanePoint){101,400}));
    // Zoomed out or browsing, windows are cards: the plane's everywhere.
    HWMPinchZone out=map; out.scale=.6;
    assert(!hwm_pinch_zone_app(out,middle));
    HWMPinchZone browsing=map; browsing.browsing=true;
    assert(!hwm_pinch_zone_app(browsing,middle));
    HWMPinchZone invalid=map; invalid.scale=NAN;
    assert(!hwm_pinch_zone_app(invalid,middle));
    // Nothing under the pointer (the desktop, the menu bar): the plane's.
    assert(!hwm_pinch_zone_app((HWMPinchZone){.scale=1,.takes=true},middle));
    // A panel or popover of an application that takes a pinch is its own too.
    assert(hwm_pinch_zone_app((HWMPinchZone){.scale=1,.found=true,.takes=true},middle));
    assert(!hwm_pinch_zone_app((HWMPinchZone){.scale=1,.found=true},middle));
    puts("plane_pinch_zone_test: ok");
    return 0;
}
