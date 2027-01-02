#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_values.h"

int main(void) { @autoreleasepool {
    assert(hwm_position_valid(-8e9) && hwm_position_valid(0));
    assert(!hwm_position_valid(INFINITY) && !hwm_position_valid(1e308));
    assert(hwm_id_valid(UINT32_MAX) && !hwm_id_valid(0) && !hwm_id_valid(UINT32_MAX+1.) && !hwm_id_valid(1.2));
    assert(hwm_saved_identity((@{@"id":@7,@"pid":@12})));
    for(id invalid in @[@NO,@YES,@0,@(-1),@1.5,@(UINT32_MAX+1.),@"1",NSNull.null,@(INFINITY)]) {
        assert(!hwm_saved_identity((@{@"id":invalid,@"pid":@12})));
        assert(!hwm_saved_identity((@{@"id":@2,@"pid":invalid})));
    }
    assert(!hwm_saved_identity((@{@"id":@2,@"pid":@(INT_MAX+1.)})));
    assert(!hwm_saved_identity(@[]) && !hwm_saved_camera_valid(NSNull.null));
    assert(hwm_saved_camera_valid((@{@"x":@(-1e6),@"y":@10,@"scale":@0.000001})));
    for(id invalid in @[@YES,@(NAN),@(1e300),NSNull.null]) {
        assert(!hwm_saved_geometry((@{@"x":invalid,@"y":@0})));
        assert(!hwm_saved_camera_valid((@{@"x":@1,@"y":invalid,@"scale":@1})));
    }
    for(id invalid in @[@NO,@0,@(-1),@2,@1e-300,@"1",NSNull.null])
        assert(!hwm_saved_camera_valid((@{@"x":@0,@"y":@0,@"scale":invalid})));
    assert(hwm_saved_mark(@"0")==0 && hwm_saved_mark(@"127")==127);
    for(id key in @[@"0a",@"",@"128",@"-1",@"01",@"abc",@1]) assert(hwm_saved_mark(key)<0);
    CGRect frame=CGRectNull;
    assert(!hwm_encode_json((@{@"nativeX":@(frame.origin.x)})));
    assert(!hwm_report_frame(&frame,true) && CGRectEqualToRect(frame,CGRectZero));
    assert(hwm_encode_json((@{@"nativeX":@(frame.origin.x)})));
    frame=CGRectMake(-50,0,300,100);
    assert(hwm_report_frame(&frame,true));
    assert(!hwm_report_frame(&frame,false) && CGRectEqualToRect(frame,CGRectZero));
    frame=CGRectMake(0,NAN,20,20);
    assert(!hwm_report_frame(&frame,true));
    puts("Plane input, restore identity and JSON validity tests passed");
}}
