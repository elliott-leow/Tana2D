/* Standalone setup. No window management runs until every required check passes. */
#import <ServiceManagement/ServiceManagement.h>
#import <CommonCrypto/CommonDigest.h>
#include <libproc.h>
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "tana_config.h"
#import "tana_display_settings.h"
#import "tana_desktop_preferences.h"
#import "tana_install.h"
#import "tana_manager_lock.h"
static TanaShortcutBinding *tana_parse_binding(NSString *, NSString *, NSUInteger);
static TanaConfigSnapshot *tana_snapshot(NSDictionary *, NSDictionary *);
static NSUInteger tana_parse_modifiers(NSString *);
static NSDictionary *tana_key_codes(void);
static BOOL tana_shortcut_implicit_fn(unsigned short);
static NSString *tana_lower(id);
static BOOL tana_file_absent(NSString *);
static BOOL tana_private_atomic_write(NSString *, NSData *, NSError **);
static NSDictionary *hwm_default_shortcuts(void);
static NSArray *hwm_pinch_default_apps(void);

#define TANA2D_HELPER_PATH "/Library/PrivilegedHelperTools/dev.tana2d.window-helper"
static NSString *const TanaHelperPath=@TANA2D_HELPER_PATH;

static NSString *tana_shell_quote(NSString *value)
{ return [NSString stringWithFormat:@"'%@'",[value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]; }

/* Services and automation clients may start without USER. Resolve the
 * authenticated account once for the lock, the helper and the CLI socket.
 * The reentrant lookup is safe during background setup polling. */
static const char *tana_login_name(void)
{
    static const char *name;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        struct passwd record,*account=NULL;
        char storage[16384];
        if(!getpwuid_r(getuid(),&record,storage,sizeof(storage),&account) &&
           account && account->pw_name && account->pw_name[0]) name=strdup(account->pw_name);
    });
    return name;
}

/* Setup, the diagnostic CLI and startup must agree. A reachable helper
 * without plane transforms cannot run the window manager. */
static bool tana_backend_compatible(const char *version,uint32_t attributes)
{
    return OSAX_VERSION_COMPATIBLE(version) && (attributes & OSAX_ATTRIB_PLANE_TRANSFORM);
}
static BOOL tana_backend_ready(void)
{
    const char *user=tana_login_name();
    if(!user) return NO;
    char version[256]={0}; uint32_t attributes=0;
    snprintf(g_sa_socket_file,sizeof(g_sa_socket_file),SA_SOCKET_PATH_FMT,user);
    return scripting_addition_request_handshake(version,sizeof(version),&attributes) && tana_backend_compatible(version,attributes);
}

/* A read-only check for setup's status page. It opens its own connection and
 * leaves the running window manager's capability state and pending frame
 * reply alone, so polling it can never make a live frame fail. */
static BOOL tana_backend_probe(void)
{
    const char *user=tana_login_name();
    if(!user) return NO;
    char path[sizeof(g_sa_socket_file)]; snprintf(path,sizeof(path),SA_SOCKET_PATH_FMT,user);
    const char request[]={0x01,0x00,SA_OPCODE_HANDSHAKE};
    char version[256]={0}; uint32_t attributes=0;
    return hwm_sa_handshake(path,request,sizeof(request),version,sizeof(version),&attributes,HWM_SA_TIMEOUT_MS) &&
           tana_backend_compatible(version,attributes);
}

static BOOL tana_security_ready(void)
{
    if(!scripting_addition_is_sip_friendly()) return NO;
#ifdef __arm64__
    if(!scripting_addition_is_arm64e_enabled()) return NO;
#endif
    return YES;
}

/* The shared lock remains intentional: two window managers must not manipulate
 * the same windows. Merely inspecting it does not create or acquire a lock. */
static pid_t tana_other_manager(void)
{
    const char *user=tana_login_name(); if(!user) return 0;
    char path[1024]; snprintf(path,sizeof(path),"/tmp/yabai_%s.lock",user);
    return tana_manager_owner(path);
}
static BOOL tana_manager_matches_request(id requested,NSDictionary *shown,pid_t current)
{
    return current>1 && current!=getpid() && [requested isKindOfClass:NSNumber.class] &&
           !tana_dp_bool(requested) && [requested isEqual:@(current)] &&
           [shown[@"step"] isEqual:@"otherManager"] && [shown[@"otherManagerPID"] isEqual:requested];
}

static int tana_run(NSString *path,NSArray *arguments)
{
    NSTask *task=[[[NSTask alloc] init] autorelease]; task.launchPath=path; task.arguments=arguments;
    task.standardInput=[NSFileHandle fileHandleWithNullDevice];
    task.standardOutput=[NSFileHandle fileHandleWithNullDevice]; task.standardError=[NSFileHandle fileHandleWithNullDevice];
    if(![task launchAndReturnError:NULL]) return 127;
    /* A loader must never hold up login indefinitely. */
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:15];
    while(task.running && deadline.timeIntervalSinceNow>0) [NSThread sleepForTimeInterval:.05];
    if(task.running) { [task terminate]; return 124; }
    return task.terminationStatus;
}

/* A payload already in Dock is not loaded twice, so once its socket's name
 * has gone from /tmp, running the loader changes nothing and the manager can
 * never connect again: on 2026-11-28 the helper stayed "disconnected" after
 * every attempt. Helpers from 0.5.13 listen under the name again by
 * themselves; an older one can be reached only by restarting Dock, which
 * loads a fresh helper. Orphaned means exactly that case: the name is gone,
 * and Dock still holds a socket bound to it. */
static pid_t tana_dock_pid(void)
{ return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject.processIdentifier; }
static BOOL tana_helper_orphaned(void)
{
    const char *user=tana_login_name(); if(!user) return NO;
    char path[sizeof(g_sa_socket_file)]; snprintf(path,sizeof(path),SA_SOCKET_PATH_FMT,user);
    struct stat info;
    if(lstat(path,&info)==0 || errno!=ENOENT) return NO;
    pid_t dock=tana_dock_pid(); if(dock<=0) return NO;
    int size=proc_pidinfo(dock,PROC_PIDLISTFDS,0,NULL,0); if(size<=0) return NO;
    struct proc_fdinfo *fds=malloc((size_t)size); if(!fds) return NO;
    size=proc_pidinfo(dock,PROC_PIDLISTFDS,0,fds,size);
    BOOL orphaned=NO;
    for(int i=0;i<size/(int)sizeof(*fds) && !orphaned;i++) {
        if(fds[i].proc_fdtype!=PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        if(proc_pidfdinfo(dock,fds[i].proc_fd,PROC_PIDFDSOCKETINFO,&socket,sizeof(socket))!=(int)sizeof(socket)) continue;
        if(socket.psi.soi_family!=AF_UNIX) continue;
        const struct sockaddr_un *bound=&socket.psi.soi_proto.pri_un.unsi_addr.ua_sun;
        orphaned=!strncmp(bound->sun_path,path,sizeof(bound->sun_path));
    }
    free(fds);
    return orphaned;
}
/* Restarts Dock and loads the helper into the new one. Blocks for a few
 * seconds. The running manager does not call this: it only restarts Dock,
 * and its own Dock-restart handling (DOCK_DID_RESTART) loads the helper. */
static void tana_helper_restart_dock(void)
{
    pid_t old=tana_dock_pid();
    NSLog(@"Tana2D: the window helper in Dock lost its socket; restarting Dock to load it again");
    tana_run(@"/usr/bin/killall",@[@"Dock"]);
    for(int i=0;i<100;i++) { pid_t now=tana_dock_pid(); if(now>0 && now!=old) break; usleep(100000); }
    usleep(1500000); // As after any Dock restart: let it finish launching first.
    tana_run(@"/usr/bin/sudo",@[@"-n",TanaHelperPath,@"--load-sa"]);
}

static BOOL tana_protected_directory(const char *path)
{
    struct stat info;
    if(lstat(path,&info)!=0) { if(errno!=ENOENT || mkdir(path,0755)!=0) return NO; if(lstat(path,&info)!=0) return NO; }
    return S_ISDIR(info.st_mode) && info.st_uid==0 && !(info.st_mode&0022);
}

static BOOL tana_write_fd(int fd,NSData *data,mode_t mode)
{
    const char *bytes=data.bytes; size_t remaining=data.length;
    while(remaining) { ssize_t n=write(fd,bytes,remaining); if(n<0 && errno==EINTR) continue; if(n<=0) return NO; bytes+=n; remaining-=n; }
    return fchown(fd,0,0)==0 && fchmod(fd,mode)==0 && fsync(fd)==0;
}

/* A root-owned immutable copy, not the user-writable app, receives the narrowly
 * scoped sudo rule. It can only load the embedded, fixed-path Tana2D payload. */
static int tana_install_helper(const char *uid_text)
{
    if(getuid()!=0 || !uid_text || !*uid_text) return 1;
    char *end=NULL; errno=0; unsigned long raw=strtoul(uid_text,&end,10);
    if(errno || !end || *end || raw<501 || raw>UINT32_MAX) return 2;
    struct passwd *pw=getpwuid((uid_t)raw); if(!pw) return 2;
    NSString *username=@(pw->pw_name);
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"];
    if(!username.length || [username rangeOfCharacterFromSet:allowed.invertedSet].location!=NSNotFound) return 2;
    if(!tana_protected_directory("/Library/PrivilegedHelperTools") || !tana_protected_directory("/private/etc/sudoers.d")) return 3;
    NSString *source=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/tana2d-window-helper"];
    NSData *binary=[NSData dataWithContentsOfFile:source]; if(!binary.length || binary.length>UINT32_MAX) return 4;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(binary.bytes,(CC_LONG)binary.length,digest);
    NSMutableString *hash=[NSMutableString string]; for(unsigned i=0;i<sizeof(digest);i++) [hash appendFormat:@"%02x",digest[i]];
    NSString *rule=[NSString stringWithFormat:@"# Tana2D: only load the root-owned window helper.\n%@ ALL=(root) NOPASSWD: sha256:%@ %s --load-sa\n",username,hash,TANA2D_HELPER_PATH];
    char helper_tmp[]="/Library/PrivilegedHelperTools/.tana2d-XXXXXX";
    char rule_tmp[]="/private/etc/sudoers.d/.tana2d-XXXXXX";
    int helper_fd=mkstemp(helper_tmp),rule_fd=mkstemp(rule_tmp); int result=5;
    if(helper_fd<0 || rule_fd<0) goto done;
    if(!tana_write_fd(helper_fd,binary,0755) || !tana_write_fd(rule_fd,[rule dataUsingEncoding:NSUTF8StringEncoding],0440)) goto done;
    if(tana_run(@"/usr/sbin/visudo",@[@"-cf",@(rule_tmp)])!=0) goto done;
    if(tana_run(@"/usr/bin/codesign",@[@"--verify",@"--strict",@(helper_tmp)])!=0) goto done;
    if(rename(helper_tmp,TANA2D_HELPER_PATH)!=0) goto done;
    NSString *rule_path=[NSString stringWithFormat:@"/private/etc/sudoers.d/tana2d-%lu",raw];
    if(rename(rule_tmp,rule_path.fileSystemRepresentation)!=0) goto done;
    result=0;
done:
    if(helper_fd>=0) close(helper_fd); if(rule_fd>=0) close(rule_fd);
    unlink(helper_tmp); unlink(rule_tmp);
    return result;
}

static NSString *tana_run_output(NSString *path,NSArray *arguments)
{
    NSTask *task=[[[NSTask alloc] init] autorelease]; task.launchPath=path; task.arguments=arguments;
    NSPipe *pipe=[NSPipe pipe]; task.standardInput=[NSFileHandle fileHandleWithNullDevice];
    task.standardOutput=pipe; task.standardError=[NSFileHandle fileHandleWithNullDevice];
    if(![task launchAndReturnError:NULL]) return nil;
    NSData *data=[pipe.fileHandleForReading readDataToEndOfFile]; [task waitUntilExit];
    return task.terminationStatus==0 ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
}

/* The stored value, which takes effect on the next boot; kern.bootargs is the current boot. */
static NSArray *tana_stored_boot_args(void);
/* Status is polled every second while setup is open. The stored value only
 * changes when setup writes it, so read it once and again after that write. */
static NSArray *tana_boot_args_cache;
static void tana_boot_args_invalidate(void) { @synchronized(NSArray.class) { [tana_boot_args_cache release]; tana_boot_args_cache=nil; } }
#ifdef __arm64__
static NSArray *tana_cached_boot_args(void)
{
    @synchronized(NSArray.class) {
        if(!tana_boot_args_cache) tana_boot_args_cache=[tana_stored_boot_args() copy];
        return [[tana_boot_args_cache retain] autorelease];
    }
}
#endif
static NSArray *tana_stored_boot_args(void)
{
    NSString *output=tana_run_output(@"/usr/sbin/nvram",@[@"boot-args"]);
    NSRange tab=[output rangeOfString:@"\t"];
    if(tab.location==NSNotFound) return @[];
    NSString *value=[output substringFromIndex:NSMaxRange(tab)];
    NSMutableArray *parts=[NSMutableArray array];
    for(NSString *part in [value componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) if(part.length) [parts addObject:part];
    return parts;
}

/* Appends the helper's boot argument and preserves every existing argument.
 * Runs only as root, only when the user chooses it in setup. */
static int tana_enable_arm64e_boot_arg(void)
{
    if(getuid()!=0) return 1;
    NSArray *parts=tana_stored_boot_args();
    if([parts containsObject:@"-arm64e_preview_abi"]) return 0;
    NSString *value=[[parts arrayByAddingObject:@"-arm64e_preview_abi"] componentsJoinedByString:@" "];
    return tana_run(@"/usr/sbin/nvram",@[[@"boot-args=" stringByAppendingString:value]])==0 ? 0 : 3;
}

static BOOL tana_session_unlocked(void)
{
    CFDictionaryRef session=CGSessionCopyCurrentDictionary();
    BOOL unlocked=session && ![((__bridge NSDictionary *)session)[@"CGSSessionScreenIsLocked"] boolValue];
    if(session) CFRelease(session);
    return unlocked;
}

/* A configured login item must survive an arbitrarily long locked session.
 * Waiting is not a setup failure; only evaluate setup after the user returns. */
static void tana_startup_wait_for_unlock(BOOL (^is_unlocked)(void),void (^wait_tick)(void))
{
    if(is_unlocked()) return;
    NSLog(@"Tana2D startup: waiting for the desktop to unlock");
    do { @autoreleasepool { wait_tick(); } } while(!is_unlocked());
    NSLog(@"Tana2D startup: desktop unlocked; continuing startup");
}

/* Accessibility grants follow the app's location; a copy in Downloads or a
 * disk image is easily lost or translocated. A bare development binary is exempt. */
static BOOL tana_in_applications(NSString *bundle_path)
{
    if(![bundle_path.pathExtension isEqual:@"app"]) return YES;
    NSString *user=[NSHomeDirectory() stringByAppendingPathComponent:@"Applications/"];
    return [bundle_path hasPrefix:@"/Applications/"] || [bundle_path hasPrefix:user];
}

static BOOL tana_installed_desktop_preferences(void)
{
    NSString *bundle=NSBundle.mainBundle.bundlePath;
    if(![bundle.pathExtension isEqual:@"app"] || !tana_in_applications(bundle) ||
       ![NSBundle.mainBundle.bundleIdentifier isEqual:@"dev.tana2d.manager"]) return YES;
    return tana_desktop_preferences_apply_once();
}

/* Startup and setup must agree on which desktop can host the first
 * plane. A fullscreen app on one display leaves other displays usable.
 * Read only each display's current Space. Never switch it during startup. */
static uint64_t tana_startup_desktop(int connection,uint64_t focused)
{
    if(focused && SLSSpaceGetType(connection,focused)==0) return focused;
    CFStringRef display=SLSCopyActiveMenuBarDisplayIdentifier(connection);
    uint64_t space=display ? SLSManagedDisplayGetCurrentSpace(connection,display) : 0;
    if(display) CFRelease(display);
    if(space && SLSSpaceGetType(connection,space)==0) return space;
    CFArrayRef list=SLSCopyManagedDisplaySpaces(connection);
    if(!list) return 0;
    uint64_t found=0;
    for(id entry in (__bridge NSArray *)list) {
        if(![entry isKindOfClass:NSDictionary.class]) continue;
        id identifier=entry[@"Display Identifier"];
        if(![identifier isKindOfClass:NSString.class] || ![identifier length]) continue;
        uint64_t sid=SLSManagedDisplayGetCurrentSpace(connection,(__bridge CFStringRef)identifier);
        if(sid && SLSSpaceGetType(connection,sid)==0) { found=sid; break; }
    }
    CFRelease(list);
    return found;
}

static NSDictionary *tana_setup_status(void)
{
    BOOL unlocked=tana_session_unlocked();
    int connection=SLSMainConnectionID();
    BOOL separate=SLSGetSpaceManagementMode(connection)==1;
    BOOL normal=tana_startup_desktop(connection,0)!=0;
    BOOL sip=scripting_addition_is_sip_friendly();
#ifdef __arm64__
    BOOL arm64e=scripting_addition_is_arm64e_enabled();
    BOOL pending=sip && !arm64e && [tana_cached_boot_args() containsObject:@"-arm64e_preview_abi"];
#else
    BOOL arm64e=YES,pending=NO;
#endif
    return @{@"accessibility":@(AXIsProcessTrusted()),@"security":@(tana_security_ready()),@"backend":@(tana_backend_probe()),
        @"sip":@(sip),@"arm64e":@(arm64e),@"bootArgsPending":@(pending),@"inApplications":@(tana_in_applications(NSBundle.mainBundle.bundlePath)),
        @"helperInstalled":@([[NSFileManager defaultManager] isExecutableFileAtPath:TanaHelperPath]),
        @"sessionUnlocked":@(unlocked),@"separateSpaces":@(separate),@"otherManagerPID":@(tana_other_manager()),
        @"normalDesktop":@(normal),@"desktop":tana_desktop_preferences_status()};
}

static BOOL tana_setup_can_start(NSDictionary *status)
{
    return [status[@"accessibility"] boolValue] && [status[@"backend"] boolValue] && [status[@"sessionUnlocked"] boolValue] &&
           [status[@"separateSpaces"] boolValue] && [status[@"normalDesktop"] boolValue] && ![status[@"otherManagerPID"] intValue];
}

/* Remaining setup steps in the order a person completes them. Each step can
 * only be done once the steps before it are; the Recovery change precedes the
 * boot argument, which precedes its restart, which precedes the helper. */
static NSArray *tana_setup_missing(NSDictionary *s)
{
    NSMutableArray *missing=[NSMutableArray array];
    if(![s[@"inApplications"] boolValue]) [missing addObject:@"move"];
    if(![s[@"accessibility"] boolValue]) [missing addObject:@"accessibility"];
    if(![s[@"backend"] boolValue]) {
        if(![s[@"sip"] boolValue]) [missing addObject:@"recovery"];
        if(![s[@"arm64e"] boolValue]) [missing addObject:[s[@"bootArgsPending"] boolValue] ? @"restart" : @"bootArgs"];
        [missing addObject:@"helper"];
    }
    if(![s[@"separateSpaces"] boolValue]) [missing addObject:@"spaces"];
    if([s[@"otherManagerPID"] intValue]) [missing addObject:@"otherManager"];
    if(![s[@"normalDesktop"] boolValue]) [missing addObject:@"fullscreen"];
    if(![s[@"sessionUnlocked"] boolValue]) [missing addObject:@"locked"];
    return missing;
}

static NSString *tana_settings_path(void)
{
    NSString *base=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    return [[base stringByAppendingPathComponent:@"Tana2D"] stringByAppendingPathComponent:@"config.json"];
}

/* Keyboard & screen reader mode. The values it replaces are kept beside it,
 * so turning it off restores exactly what the person had. */
static NSDictionary *tana_accessible_settings(void)
{
    return @{@"autofocus":@"off",@"focusAfterScroll":@"center",@"showMenuBar":@YES,@"motionStrength":@0,@"haptics":@NO};
}
static NSDictionary *tana_accessible_shortcuts(void)
{
    /* Preserve Spotlight, app Quit, and VoiceOver's Control-Option-P. */
    return @{@"float-alt":@NO,@"utility":@"ctrl+cmd+u",@"utility-mark":@"ctrl+shift+cmd+u",@"float":@"ctrl+shift+alt+cmd+space",@"close":@"ctrl+shift+alt+cmd+q",@"commands":@"ctrl+cmd+p"};
}
static BOOL tana_keyboard_mode(NSDictionary *config)
{
    NSDictionary *settings=[config[@"settings"] isKindOfClass:NSDictionary.class] ? config[@"settings"] : nil;
    return [settings[@"keyboardMode"] isKindOfClass:NSNumber.class] && [settings[@"keyboardMode"] boolValue];
}
/* Older installations can have keyboard mode enabled and intentional JSON
 * overrides. Leave those choices visible, editable and intact on restore. */
static BOOL tana_keyboard_manages(NSDictionary *config,NSString *key,BOOL shortcut)
{
    if(!tana_keyboard_mode(config)) return NO;
    id preset=shortcut ? tana_accessible_shortcuts()[key] : tana_accessible_settings()[key];
    return preset && [config[shortcut ? @"shortcuts" : @"settings"][key] isEqual:preset];
}
static NSMutableDictionary *tana_accessible_configuration(NSDictionary *original)
{
    NSMutableDictionary *decoded=[[original mutableCopy] autorelease];
    NSMutableDictionary *settings=[[decoded[@"settings"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *shortcuts=[[decoded[@"shortcuts"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    if(!tana_keyboard_mode(original)) {
        NSMutableDictionary *saved=[NSMutableDictionary dictionary],*savedShortcuts=[NSMutableDictionary dictionary];
        for(NSString *key in tana_accessible_settings()) saved[key]=settings[key] ?: NSNull.null;
        for(NSString *key in tana_accessible_shortcuts()) savedShortcuts[key]=shortcuts[key] ?: NSNull.null;
        settings[@"keyboardModeRestore"]=@{@"settings":saved,@"shortcuts":savedShortcuts};
    }
    [settings addEntriesFromDictionary:tana_accessible_settings()]; settings[@"keyboardMode"]=@YES;
    [shortcuts addEntriesFromDictionary:tana_accessible_shortcuts()];
    decoded[@"settings"]=settings; decoded[@"shortcuts"]=shortcuts;
    return decoded;
}
/* Restore the user's previous focus choice when leaving keyboard mode. */
static NSMutableDictionary *tana_trackpad_configuration(NSDictionary *original)
{
    NSMutableDictionary *decoded=[[original mutableCopy] autorelease];
    NSMutableDictionary *settings=[[decoded[@"settings"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *shortcuts=[[decoded[@"shortcuts"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    NSDictionary *restore=[settings[@"keyboardModeRestore"] isKindOfClass:NSDictionary.class] ? settings[@"keyboardModeRestore"] : nil;
    if(tana_keyboard_mode(original)) {
        NSDictionary *savedSettings=[restore[@"settings"] isKindOfClass:NSDictionary.class] ? restore[@"settings"] : @{};
        NSDictionary *savedShortcuts=[restore[@"shortcuts"] isKindOfClass:NSDictionary.class] ? restore[@"shortcuts"] : @{};
        for(NSString *key in tana_accessible_settings()) if(tana_keyboard_manages(original,key,NO)) {
            id v=savedSettings[key]; if(v && v!=NSNull.null) settings[key]=v; else [settings removeObjectForKey:key];
        }
        for(NSString *key in tana_accessible_shortcuts()) if(tana_keyboard_manages(original,key,YES)) {
            id v=savedShortcuts[key]; if(v && v!=NSNull.null) shortcuts[key]=v; else [shortcuts removeObjectForKey:key];
        }
    }
    [settings removeObjectForKey:@"keyboardMode"]; [settings removeObjectForKey:@"keyboardModeRestore"];
    if(!tana_keyboard_mode(original)) settings[@"autofocus"]=@"pointer-movement";
    decoded[@"settings"]=settings; decoded[@"shortcuts"]=shortcuts;
    return decoded;
}

static NSDictionary *tana_read_configuration(void)
{
    NSData *data=[NSData dataWithContentsOfFile:tana_settings_path()];
    id decoded=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [decoded isKindOfClass:NSDictionary.class] ? decoded : nil;
}

static void tana_setup_menu(void)
{
    if(NSApp.mainMenu) return;
    NSMenu *main=[[[NSMenu alloc] initWithTitle:@"Tana2D"] autorelease];
    NSMenuItem *application=[[[NSMenuItem alloc] initWithTitle:@"Tana2D" action:nil keyEquivalent:@""] autorelease];
    NSMenu *appMenu=[[[NSMenu alloc] initWithTitle:@"Tana2D"] autorelease];
    [appMenu addItemWithTitle:@"Quit Tana2D" action:@selector(terminate:) keyEquivalent:@"q"];
    application.submenu=appMenu; [main addItem:application];
    NSMenuItem *edit=[[[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""] autorelease];
    NSMenu *editMenu=[[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [editMenu addItem:NSMenuItem.separatorItem];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    edit.submenu=editMenu; [main addItem:edit];
    NSMenuItem *window=[[[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""] autorelease];
    NSMenu *windowMenu=[[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [windowMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    window.submenu=windowMenu; [main addItem:window]; NSApp.mainMenu=main;
}

static NSURL *tana_setup_page_url(void)
{
    NSURL *bundled=[NSBundle.mainBundle URLForResource:@"onboarding" withExtension:@"html"];
    if(bundled || [NSBundle.mainBundle.bundlePath.pathExtension isEqual:@"app"]) return bundled;
    /* Development builds run outside a bundle; use the source tree's page. */
    NSString *source=[[@(__FILE__) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"setup_ui/onboarding.html"];
    if(!source.isAbsolutePath) source=[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:source];
    source=source.stringByStandardizingPath;
    return [NSFileManager.defaultManager fileExistsAtPath:source] ? [NSURL fileURLWithPath:source] : nil;
}

static BOOL tana_setup_page_matches(NSURL *page,NSURL *url,BOOL mainFrame)
{
    return mainFrame && page.isFileURL && url.isFileURL &&
        [page.absoluteURL.URLByStandardizingPath isEqual:url.absoluteURL.URLByStandardizingPath];
}

static NSDictionary *tana_setup_controls(NSDictionary *config)
{
    // The page edits settings and shortcut chords. Keep launch commands,
    // app rules and other unrelated configuration in the native process.
    NSMutableDictionary *controls=[NSMutableDictionary dictionary];
    if([config[@"settings"] isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *settings=[[config[@"settings"] mutableCopy] autorelease];
        [settings removeObjectForKey:@"commands"];
        controls[@"settings"]=settings;
    }
    if([config[@"shortcuts"] isKindOfClass:NSDictionary.class]) controls[@"shortcuts"]=config[@"shortcuts"];
    return controls;
}

static NSString *const TanaSetupStartedKey=@"TanaSetupStarted";
static NSString *const TanaSetupCompletedKey=@"TanaSetupCompleted";
static NSString *const TanaSetupResumeLoginKey=@"TanaSetupResumeLoginItem";

/* The page is drawn edge to edge; this strip keeps the title bar draggable. */
@interface TanaSetupDragStrip : NSView
@end
static BOOL tana_prepare_configuration(NSString *path, NSError **error)
{
    NSData *existing=[NSData dataWithContentsOfFile:path options:0 error:error];
    if (existing) return YES;
    if (!tana_file_absent(path)) return NO;
    if (error) *error=nil;
    NSData *initial=[@"{\n  \"settings\": {},\n  \"shortcuts\": {}\n}\n" dataUsingEncoding:NSUTF8StringEncoding];
    return tana_private_atomic_write(path,initial,error);
}

@implementation TanaSetupDragStrip
- (BOOL)mouseDownCanMoveWindow { return YES; }
- (void)mouseDown:(NSEvent *)event { if(event.clickCount==2) [self.window performZoom:nil]; else [self.window performWindowDragWithEvent:event]; }
@end

@interface TanaSetup : NSObject <NSWindowDelegate,WKScriptMessageHandler,WKNavigationDelegate>
@property(nonatomic,retain) NSWindow *window;
@property(nonatomic,retain) WKWebView *web;
@property(nonatomic,copy) NSURL *pageURL;
@property(nonatomic,retain) WKNavigation *pageLoad;
@property(nonatomic,retain) NSStackView *loadFailure;
@property(nonatomic) NSTimeInterval loadDeadline;
@property(nonatomic,retain) NSTimer *timer;
@property(nonatomic,retain) NSDictionary *lastState, *saveResult, *choiceResult;
@property(nonatomic,copy) NSString *message;
@property(nonatomic) BOOL startup,accepted,busy,preview,loaded,reinstallHelper,gathering,refreshAgain,recording;
+ (instancetype)shared;
- (void)showForStartup:(BOOL)startup preview:(BOOL)preview;
- (void)loadPage:(id)sender;
- (NSDictionary *)state;
- (void)close:(id)sender;
- (BOOL)setLogin:(BOOL)enabled;
- (BOOL)applyStyle:(BOOL)keyboard path:(NSString *)path;
@end

/* Arrow and function-key events carry Function even without a separate Fn
 * press, so these chords cannot coexist reliably with their Fn variant. */
static BOOL tana_bindings_overlap(TanaShortcutBinding *a, TanaShortcutBinding *b)
{
    if (!a || !b || a.keyCode!=b.keyCode) return NO;
    NSUInteger mask=NSUIntegerMax;
    if (tana_shortcut_implicit_fn(a.keyCode)) mask &= ~NSEventModifierFlagFunction;
    return (a.modifiers & mask)==(b.modifiers & mask);
}
static NSArray *tana_recorded_keys(unsigned short keyCode, NSEventModifierFlags flags)
{
    NSMutableArray *keys=[NSMutableArray array];
    if ((flags & NSEventModifierFlagFunction) && !tana_shortcut_implicit_fn(keyCode)) [keys addObject:@"fn"];
    if (flags & NSEventModifierFlagControl) [keys addObject:@"ctrl"];
    if (flags & NSEventModifierFlagOption) [keys addObject:@"alt"];
    if (flags & NSEventModifierFlagShift) [keys addObject:@"shift"];
    if (flags & NSEventModifierFlagCommand) [keys addObject:@"cmd"];
    NSString *key=[tana_key_codes() allKeysForObject:@(keyCode)].firstObject;
    [keys addObject:key ?: [NSString stringWithFormat:@"keycode:%hu",keyCode]];
    return keys;
}

/* Use the same resolver as the event tap, including remaps, conflicts
 * and disabled bindings. Only these seven actions belong to the tour. */
static NSDictionary *tana_tour_shortcuts(NSDictionary *config)
{
    NSDictionary *input=@{@"settings":config[@"settings"] ?: @{}, @"shortcuts":config[@"shortcuts"] ?: @{}};
    NSDictionary *resolved=tana_snapshot(input,hwm_default_shortcuts()).shortcuts;
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for(NSString *action in @[@"left",@"right",@"up",@"down",@"select-window",@"select-window-alt",@"commands"]) {
        TanaShortcutBinding *binding=resolved[action];
        result[action]=binding ? [tana_recorded_keys(binding.keyCode,binding.modifiers) componentsJoinedByString:@"+"] : @"disabled";
    }
    return result;
}

@implementation TanaSetup
+ (instancetype)shared { static TanaSetup *instance; if(!instance) instance=[TanaSetup new]; return instance; }
/* A failed page cannot release the shortcut recorder or offer its own
 * recovery controls. Keep both the error and the retry action in AppKit. */
- (void)pageFailed
{
    self.loaded=self.recording=NO; self.pageURL=nil; self.pageLoad=nil; self.loadDeadline=0;
    self.web.hidden=YES;
    if(self.loadFailure) return;
    NSTextField *title=[NSTextField labelWithString:@"Tana2D couldn’t load Setup & Settings"];
    title.font=[NSFont boldSystemFontOfSize:20]; title.textColor=NSColor.whiteColor;
    NSTextField *hint=[NSTextField labelWithString:@"If trying again doesn’t help, reinstall Tana2D and reopen it."];
    hint.textColor=NSColor.whiteColor;
    NSButton *retry=[NSButton buttonWithTitle:@"Try Again" target:self action:@selector(loadPage:)];
    retry.keyEquivalent=@"\r";
    NSView *content=self.window.contentView;
    self.loadFailure=[NSStackView stackViewWithViews:@[title,hint,retry]];
    self.loadFailure.orientation=NSUserInterfaceLayoutOrientationVertical;
    self.loadFailure.alignment=NSLayoutAttributeCenterX; self.loadFailure.spacing=14;
    self.loadFailure.translatesAutoresizingMaskIntoConstraints=NO;
    [content addSubview:self.loadFailure];
    [NSLayoutConstraint activateConstraints:@[
        [self.loadFailure.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [self.loadFailure.centerYAnchor constraintEqualToAnchor:content.centerYAnchor]]];
    [self.window makeFirstResponder:retry];
}
- (void)loadPage:(id)sender
{
    (void)sender;
    self.loaded=self.recording=NO; self.lastState=nil;
    [self.loadFailure removeFromSuperview]; self.loadFailure=nil;
    NSURL *page=self.pageURL=tana_setup_page_url();
    if(!page) { [self pageFailed]; return; }
    NSURL *folder=page.URLByDeletingLastPathComponent;
    for(NSString *resource in @[@"settings.js",@"settings.css"]) {
        if(![NSFileManager.defaultManager isReadableFileAtPath:[folder URLByAppendingPathComponent:resource].path]) {
            [self pageFailed]; return;
        }
    }
    self.web.hidden=NO;
    self.loadDeadline=NSProcessInfo.processInfo.systemUptime+15;
    self.pageLoad=[self.web loadFileURL:page allowingReadAccessToURL:folder];
    if(!self.pageLoad) [self pageFailed];
    else [self.window makeFirstResponder:self.web];
}
- (void)build
{
    self.window=[[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,920,640) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable|NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO] autorelease];
    self.window.title=@"Tana2D Setup & Settings"; self.window.delegate=self; self.window.releasedWhenClosed=NO;
    self.window.titlebarAppearsTransparent=YES; self.window.titleVisibility=NSWindowTitleHidden;
    self.window.minSize=NSMakeSize(760,560); self.window.backgroundColor=[NSColor colorWithSRGBRed:.04 green:.05 blue:.10 alpha:1];
    WKWebViewConfiguration *configuration=[[[WKWebViewConfiguration alloc] init] autorelease];
    [configuration.userContentController addScriptMessageHandler:self name:@"tana"];
    NSView *content=self.window.contentView;
    self.web=[[[WKWebView alloc] initWithFrame:content.bounds configuration:configuration] autorelease];
    self.web.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable; self.web.navigationDelegate=self;
    [self.web setValue:@NO forKey:@"drawsBackground"];
    self.web.accessibilityLabel=@"Tana2D setup and settings";
    [content addSubview:self.web];
    TanaSetupDragStrip *strip=[[[TanaSetupDragStrip alloc] initWithFrame:NSMakeRect(80,content.bounds.size.height-30,content.bounds.size.width-160,30)] autorelease];
    strip.autoresizingMask=NSViewWidthSizable|NSViewMinYMargin; [content addSubview:strip positioned:NSWindowAbove relativeTo:self.web];
    [self loadPage:nil];
    [self.window center];
    /* A menu equivalent such as Command-W would close the window before
     * WebKit saw it. Capture it only while our recorder owns the keyboard. */
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        BOOL fnChord=(event.modifierFlags & NSEventModifierFlagFunction) && !tana_shortcut_implicit_fn(event.keyCode);
        if(!self.recording || NSApp.keyWindow!=self.window || (!(event.modifierFlags & NSEventModifierFlagCommand) && !fnChord)) return event;
        NSArray *keys=tana_recorded_keys(event.keyCode,event.modifierFlags);
        NSData *data=[NSJSONSerialization dataWithJSONObject:keys options:0 error:NULL];
        NSString *json=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        [self.web evaluateJavaScript:[NSString stringWithFormat:@"preferences.capture(%@.join('+'))",json] completionHandler:nil];
        return nil;
    }];
}
- (NSDictionary *)stateWithStatus:(NSDictionary *)s login:(SMAppServiceStatus)login config:(NSDictionary *)config other:(NSString *)other
{
    NSArray *missing=tana_setup_missing(s);
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
#ifdef __arm64__
    NSString *arch=@"arm64";
#else
    NSString *arch=@"x86_64";
#endif
    NSMutableDictionary *state=[[s mutableCopy] autorelease];
    [state addEntriesFromDictionary:@{@"missing":missing,@"step":missing.firstObject ?: @"ready",@"canStart":@(tana_setup_can_start(s)),
        @"startup":@(self.startup),@"preview":@(self.preview),@"busy":@(self.busy),@"message":self.message ?: @"",@"arch":arch,
        @"otherManager":other ?: @"",@"loginEnabled":@(login==SMAppServiceStatusEnabled),@"loginNeedsApproval":@(login==SMAppServiceStatusRequiresApproval),
        @"resumed":@([defaults boolForKey:TanaSetupStartedKey]),@"completed":@([defaults boolForKey:TanaSetupCompletedKey]),
        @"screens":self.startup ? @[] : tana_screens(),
        @"keyboardMode":@(tana_keyboard_mode(config)), @"saveResult":self.saveResult ?: @{},
        @"tourShortcuts":tana_tour_shortcuts(config), @"choiceResult":self.choiceResult ?: @{},
        @"keyboardSettings":tana_accessible_settings(), @"keyboardShortcuts":tana_accessible_shortcuts(),
        @"configuration":tana_setup_controls(config), @"shortcutDefaults":hwm_default_shortcuts(), @"pinchDefaults":hwm_pinch_default_apps(),
        @"configPath":[tana_settings_path() stringByAbbreviatingWithTildeInPath],
        @"version":[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev"}];
    return state;
}
static NSString *tana_other_manager_name(NSDictionary *s)
{
    pid_t pid=[s[@"otherManagerPID"] intValue];
    return pid ? ([NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName ?: @"another window manager") : @"";
}
- (NSDictionary *)state
{
    NSDictionary *s=tana_setup_status();
    return [self stateWithStatus:s login:SMAppService.mainAppService.status config:tana_read_configuration() other:tana_other_manager_name(s)];
}
- (void)push:(NSDictionary *)state force:(BOOL)force
{
    if(!self.loaded) return;
    if(!force && [state isEqual:self.lastState]) return;
    self.lastState=state;
    NSData *json=[NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
    NSString *script=[NSString stringWithFormat:@"window.tanaUpdate&&window.tanaUpdate(%@)",[[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]];
    [self.web evaluateJavaScript:script completionHandler:nil];
}
/* The status check forks, makes XPC calls and opens the helper socket. Gather
 * it off the main thread so the page never hitches while someone waits on it. */
- (void)refresh:(id)sender
{
    if(!self.loaded) {
        if(self.loadDeadline && NSProcessInfo.processInfo.systemUptime>=self.loadDeadline) [self pageFailed];
        return;
    }
    BOOL force=sender==self;
    if(self.gathering) { if(force) self.refreshAgain=YES; return; }
    self.gathering=YES;
    [self retain];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            NSDictionary *s=[tana_setup_status() retain];
            SMAppServiceStatus login=SMAppService.mainAppService.status;
            NSDictionary *config=[tana_read_configuration() retain];
            NSString *other=[tana_other_manager_name(s) retain];
            dispatch_async(dispatch_get_main_queue(),^{
                self.gathering=NO;
                BOOL again=self.refreshAgain; self.refreshAgain=NO;
                /* A write can finish during a poll. Never acknowledge it with
                 * the configuration sampled before that write. */
                if(!again) [self push:[self stateWithStatus:s login:login config:config other:other] force:force];
                [s release]; [config release]; [other release];
                if(again) [self refresh:self];
                [self release];
            });
        }
    });
}
- (void)say:(NSString *)message { self.message=message; [self refresh:self]; }
- (void)showForStartup:(BOOL)startup preview:(BOOL)preview
{
    BOOL reopen=self.window && (!self.window.visible || self.startup!=startup || self.preview!=preview);
    self.startup=startup; self.preview=preview; self.accepted=NO; self.lastState=nil; self.message=nil;
    tana_setup_menu();
    if(!self.window) [self build];
    else if(reopen && !self.loaded) [self loadPage:nil];
    else if(reopen) [self.web evaluateJavaScript:@"window.tanaReset&&window.tanaReset()" completionHandler:nil];
    [self refresh:self]; [self.timer invalidate];
    self.timer=[NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [self.window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}

#pragma mark Page bridge

- (void)chooseApp
{
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.allowedContentTypes=@[UTTypeApplicationBundle];
    panel.directoryURL=[NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    panel.prompt=@"Add App";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if(response!=NSModalResponseOK) return;
        NSString *identifier=[NSBundle bundleWithURL:panel.URL].bundleIdentifier;
        if(!identifier.length) { [self say:@"Choose an application with a bundle identifier."]; return; }
        NSData *data=[NSJSONSerialization dataWithJSONObject:@[identifier] options:0 error:NULL];
        NSString *json=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        [self.web evaluateJavaScript:[NSString stringWithFormat:@"preferences.addApp(%@[0])",json] completionHandler:nil];
    }];
}

/* Only resolve icons on request, never on the recurring setup status check. */
- (void)describeApps:(NSArray *)identifiers
{
    if(![identifiers isKindOfClass:NSArray.class]) return;
    NSMutableDictionary *apps=[NSMutableDictionary dictionary];
    for(NSString *identifier in identifiers) {
        if(![identifier isKindOfClass:NSString.class]) continue;
        NSURL *url=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
        if(!url) continue;
        NSString *name=[NSFileManager.defaultManager displayNameAtPath:url.path].stringByDeletingPathExtension;
        NSImage *icon=[NSWorkspace.sharedWorkspace iconForFile:url.path];
        NSRect rect=NSMakeRect(0,0,64,64);
        CGImageRef cg=[icon CGImageForProposedRect:&rect context:nil hints:nil];
        NSBitmapImageRep *rep=cg ? [[[NSBitmapImageRep alloc] initWithCGImage:cg] autorelease] : nil;
        NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        apps[identifier]=@{@"name":name ?: identifier,@"image":[png base64EncodedStringWithOptions:0] ?: @""};
    }
    NSData *data=[NSJSONSerialization dataWithJSONObject:apps options:0 error:NULL];
    NSString *json=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    [self.web evaluateJavaScript:[NSString stringWithFormat:@"preferences.describeApps(%@)",json] completionHandler:nil];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
{
    if(message.webView!=self.web || controller!=self.web.configuration.userContentController ||
       ![message.name isEqual:@"tana"] ||
       !tana_setup_page_matches(self.pageURL,message.frameInfo.request.URL,message.frameInfo.mainFrame)) return;
    NSDictionary *body=[message.body isKindOfClass:NSDictionary.class] ? message.body : nil;
    NSString *action=[body[@"action"] isKindOfClass:NSString.class] ? body[@"action"] : nil; id value=body[@"value"];
    if(!action) return;
    if((([action isEqual:@"recording"] || [action isEqual:@"desktopPreferences"] || [action isEqual:@"login"]) &&
        !tana_dp_bool(value)) ||
       ([action isEqual:@"style"] && ![value isEqual:@"keyboard"] && ![value isEqual:@"trackpad"])) return;
    if([action isEqual:@"ready"]) { self.loaded=YES; self.loadDeadline=0; [self refresh:self]; return; }
    if([action isEqual:@"guide"]) { [self guide]; return; }
    if([action isEqual:@"print"]) { [self print]; return; }
    if([action isEqual:@"close"]) { [self close:nil]; return; }
    if([action isEqual:@"recording"]) { self.recording=[value boolValue]; return; }
    if(self.preview) { [self say:@"Preview only. This button does nothing here."]; return; }
    if(self.busy) return;
    self.message=nil;
    if([action isEqual:@"began"]) [NSUserDefaults.standardUserDefaults setBool:YES forKey:TanaSetupStartedKey];
    else if([action isEqual:@"accessibility"]) [self accessibility];
    else if([action isEqual:@"move"]) [self moveToApplications];
    else if([action isEqual:@"shutDownForRecovery"]) [self powerForRecovery];
    else if([action isEqual:@"enableBootArgs"]) [self enableBootArgs];
    else if([action isEqual:@"restart"]) [self power:@"rrst" resume:YES];
    else if([action isEqual:@"installHelper"]) [self installHelper];
    else if([action isEqual:@"openSpaces"]) [self openSettings:@"x-apple.systempreferences:com.apple.Desktop-Settings.extension"];
    else if([action isEqual:@"logOut"]) [self power:@"rlgo" resume:YES];
    else if([action isEqual:@"quitOther"]) [self quitOtherManager:value];
    else if([action isEqual:@"login"] || [action isEqual:@"style"]) {
        BOOL ok=[action isEqual:@"login"] ? [self setLogin:[value boolValue]] :
            [self applyStyle:[value isEqual:@"keyboard"] path:tana_settings_path()];
        if([body[@"request"] isKindOfClass:NSNumber.class])
            self.choiceResult=@{@"id":body[@"request"],@"action":action,@"ok":@(ok)};
    }
    else if([action isEqual:@"openConfig"]) [self configuration];
    else if([action isEqual:@"openDisplays"]) [self openSettings:@"x-apple.systempreferences:com.apple.Displays-Settings.extension"];
    else if([action isEqual:@"identifyDisplays"]) { tana_identify_screens(); return; }
    else if([action isEqual:@"locatePointer"]) {
        for(NSScreen *s in NSScreen.screens) if([tana_screen_uuid(s) isEqual:value]) {
            CGDirectDisplayID did=[s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            CGRect frame=CGDisplayBounds(did);
            if(CGWarpMouseCursorPosition(CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame)))==kCGErrorSuccess) {
                dispatch_async(dispatch_get_main_queue(),^{ tana_locate_pointer(did); });
                return;
            }
        }
        self.message=@"Unable to reach that display. Check its connection.";
    }
    else if([action isEqual:@"desktopPreferences"]) {
        BOOL apply=[value boolValue];
        BOOL ok=apply ? tana_desktop_preferences_reapply() : tana_desktop_preferences_restore();
        self.message=ok ? (apply ? @"Desktop preferences applied." : @"Previous desktop preferences restored.") : @"Some macOS desktop settings could not be changed.";
    }
    else if([action isEqual:@"chooseApp"]) { [self chooseApp]; return; }
    else if([action isEqual:@"describeApps"]) { [self describeApps:value]; return; }
    else if([action isEqual:@"savePreferences"]) {
        BOOL ok=[self savePreferences:value path:tana_settings_path()];
        self.saveResult=@{@"id":[value isKindOfClass:NSDictionary.class] ? value[@"id"] ?: @0 : @0,@"ok":@(ok)};
    }
    else if([action isEqual:@"start"]) [self startTana];
    [self refresh:self];
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
    NSURL *url=action.request.URL;
    if(webView==self.web && tana_setup_page_matches(self.pageURL,url,action.targetFrame.mainFrame)) {
        decisionHandler(WKNavigationActionPolicyAllow); return;
    }
    decisionHandler(WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    (void)error;
    if(webView==self.web && navigation && navigation==self.pageLoad) [self pageFailed];
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self webView:webView didFailNavigation:navigation withError:error];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
    if(webView!=self.web || self.loadFailure) return;
    BOOL retry=self.loaded;
    self.loaded=self.recording=NO; self.pageURL=nil; self.pageLoad=nil; self.loadDeadline=0;
    if(!self.window.visible) return;
    if(retry) [self loadPage:nil];
    else [self pageFailed];
}

#pragma mark Actions

/* Shows the admin prompt after the page has drawn its waiting state. */
- (void)runAdministrator:(NSArray *)arguments waiting:(NSString *)waiting then:(void (^)(BOOL ok,BOOL cancelled,int status))then
{
    self.busy=YES; [self say:waiting];
    NSMutableArray *quoted=[NSMutableArray arrayWithObject:tana_shell_quote(NSBundle.mainBundle.executablePath)];
    for(NSString *argument in arguments) [quoted addObject:tana_shell_quote(argument)];
    NSString *command=[quoted componentsJoinedByString:@" "];
    NSString *escaped=[[command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    void (^done)(BOOL,BOOL,int)=[[then copy] autorelease];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.15*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        NSAppleScript *script=[[[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges",escaped]] autorelease];
        NSDictionary *error=nil; BOOL ok=[script executeAndReturnError:&error]!=nil;
        // "do shell script" reports the command's exit status as the error number.
        int status=[error[NSAppleScriptErrorNumber] intValue];
        self.busy=NO; done(ok,status==-128,status);
        [self refresh:self];
    });
}
- (void)accessibility
{
    NSDictionary *options=@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    [self openSettings:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
}
- (void)openSettings:(NSString *)url { [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]]; }
- (void)guide
{
    NSURL *url=[NSBundle.mainBundle URLForResource:@"SETUP" withExtension:@"html"];
    if(url) [[NSWorkspace sharedWorkspace] openURL:url];
    else [self say:@"The full guide is in docs/SETUP.html in the source folder."];
}
- (void)print
{
    NSPrintOperation *operation=[self.web printOperationWithPrintInfo:NSPrintInfo.sharedPrintInfo];
    operation.view.frame=self.web.bounds;
    [operation runOperationModalForWindow:self.window delegate:nil didRunSelector:NULL contextInfo:NULL];
}
static BOOL tana_install_running(NSString *path)
{
    NSString *target=path.stringByResolvingSymlinksInPath;
    for(NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"dev.tana2d.manager"])
        if(!app.terminated && [app.bundleURL.path.stringByResolvingSymlinksInPath isEqual:target]) return YES;
    return NO;
}
- (void)moveToApplications
{
    NSString *source=NSBundle.mainBundle.bundlePath;
    NSString *destination=[NSFileManager.defaultManager isWritableFileAtPath:@"/Applications"] ? @"/Applications/Tana2D.app" :
        [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/Tana2D.app"];
    self.busy=YES;
    [self.window standardWindowButton:NSWindowCloseButton].enabled=NO;
    [self say:@"Copying and verifying Tana2D…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            NSString *problem=nil;
            NSDictionary *plan=tana_install_stage(NSFileManager.defaultManager,source,destination,^BOOL(NSString *stage) {
                return tana_run(@"/usr/bin/codesign",@[@"--verify",@"--deep",@"--strict",@"--all-architectures",stage])==0;
            },^BOOL(NSString *path){ return tana_install_running(path); },&problem);
            dispatch_async(dispatch_get_main_queue(),^{
                if(!plan) { [self.window standardWindowButton:NSWindowCloseButton].enabled=YES; self.busy=NO; [self say:problem]; return; }
                NSWorkspaceOpenConfiguration *configuration=[NSWorkspaceOpenConfiguration configuration];
                configuration.createsNewApplicationInstance=YES;
                [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:destination] configuration:configuration
                    completionHandler:^(NSRunningApplication *app,NSError *openError) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,600*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                        [self.window standardWindowButton:NSWindowCloseButton].enabled=YES;
                        BOOL launched=app && !openError && !app.terminated &&
                            [app.bundleURL.path.stringByResolvingSymlinksInPath isEqual:destination.stringByResolvingSymlinksInPath];
                        if(!launched && tana_install_running(destination)) {
                            self.busy=NO;
                            [self say:[NSString stringWithFormat:@"Could not confirm the new copy. Check %@ before retrying.",destination]];
                            return;
                        }
                        NSString *notice=tana_install_finish(NSFileManager.defaultManager,plan,launched);
                        self.busy=NO;
                        if(notice) [self say:notice];
                        else [NSApp terminate:nil];
                    });
                }];
            });
        }
    });
}
/* Setup reopens after the restart only because the person asked to continue. */
- (void)registerResume
{
    if(SMAppService.mainAppService.status==SMAppServiceStatusEnabled) return;
    if([SMAppService.mainAppService registerAndReturnError:NULL]) [NSUserDefaults.standardUserDefaults setBool:YES forKey:TanaSetupResumeLoginKey];
}
- (void)power:(NSString *)event resume:(BOOL)resume
{
    if(resume) [self registerResume];
    NSAppleScript *script=[[[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:@"tell application \"loginwindow\" to «event aevt%@»",event]] autorelease];
    NSDictionary *error=nil;
    if(![script executeAndReturnError:&error]) {
        NSString *menu=[event isEqual:@"rlgo"] ? @"Log Out" : [event isEqual:@"rsdn"] ? @"Shut Down" : @"Restart";
        [self say:[NSString stringWithFormat:@"Choose Apple menu → %@ (top-left corner) to continue.",menu]];
    }
}
- (void)powerForRecovery
{
#ifdef __arm64__
    [self power:@"rsdn" resume:YES];
#else
    [self power:@"rrst" resume:YES];
#endif
}
- (void)enableBootArgs
{
    [self runAdministrator:@[@"--enable-arm64e-boot-arg"] waiting:@"Waiting for your password…" then:^(BOOL ok,BOOL cancelled,int status) {
        tana_boot_args_invalidate();
        if(ok) return;
        if(cancelled) self.message=@"No changes were made. Try again when you are ready.";
        else if(status==3) self.message=@"macOS refused the startup setting. Make sure the Recovery step finished (System Integrity Protection partly off), then try again.";
        else self.message=@"macOS did not accept the change. Make sure the Recovery step finished, then try again.";
    }];
}
- (void)installHelper
{
    void (^connect)(void)=^{
        self.busy=YES; [self say:@"Connecting the window helper…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            @autoreleasepool { tana_run(@"/usr/bin/sudo",@[@"-n",TanaHelperPath,@"--load-sa"]); }
            BOOL ready=tana_backend_probe();
            if(!ready && tana_helper_orphaned()) {
                dispatch_async(dispatch_get_main_queue(),^{ [self say:@"Restarting Dock to reconnect the window helper…"]; });
                @autoreleasepool { tana_helper_restart_dock(); }
                ready=tana_backend_probe();
            }
            dispatch_async(dispatch_get_main_queue(),^{
                self.busy=NO;
                /* An app update leaves the older helper pinned; the next press replaces it. */
                self.reinstallHelper=!ready;
                self.message=ready ? nil : @"The helper did not connect. Press the button again to reinstall it. If that does not work, restart your Mac. No windows were moved.";
                [self refresh:self];
            });
        });
    };
    if([NSFileManager.defaultManager isExecutableFileAtPath:TanaHelperPath] && !self.reinstallHelper) { connect(); return; }
    NSString *uid=[NSString stringWithFormat:@"%u",getuid()];
    [self runAdministrator:@[@"--install-helper",uid] waiting:@"Waiting for your password…" then:^(BOOL ok,BOOL cancelled,int status) {
        if(ok) { connect(); return; }
        switch(cancelled ? -128 : status) {
        case -128: self.message=@"No changes were made. Try again when you are ready."; break;
        case 2: self.message=@"The helper can only be set up for a standard macOS user account. Sign in to your own account and try again."; break;
        case 3: self.message=@"A system folder for helpers has unexpected permissions, so nothing was installed. See Troubleshooting in the full guide."; break;
        case 4: self.message=@"This copy of Tana2D is missing its window helper. Download Tana2D again, replace this copy, and try again."; break;
        case 5: self.message=@"The helper could not be verified or installed, so nothing was changed. Restart your Mac, then try again."; break;
        default: self.message=@"The helper could not be installed. Try again."; break;
        }
    }];
}
- (void)quitOtherManager:(id)requested
{
    pid_t pid=tana_other_manager();
    if(!tana_manager_matches_request(requested,self.lastState,pid)) {
        self.message=@"The running window manager changed. Check which one is active and try again.";
        return;
    }
    NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if(!app || app.terminated || tana_other_manager()!=pid || ![app terminate]) {
        self.message=@"Quit the other window manager from its menu or the service that started it.";
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(tana_other_manager()==pid) [self say:@"It is still running. Quit it from its own menu, or turn off its Open at Login setting and restart."];
    });
}
- (BOOL)setLogin:(BOOL)enabled
{
    SMAppService *service=SMAppService.mainAppService; NSError *error=nil;
    SMAppServiceStatus status=service.status;
    BOOL registered=status==SMAppServiceStatusEnabled || status==SMAppServiceStatusRequiresApproval;
    BOOL ok=enabled ? (registered || [service registerAndReturnError:&error]) :
        (!registered || [service unregisterAndReturnError:&error]);
    if(!ok) { self.message=error.localizedDescription ?: @"Could not change login startup."; return NO; }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:TanaSetupResumeLoginKey];
    if(enabled && service.status==SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
        self.message=@"Turn on Tana2D in Login Items, then continue. You can also choose Not Now.";
        return NO;
    }
    return YES;
}
- (void)configuration
{
    NSString *path=tana_settings_path();
    NSError *error=nil;
    if (!tana_prepare_configuration(path,&error)) {
        self.message=error.localizedDescription ?: @"Could not open the settings file.";
        return;
    }
    /* Use the editor chosen for JSON files. TextEdit (the fallback for an
     * unknown type) turns straight quotes into curly ones and breaks the file,
     * so when it is the only choice, show the file in Finder instead. */
    NSURL *file=[NSURL fileURLWithPath:path];
    NSURL *editor=[[NSWorkspace sharedWorkspace] URLForApplicationToOpenURL:file];
    if(editor && ![[NSBundle bundleWithURL:editor].bundleIdentifier isEqual:@"com.apple.TextEdit"]) [[NSWorkspace sharedWorkspace] openURL:file];
    else {
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[file]];
        self.message=@"Shown in Finder. Open it in a code editor; TextEdit's smart quotes break the file. Changes apply when you save.";
    }
}
- (BOOL)savePreferences:(id)patch path:(NSString *)path
{
    if (![patch isKindOfClass:NSDictionary.class]) { self.message=@"Invalid settings."; return NO; }
    NSData *data=[NSData dataWithContentsOfFile:path];
    id decoded=data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : (tana_file_absent(path) ? [NSMutableDictionary dictionary] : nil);
    NSString *problem=tana_config_shape_error(decoded);
    if(problem) { self.message=[problem stringByAppendingString:@" Edit the settings file to fix it."]; return NO; }
    NSDictionary *changes=patch[@"settings"], *bindings=patch[@"shortcuts"];
    if (![changes isKindOfClass:NSDictionary.class] || ![bindings isKindOfClass:NSDictionary.class]) { self.message=@"Invalid settings."; return NO; }
    // Compare only the keys being edited. Other edits to the file, including
    // app rules written while this page was open, are merged from disk.
    NSDictionary *originals=[patch[@"originals"] isKindOfClass:NSDictionary.class] ? patch[@"originals"] : nil;
    for(NSString *key in originals) {
        if(![key isKindOfClass:NSString.class]) return NO;
        id current;
        if([key hasPrefix:@"shortcut:"]) current=decoded[@"shortcuts"][[key substringFromIndex:9]];
        else if([key hasPrefix:@"displays."]) {
            NSArray *parts=[key componentsSeparatedByString:@"."];
            NSDictionary *displays=decoded[@"settings"][@"displays"];
            NSString *uuid=parts.count==3 ? tana_display_key(displays,parts[1]) : nil;
            id options=[displays isKindOfClass:NSDictionary.class] && uuid ? displays[uuid] : nil;
            current=[options isKindOfClass:NSDictionary.class] ? options[parts[2]] : nil;
        } else if([key hasPrefix:@"border."]) {
            id border=decoded[@"settings"][@"border"];
            current=[border isKindOfClass:NSDictionary.class] ? border[[key substringFromIndex:7]] : nil;
        } else current=decoded[@"settings"][key];
        if(![(current ?: NSNull.null) isEqual:originals[key]]) {
            self.message=@"A setting you edited changed elsewhere. Revert to load the latest settings.";
            return NO;
        }
    }
    id mode=changes[@"keyboardMode"];
    if(mode) {
        if(![mode isKindOfClass:NSNumber.class] || CFGetTypeID((CFTypeRef)mode)!=CFBooleanGetTypeID()) {
            self.message=@"Invalid keyboard mode."; return NO;
        }
        if([mode boolValue]!=tana_keyboard_mode(decoded))
            decoded=[mode boolValue] ? tana_accessible_configuration(decoded) : tana_trackpad_configuration(decoded);
    }
    NSMutableDictionary *ranges=[NSMutableDictionary dictionaryWithDictionary:tana_display_ranges()];
    [ranges addEntriesFromDictionary:@{@"border.width":@[@.5,@12],@"border.radius":@[@0,@40],@"autoCenterDistance":@[@20,@400],@"motionStrength":@[@0,@1],@"windowLabels":@[@0,@1]}];
    NSArray *flags=@[@"mouseMode",@"invertCommandWheel",@"desktopTerminal",@"autoTerminal",@"maximizeReturn",@"panMomentum",@"autoCenter",@"border.enabled",@"border.travel",@"hud",@"haptics"];
    NSArray *appLists=@[@"pinchApps",@"mouseApps",@"terminalApps",@"appReturnApps"];
    NSMutableDictionary *settings=[[decoded[@"settings"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    for(NSString *key in changes) {
        if([key isEqual:@"keyboardMode"]) continue;
        if(tana_keyboard_manages(decoded,key,NO)) {
            self.message=@"Turn off keyboard mode to change this setting."; return NO;
        }
        id v=changes[key]; BOOL valid=NO;
        if([key hasPrefix:@"displays."]) {
            if(!tana_set_display_option(settings,key,v)) { self.message=@"Check the display settings and try again."; return NO; }
            continue;
        }
        if(ranges[key]) valid=[v isKindOfClass:NSNumber.class] && CFGetTypeID((CFTypeRef)v)!=CFBooleanGetTypeID() && isfinite([v doubleValue]) && [v doubleValue]>=[ranges[key][0] doubleValue] && [v doubleValue]<=[ranges[key][1] doubleValue];
        else if([flags containsObject:key]) valid=[v isKindOfClass:NSNumber.class] && CFGetTypeID((CFTypeRef)v)==CFBooleanGetTypeID();
        else if([key isEqual:@"wheelZoomDirection"]) valid=[@[@"device",@"follow",@"reverse"] containsObject:v];
        else if([key isEqual:@"gestureActivation"]) valid=[@[@"fn",@"unmodified"] containsObject:v];
        else if([key isEqual:@"autofocus"]) valid=[@[@"off",@"pointer-movement",@"after-scroll"] containsObject:v];
        else if([appLists containsObject:key]) {
            valid=[v isKindOfClass:NSArray.class];
            if(valid) for(id app in v) if(![app isKindOfClass:NSString.class] || ![app length] || [app rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound) { valid=NO; break; }
        }
        else if([@[@"border.active",@"border.activeEnd",@"border.inactive"] containsObject:key]) {
            double rgba[4]; valid=[v isKindOfClass:NSString.class] && TanaParseColor(v,rgba);
        }
        if(v==NSNull.null && (ranges[key] || [flags containsObject:key] || [appLists containsObject:key] || [@[@"border.active",@"border.activeEnd",@"border.inactive",@"autofocus",@"gestureActivation",@"wheelZoomDirection"] containsObject:key])) valid=YES;
        if(!valid) { self.message=[NSString stringWithFormat:@"Invalid value for %@. Nothing was saved.",key]; return NO; }
        NSMutableDictionary *dest=settings;
        NSString *field=key;
        if([key hasPrefix:@"border."]) {
            if(settings[@"border"] && ![settings[@"border"] isKindOfClass:NSDictionary.class]) { self.message=@"Fix the border section in the settings file first."; return NO; }
            dest=[[settings[@"border"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
            settings[@"border"]=dest;
            field=[key substringFromIndex:7];
        }
        if(v==NSNull.null) [dest removeObjectForKey:field]; else dest[field]=v;
    }
    NSUInteger modMask=tana_parse_modifiers(settings[@"mod"] ?: @"alt+cmd");
    if (!modMask) modMask=NSEventModifierFlagOption|NSEventModifierFlagCommand;
    NSMutableDictionary *shortcuts=[[decoded[@"shortcuts"] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    for(NSString *key in bindings) {
        id v=bindings[key];
        if(![key isKindOfClass:NSString.class] || !key.length || tana_keyboard_manages(decoded,key,YES)) {
            self.message=@"A shortcut is invalid or controlled by keyboard mode."; return NO;
        }
        if(v==NSNull.null) { [shortcuts removeObjectForKey:key]; continue; }
        TanaShortcutBinding *binding=tana_parse_binding(v,key,modMask);
        if(!binding && ![tana_lower(v) isEqual:@"disabled"]) {
            self.message=@"Check the shortcut and try again."; return NO;
        }
        if(binding.keyCode>=54 && binding.keyCode<=63) {
            self.message=@"Choose a key other than a modifier."; return NO;
        }
        if(binding.keyCode>=123 && binding.keyCode<=126 && (binding.modifiers & NSEventModifierFlagFunction)) {
            self.message=@"macOS also sends Fn with ordinary arrows. Use Control, Option or Command with the arrow instead."; return NO;
        }
        shortcuts[key]=v;
    }
    NSMutableDictionary *effective=[NSMutableDictionary dictionaryWithDictionary:hwm_default_shortcuts()];
    [effective addEntriesFromDictionary:shortcuts];
    for (NSString *key in bindings) {
        TanaShortcutBinding *candidate=tana_parse_binding(effective[key],key,modMask); if (!candidate) continue;
        for (NSString *other in effective) {
            if ([other isEqual:key]) continue;
            TanaShortcutBinding *existing=tana_parse_binding(effective[other],other,modMask);
            if (tana_bindings_overlap(existing,candidate)) { self.message=[NSString stringWithFormat:@"Shortcut %@ conflicts with %@. Nothing was saved.",key,other]; return NO; }
        }
        for (NSString *section in @[@"exec",@"jump"]) {
            NSDictionary *entries=[decoded[section] isKindOfClass:NSDictionary.class] ? decoded[section] : nil;
            for (NSString *text in entries) {
                id target=entries[text];
                if ([section isEqual:@"exec"]) {
                    if (![target isKindOfClass:NSString.class] || ![target length]) continue;
                } else {
                    NSDictionary *details=[target isKindOfClass:NSDictionary.class] ? target : nil;
                    id app=[target isKindOfClass:NSString.class] ? target : details[@"app"];
                    id launch=details[@"launch"];
                    if (![app isKindOfClass:NSString.class] || ![app length] || [app rangeOfString:@"\t"].location!=NSNotFound || (launch && ![launch isKindOfClass:NSString.class])) continue;
                }
                TanaShortcutBinding *existing=tana_parse_binding(text,section,modMask);
                if (tana_bindings_overlap(existing,candidate)) {
                    self.message=[NSString stringWithFormat:@"Shortcut %@ conflicts with %@ binding %@. Nothing was saved.",key,section,text]; return NO;
                }
            }
        }
    }
    decoded[@"settings"]=settings; decoded[@"shortcuts"]=shortcuts;
    NSError *error=nil; NSData *out=[NSJSONSerialization dataWithJSONObject:decoded options:NSJSONWritingPrettyPrinted error:&error];
    if(!out || !tana_private_atomic_write(path,out,&error)) { self.message=error.localizedDescription ?: @"Could not save preferences."; return NO; }
    self.message=@"Settings saved.";
    if(!self.startup && [path isEqual:tana_settings_path()])
        [NSNotificationCenter.defaultCenter postNotificationName:@"TanaSettingsSaved" object:self];
    return YES;
}
- (BOOL)applyStyle:(BOOL)keyboard path:(NSString *)path
{
    NSError *error=nil;
    NSData *data=[NSData dataWithContentsOfFile:path options:0 error:&error];
    id decoded=data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : (tana_file_absent(path) ? [NSMutableDictionary dictionary] : nil);
    NSString *problem=tana_config_shape_error(decoded);
    if(problem) { self.message=[problem stringByAppendingString:@" Edit the settings file to fix it."]; return NO; }
    decoded=keyboard ? tana_accessible_configuration(decoded) : tana_trackpad_configuration(decoded);
    error=nil; NSData *output=[NSJSONSerialization dataWithJSONObject:decoded options:NSJSONWritingPrettyPrinted error:&error];
    if(!output || !tana_private_atomic_write(path,output,&error)) { self.message=error.localizedDescription ?: @"Could not save preferences."; return NO; }
    if(!self.startup && [path isEqual:tana_settings_path()]) [NSNotificationCenter.defaultCenter postNotificationName:@"TanaSettingsSaved" object:self];
    return YES;
}
- (void)startTana
{
    if(self.startup && !tana_setup_can_start(tana_setup_status())) { self.message=@"Something changed. Tana2D needs one more step first."; return; }
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:TanaSetupCompletedKey];
    self.accepted=YES; [self close:nil];
}
- (void)close:(id)sender
{
    (void)sender;
    /* Setup registers itself as a login item only to come back after a
     * restart. Once it is closed without anyone choosing Open at Login,
     * take that registration back. */
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if(!self.preview && [defaults boolForKey:TanaSetupResumeLoginKey] && tana_setup_can_start(tana_setup_status())) {
        [SMAppService.mainAppService unregisterAndReturnError:NULL];
        [defaults removeObjectForKey:TanaSetupResumeLoginKey];
    }
    self.recording=NO;
    [self.timer invalidate]; self.timer=nil; [self.window orderOut:nil];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    if(self.startup) { [NSApp stop:nil]; [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO]; }
}
- (BOOL)windowShouldClose:(NSWindow *)sender
{
    (void)sender;
    if(self.startup || !self.loaded) [self close:nil];
    else [self.web evaluateJavaScript:@"window.tanaRequestClose()" completionHandler:^(id result,NSError *error) {
        (void)result; if(error) [self close:nil];
    }];
    return NO;
}
@end

static BOOL tana_prepare_startup(BOOL force,BOOL preview)
{
    [NSApplication sharedApplication];
    if(!force && AXIsProcessTrusted() && [[NSFileManager defaultManager] isExecutableFileAtPath:TanaHelperPath]) {
        // Login Items can launch before the desktop is unlocked. Keep the app
        // responsive and wait before touching the Dock or presenting setup.
        tana_startup_wait_for_unlock(^BOOL { return tana_session_unlocked(); },^{
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
        });
        if(tana_session_unlocked() && tana_security_ready()) {
            for(int attempt=0;attempt<2 && !tana_backend_ready();attempt++) {
                tana_run(@"/usr/bin/sudo",@[@"-n",TanaHelperPath,@"--load-sa"]);
                if(!tana_backend_ready()) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
            }
            if(!tana_backend_ready() && tana_helper_orphaned()) tana_helper_restart_dock();
        }
    }
    NSDictionary *status=tana_setup_status();
    if(!force && tana_setup_can_start(status)) {
        NSLog(@"Tana2D startup: requirements ready; starting window manager");
        return YES;
    }
    NSLog(@"Tana2D startup: opening setup (requested=%d, status=%@)",force,status);
    [[TanaSetup shared] showForStartup:YES preview:preview]; [NSApp run];
    return [TanaSetup shared].accepted;
}
