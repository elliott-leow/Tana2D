#import <Foundation/Foundation.h>
#include <assert.h>
#include "../src/plane_geometry.h"
#include "../src/plane_history.h"

int main(void) { @autoreleasepool {
    HWMPlaneCamera p;
    assert(hwm_bookmark_camera(@[@(-100),@(200),@(.5)],&p));
    assert(p.x==-100 && p.y==200 && p.scale==.5);
    assert(!hwm_bookmark_camera(@[@0,@0,@0],&p));
    assert(!hwm_bookmark_camera(@[@0,@0,@(-1)],&p));
    assert(!hwm_bookmark_camera(@[@(NAN),@0,@1],&p));
    assert(!hwm_bookmark_camera(@[@0,@(INFINITY),@1],&p));
    assert(!hwm_bookmark_camera(@[@"bad",@0,@1],&p));
    assert(!hwm_bookmark_camera(@[@0,@0],&p));
    assert(!hwm_bookmark_camera(@"not a view",&p));
} return 0; }
