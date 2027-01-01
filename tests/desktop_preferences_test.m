#import <Foundation/Foundation.h>
#import "../src/tana_desktop_preferences.h"
#include <assert.h>
int main(void) { @autoreleasepool {
    NSString *suffix = NSUUID.UUID.UUIDString;
    NSString *domain = [@"dev.tana2d.test.desktop." stringByAppendingString:suffix];
    NSString *book = [@"dev.tana2d.test.book." stringByAppendingString:suffix];
    NSString *wall = @"EnableStandardClickToShowDesktop", *edge = @"EnableTilingByEdgeDrag";
    tana_dp_write(domain, wall, @YES); assert(tana_dp_sync(domain));
    assert(tana_dp_apply(domain, book, 14, NO));
    assert([tana_dp_read(domain, wall) isEqual:@NO]);
    assert(tana_dp_read(domain, edge) == nil);
    assert(tana_dp_apply(domain, book, 15, NO));
    assert([tana_dp_read(domain, edge) isEqual:@NO]);
    tana_dp_write(domain, wall, @2); assert(tana_dp_sync(domain));
    assert([tana_dp_status(domain, book)[@"changed"] boolValue]);
    assert(tana_dp_apply(domain, book, 15, NO));
    assert([tana_dp_read(domain, wall) isEqual:@2]);
    assert(tana_dp_restore(domain, book));
    assert([tana_dp_read(domain, wall) isEqual:@2]);
    assert(tana_dp_read(domain, edge) == nil);
    assert(tana_dp_apply(domain, book, 15, NO));
    assert([tana_dp_read(domain, wall) isEqual:@2]);
    assert(tana_dp_apply(domain, book, 15, YES));
    assert(tana_dp_apply(domain, book, 15, YES));
    assert(tana_dp_restore(domain, book));
    assert([tana_dp_read(domain, wall) isEqual:@2]);
    assert(tana_dp_read(domain, edge) == nil);
    /* Removing a preference while Tana's adjustment is active is a user
     * change, and restore must leave it absent. */
    tana_dp_write(domain, wall, @YES); assert(tana_dp_sync(domain));
    assert(tana_dp_apply(domain, book, 14, YES));
    tana_dp_write(domain, wall, nil); assert(tana_dp_sync(domain));
    assert([tana_dp_status(domain,book)[@"changed"] boolValue]);
    assert(tana_dp_restore(domain,book));
    assert(tana_dp_read(domain,wall)==nil);
    /* A corrupt snapshot must not cause a partial apply or a write to
     * an unrelated macOS preference, even when its format looks valid. */
    NSString *other=@"UnrelatedPreference";
    tana_dp_write(domain,other,@NO); assert(tana_dp_sync(domain));
    NSDictionary *unexpected=@{other:@{@"active":@YES,@"present":@YES,@"value":@YES}};
    tana_dp_write(book,TanaDesktopPreferencesRecordsKey,unexpected); assert(tana_dp_sync(book));
    assert([tana_dp_status(domain,book)[@"invalid"] boolValue]);
    assert(!tana_dp_apply(domain,book,15,YES));
    assert(!tana_dp_restore(domain,book));
    assert([tana_dp_read(domain,other) isEqual:@NO] && !tana_dp_read(domain,wall));
    assert([tana_dp_read(book,TanaDesktopPreferencesRecordsKey) isEqual:unexpected]);
    tana_dp_write(domain,other,nil);
    /* Malformed records are neither interpreted nor silently replaced. */
    NSDictionary *bad=@{wall:@{@"active":@[]}};
    tana_dp_write(book,TanaDesktopPreferencesRecordsKey,bad); assert(tana_dp_sync(book));
    assert([tana_dp_status(domain,book)[@"invalid"] boolValue]);
    assert(!tana_dp_apply(domain,book,14,YES)); assert(!tana_dp_restore(domain,book));
    assert([tana_dp_read(book,TanaDesktopPreferencesRecordsKey) isEqual:bad]);
    assert(tana_dp_read(domain,wall)==nil);
    tana_dp_write(book,TanaDesktopPreferencesRecordsKey,@[]); assert(tana_dp_sync(book));
    assert([tana_dp_status(domain,book)[@"invalid"] boolValue]);
    assert(!tana_dp_restore(domain,book));
    for (NSString *key in tana_dp_keys(15)) tana_dp_write(domain, key, nil);
    tana_dp_write(book, TanaDesktopPreferencesRecordsKey, nil);
    assert(tana_dp_sync(domain) && tana_dp_sync(book));
} return 0; }
