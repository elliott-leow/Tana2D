#import <Foundation/Foundation.h>
#include <assert.h>
#include "../src/plane_late_restore.m"

int main(void) { @autoreleasepool {
    NSDictionary *entry=@{@"id":@8,@"pid":@24,@"x":@(-4200),@"y":@700,
                          @"width":@920,@"height":@436,@"floating":@NO};
    hwm_late_reset(1);
    hwm_late_remember(entry,25);
    assert(!hwm_late_take(8,24,2));
    hwm_late_remember(entry,24);
    assert(!hwm_late_take(8,25,2));
    hwm_late_remember(entry,24);
    assert(!hwm_late_take(8,24,62));
    hwm_late_remember(entry,24);
    hwm_late_reset(80);
    assert(!hwm_late_take(8,24,81));
    hwm_late_remember(entry,24);
    assert([hwm_late_take(8,24,93) isEqual:entry]);
    assert(!hwm_late_take(8,24,94));
    NSMutableDictionary *bad=[entry mutableCopy];
    bad[@"floating"]=@YES;
    hwm_late_remember(bad,24);
    assert(!hwm_late_take(8,24,95));
    bad[@"floating"]=@NO;
    bad[@"x"]=@(NAN);
    hwm_late_remember(bad,24);
    assert(!hwm_late_take(8,24,96));
    bad[@"x"]=@1e308;
    hwm_late_remember(bad,24);
    assert(!hwm_late_take(8,24,97));
    bad[@"x"]=@123; bad[@"id"]=@YES;
    hwm_late_remember(bad,24);
    assert(!hwm_late_take(1,24,98));
    [bad release];
    [hwm_late_tiles release];
    puts("late tile identity, expiry, geometry and single-use tests passed");
}}
