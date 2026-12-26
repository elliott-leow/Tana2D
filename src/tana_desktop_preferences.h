/* Per-user macOS desktop conflict preferences. No services are restarted.
 * The bookkeeping domain is separate from the app's ordinary defaults. */
#ifndef TANA_DESKTOP_PREFERENCES_H
#define TANA_DESKTOP_PREFERENCES_H
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

static NSString *const TanaDesktopPreferencesDomain = @"com.apple.WindowManager";
static NSString *const TanaDesktopPreferencesBookkeepingDomain = @"dev.tana2d.desktop-preferences";
static NSString *const TanaDesktopPreferencesRecordsKey = @"records";

static id tana_dp_read(NSString *domain, NSString *key)
{
    return [(id)CFPreferencesCopyValue((CFStringRef)key, (CFStringRef)domain,
                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost) autorelease];
}
static void tana_dp_write(NSString *domain, NSString *key, id value)
{
    CFPreferencesSetValue((CFStringRef)key, (CFPropertyListRef)value, (CFStringRef)domain,
                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static BOOL tana_dp_sync(NSString *domain)
{
    return CFPreferencesSynchronize((CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static NSArray *tana_dp_keys(NSInteger major)
{
    NSMutableArray *keys = [NSMutableArray array];
    if (major >= 14) [keys addObject:@"EnableStandardClickToShowDesktop"];
    if (major >= 15) [keys addObjectsFromArray:@[@"EnableTilingByEdgeDrag", @"EnableTopTilingByEdgeDrag", @"EnableTilingOptionAccelerator"]];
    return keys;
}
/* Internal domain-parameterized implementation also allows isolated tests. */
static BOOL tana_dp_apply(NSString *domain, NSString *book, NSInteger major, BOOL explicitReapply)
{
    if (!tana_dp_sync(domain) || !tana_dp_sync(book)) return NO;
    id saved = tana_dp_read(book, TanaDesktopPreferencesRecordsKey);
    if (saved && ![saved isKindOfClass:[NSDictionary class]]) return NO;
    NSMutableDictionary *records = saved ? [saved mutableCopy] : [[NSMutableDictionary alloc] init];
    BOOL ok = YES;
    for (NSString *key in tana_dp_keys(major)) {
        id oldRecord = records[key];
        if (oldRecord && ![oldRecord isKindOfClass:[NSDictionary class]]) { ok = NO; continue; }
        if (!explicitReapply && oldRecord) continue;
        if (CFPreferencesAppValueIsForced((CFStringRef)key, (CFStringRef)domain)) continue;
        id current = tana_dp_read(domain, key);
        /* A repeated explicit apply must retain the original snapshot if our
         * false value is still present. Otherwise capture the user's new value. */
        NSDictionary *record = nil;
        if (explicitReapply && [oldRecord[@"active"] boolValue] && [current isEqual:@NO]) record = oldRecord;
        else record = current ? @{@"active":@YES, @"present":@YES, @"value":current} : @{@"active":@YES, @"present":@NO};
        records[key] = record;
        tana_dp_write(book, TanaDesktopPreferencesRecordsKey, records);
        if (!tana_dp_sync(book)) { ok = NO; break; } /* snapshot before modification */
        tana_dp_write(domain, key, @NO);
        if (!tana_dp_sync(domain)) { ok = NO; break; }
    }
    [records release];
    return ok;
}
static BOOL tana_dp_restore(NSString *domain, NSString *book)
{
    if (!tana_dp_sync(domain) || !tana_dp_sync(book)) return NO;
    id saved = tana_dp_read(book, TanaDesktopPreferencesRecordsKey);
    if (!saved) return YES;
    if (![saved isKindOfClass:[NSDictionary class]]) return NO;
    NSMutableDictionary *records = [saved mutableCopy];
    BOOL ok = YES;
    for (NSString *key in [records allKeys]) {
        id record = records[key];
        if (![record isKindOfClass:[NSDictionary class]] || ![record[@"active"] boolValue]) continue;
        if (CFPreferencesAppValueIsForced((CFStringRef)key, (CFStringRef)domain)) { ok = NO; continue; }
        id current = tana_dp_read(domain, key);
        if ([current isEqual:@NO]) {
            id original = [record[@"present"] boolValue] ? record[@"value"] : nil;
            if ([record[@"present"] boolValue] && !original) { ok = NO; continue; }
            tana_dp_write(domain, key, original);
            if (!tana_dp_sync(domain)) { ok = NO; continue; }
        }
        /* Keep the marker so a future launch never undoes an explicit restore. */
        records[key] = @{@"active":@NO};
        tana_dp_write(book, TanaDesktopPreferencesRecordsKey, records);
        if (!tana_dp_sync(book)) { ok = NO; break; }
    }
    [records release];
    return ok;
}
static NSDictionary *tana_dp_status(NSString *domain, NSString *book)
{
    tana_dp_sync(domain); tana_dp_sync(book);
    id records = tana_dp_read(book, TanaDesktopPreferencesRecordsKey);
    if (![records isKindOfClass:[NSDictionary class]]) records = @{};
    BOOL active = NO, changed = NO;
    for (NSString *key in records) {
        id record = records[key];
        if (![record isKindOfClass:[NSDictionary class]] || ![record[@"active"] boolValue]) continue;
        active = YES;
        if (![tana_dp_read(domain, key) isEqual:@NO]) changed = YES;
    }
    return @{@"initialized":@([records count] > 0), @"active":@(active), @"changed":@(changed)};
}
static NSInteger tana_dp_os_major(void) { return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion; }
static BOOL tana_desktop_preferences_apply_once(void) { return tana_dp_apply(TanaDesktopPreferencesDomain, TanaDesktopPreferencesBookkeepingDomain, tana_dp_os_major(), NO); }
static BOOL tana_desktop_preferences_reapply(void) { return tana_dp_apply(TanaDesktopPreferencesDomain, TanaDesktopPreferencesBookkeepingDomain, tana_dp_os_major(), YES); }
static BOOL tana_desktop_preferences_restore(void) { return tana_dp_restore(TanaDesktopPreferencesDomain, TanaDesktopPreferencesBookkeepingDomain); }
static NSDictionary *tana_desktop_preferences_status(void) { return tana_dp_status(TanaDesktopPreferencesDomain, TanaDesktopPreferencesBookkeepingDomain); }
#endif
