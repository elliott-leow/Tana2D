#include <Foundation/Foundation.h>

#include <mach-o/getsect.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/vm_map.h>
#include <mach/vm_page_size.h>
#include <objc/message.h>
#include <objc/runtime.h>

#include <CoreGraphics/CoreGraphics.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <sys/un.h>
#include <unistd.h>
#include <netdb.h>
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <time.h>

#include <poll.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#include "common.h"
#include "../misc/plane_transform.h"
#include "../misc/input_shape.h"

#ifdef __x86_64__
#include "x64_payload.m"
#elif __arm64__
#include "arm64_payload.m"
#include <ptrauth.h>
#endif

#define HASHTABLE_IMPLEMENTATION
#include "../misc/hashtable.h"
#undef HASHTABLE_IMPLEMENTATION

#define page_align(addr) (vm_address_t)((uintptr_t)(addr) & (~(vm_page_size - 1)))
#define unpack(v) memcpy(&v, message, sizeof(v)); message += sizeof(v)
#define lerp(a, t, b) (((1.0-t)*a) + (t*b))

extern int SLSMainConnectionID(void);
extern CGError SLSGetConnectionPSN(int cid, ProcessSerialNumber *psn);
extern CGError SLSGetWindowAlpha(int cid, uint32_t wid, float *alpha);
extern CGError SLSSetWindowAlpha(int cid, uint32_t wid, float alpha);
extern OSStatus SLSMoveWindowWithGroup(int cid, uint32_t wid, CGPoint *point);
extern CGError SLSReassociateWindowsSpacesByGeometry(int cid, CFArrayRef window_list);
extern CGError SLSGetWindowOwner(int cid, uint32_t wid, int *window_cid);
extern CGError SLSCopySpecifiedWindowShape(int cid, uint32_t wid, int shape_type, CFTypeRef *region);
extern CGError CGSNewRegionWithRect(CGRect *rect, CFTypeRef *region);
extern bool CGRegionEqualToRegion(CFTypeRef left, CFTypeRef right);
extern CGError SLSSetWindowTags(int cid, uint32_t wid, uint64_t *tags, size_t tag_size);
extern CGError SLSClearWindowTags(int cid, uint32_t wid, uint64_t *tags, size_t tag_size);
extern CGError SLSGetWindowBounds(int cid, uint32_t wid, CGRect *frame);
extern CGError SLSGetWindowTransform(int cid, uint32_t wid, CGAffineTransform *t);
extern CGError SLSSetWindowTransform(int cid, uint32_t wid, CGAffineTransform t);
extern CGError SLSOrderWindow(int cid, uint32_t wid, int order, uint32_t rel_wid);
extern void SLSManagedDisplaySetCurrentSpace(int cid, CFStringRef display_ref, uint64_t sid);
extern uint64_t SLSManagedDisplayGetCurrentSpace(int cid, CFStringRef display_ref);
extern CFStringRef SLSCopyManagedDisplayForSpace(int cid, uint64_t sid);
extern void SLSMoveWindowsToManagedSpace(int cid, CFArrayRef window_list, uint64_t sid);
extern void SLSShowSpaces(int cid, CFArrayRef space_list);
extern void SLSHideSpaces(int cid, CFArrayRef space_list);
extern CFTypeRef SLSTransactionCreate(int cid);
extern void SLSTransactionCommit(CFTypeRef transaction, int synchronous);
extern void SLSTransactionSetWindowLockedBounds(CFTypeRef,uint32_t,CGRect);
extern void SLSTransactionMoveWindowWithGroup(CFTypeRef transaction, uint32_t wid, CGPoint point);
extern CFTypeRef SLSWindowQueryWindows(int cid, CFArrayRef windows, int count);
extern CFTypeRef SLSWindowQueryResultCopyWindows(CFTypeRef query);
extern bool SLSWindowIteratorAdvance(CFTypeRef iterator);
extern uint32_t SLSWindowIteratorGetWindowID(CFTypeRef iterator);
extern CGRect SLSWindowIteratorGetBounds(CFTypeRef iterator);
extern void SLSTransactionClearWindowLockedBounds(CFTypeRef,uint32_t);
extern void SLSTransactionSetWindowTransform(CFTypeRef transaction, uint32_t wid, int unknown, int unknown2, CGAffineTransform transform);
extern void SLSTransactionSetWindowEventShape(CFTypeRef transaction, uint32_t wid, CFTypeRef region);
extern CGError SLSTransactionOrderWindowGroup(CFTypeRef transaction, uint32_t wid, int order, uint32_t rel_wid);
extern CGError SLSTransactionSetWindowSystemAlpha(CFTypeRef transaction, uint32_t wid, float alpha);
extern CGError SLSTransactionSetWindowAlpha(CFTypeRef transaction, uint32_t wid, float alpha);
/* tags is two 32-bit words; clear removes the given bits instead of adding them. */
extern void SLSTransactionSetWindowTags(CFTypeRef transaction, uint32_t wid, uint32_t *tags, int tag_size, bool clear);
extern CGError SLSSetWindowSubLevel(int cid, uint32_t wid, int level);

struct window_fade_context
{
    uint32_t wid;
    float alpha;
    float duration;
    uint64_t generation;
    bool cancelled;
};

pthread_mutex_t window_fade_lock;
struct table window_fade_table;

static id dock_spaces;
static id dp_desktop_picture_manager;
static uint64_t add_space_fp;
static uint64_t remove_space_fp;
static uint64_t move_space_fp;
static uint64_t set_front_window_fp;
static uint64_t animation_time_addr;
static bool macOSSequoia;

static pthread_t daemon_thread;
static int daemon_sockfd;

#include "input_shape_service.h"

static void dump_class_info(Class c)
{
    const char *name = class_getName(c);
    unsigned int count = 0;

    Ivar *ivar_list = class_copyIvarList(c, &count);
    for (int i = 0; i < count; i++) {
        Ivar ivar = ivar_list[i];
        const char *ivar_name = ivar_getName(ivar);
        NSLog(@"%s ivar: %s", name, ivar_name);
    }
    if (ivar_list) free(ivar_list);

    objc_property_t *property_list = class_copyPropertyList(c, &count);
    for (int i = 0; i < count; i++) {
        objc_property_t property = property_list[i];
        const char *prop_name = property_getName(property);
        NSLog(@"%s property: %s", name, prop_name);
    }
    if (property_list) free(property_list);

    Method *method_list = class_copyMethodList(c, &count);
    for (int i = 0; i < count; i++) {
        Method method = method_list[i];
        const char *method_name = sel_getName(method_getName(method));
        NSLog(@"%s method: %s", name, method_name);
    }
    if (method_list) free(method_list);
}

static Class dump_class_info_by_name(const char *name)
{
    Class c = objc_getClass(name);
    if (c != nil) {
        dump_class_info(c);
    }
    return c;
}

static uint64_t static_base_address(void)
{
    const struct segment_command_64 *command = getsegbyname("__TEXT");
    uint64_t addr = command->vmaddr;
    return addr;
}

static uint64_t image_slide(void)
{
    char path[1024];
    uint32_t size = sizeof(path);

    if (_NSGetExecutablePath(path, &size) != 0) {
        return -1;
    }

    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if (strcmp(_dyld_get_image_name(i), path) == 0) {
            return _dyld_get_image_vmaddr_slide(i);
        }
    }

    return 0;
}

static uint64_t hex_find_seq(uint64_t baddr, const char *c_pattern)
{
    if (!baddr || !c_pattern) return 0;

    uint64_t addr = baddr;
    uint64_t pattern_length = (strlen(c_pattern) + 1) / 3;
    char buffer_a[pattern_length];
    char buffer_b[pattern_length];
    memset(buffer_a, 0, sizeof(buffer_a));
    memset(buffer_b, 0, sizeof(buffer_b));

    char *pattern = (char *) c_pattern + 1;
    for (int i = 0; i < pattern_length; ++i) {
        char c = pattern[-1];
        if (c == '?') {
            buffer_b[i] = 1;
        } else {
            int temp = c <= '9' ? 0 : 9;
            temp = (temp + c) << 0x4;
            c = pattern[0];
            int temp2 = c <= '9' ? 0xd0 : 0xc9;
            buffer_a[i] = temp2 + c + temp;
        }
        pattern += 3;
    }

loop:
    for (int counter = 0; counter < pattern_length; ++counter) {
        if ((buffer_b[counter] == 0) && (((char *)addr)[counter] != buffer_a[counter])) {
            addr = (uint64_t)((char *)addr + 1);
            if (addr - baddr < 0x1286a0) {
                goto loop;
            } else {
                return 0;
            }
        }
    }

    return addr;
}

#if __arm64__
uint64_t decode_adrp_add(uint64_t addr, uint64_t offset)
{
    uint32_t adrp_instr = *(uint32_t *) addr;

    uint32_t immlo = (0x60000000 & adrp_instr) >> 29;
    uint32_t immhi = (0xffffe0 & adrp_instr) >> 3;

    int32_t value = (immhi | immlo) << 12;
    int64_t value_64 = value;

    uint32_t add_instr = *(uint32_t *) (addr + 4);
    uint64_t imm12 = (add_instr & 0x3ffc00) >> 10;

    if (add_instr & 0xc00000) {
        imm12 <<= 12;
    }

    return (offset & 0xfffffffffffff000) + value_64 + imm12;
}
#endif

static bool verify_os_version(NSOperatingSystemVersion os_version)
{
    NSLog(@"[tana2d-helper] checking for macOS %ld.%ld.%ld compatibility!", os_version.majorVersion, os_version.minorVersion, os_version.patchVersion);

#ifdef __x86_64__
    if (os_version.majorVersion == 11) {
        return true; // Big Sur 11.0
    } else if (os_version.majorVersion == 12) {
        return true; // Monterey 12.0
    } else if (os_version.majorVersion == 13) {
        return true; // Ventura 13.0
    } else if (os_version.majorVersion == 14) {
        return true; // Sonoma 14.0
    } else if (os_version.majorVersion == 15) {
        macOSSequoia = true;
        return true; // Sequoia 15.0
    } else if (os_version.majorVersion == 26) {

        NSLog(@"[tana2d-helper] Detected Tahoe Preview... flagging 'macOSSequoia=true.'");
        macOSSequoia = true;
        return true; // Tahoe preview
    }

    NSLog(@"[tana2d-helper] spaces functionality is only supported on macOS Big Sur 11.0.0+, Monterey 12.0.0+, Ventura 13.0.0+, Sonoma 14.0.0+, and Sequoia 15.0");
#elif __arm64__
    if (os_version.majorVersion == 12) {
        return true; // Monterey 12.0
    } else if (os_version.majorVersion == 13) {
        return true; // Ventura 13.0
    } else if (os_version.majorVersion == 14) {
        return true; // Sonoma 14.0
    } else if (os_version.majorVersion == 15) {
        macOSSequoia = true;
        return true; // Sequoia 15.0
    } else if (os_version.majorVersion == 26) {

        NSLog(@"[tana2d-helper] Detected Tahoe Preview... flagging 'macOSSequoia=true.'");
        macOSSequoia = true;
        return true; // Tahoe preview
    }

    NSLog(@"[tana2d-helper] spaces functionality is only supported on macOS Monterey 12.0.0+, and Ventura 13.0.0+, Sonoma 14.0.0+, and Sequoia 15.0");
#endif

    return false;
}

static void init_instances()
{
    NSOperatingSystemVersion os_version = [[NSProcessInfo processInfo] operatingSystemVersion];
    if (!verify_os_version(os_version)) return;

    uint64_t baseaddr = static_base_address() + image_slide();

    uint64_t dock_spaces_addr = hex_find_seq(baseaddr + get_dock_spaces_offset(os_version), get_dock_spaces_pattern(os_version));
    if (dock_spaces_addr == 0) {
        dock_spaces = nil;
        NSLog(@"[tana2d-helper] could not locate pointer to dock.spaces! spaces functionality will not work!");
    } else {
#ifdef __x86_64__
        uint32_t dock_spaces_offset = *(int32_t *)dock_spaces_addr;
        NSLog(@"[tana2d-helper] (0x%llx) dock.spaces found at address 0x%llX (0x%llx)", baseaddr, dock_spaces_addr, dock_spaces_addr - baseaddr);
        dock_spaces = [(*(id *)(dock_spaces_addr + dock_spaces_offset + 0x4)) retain];
#elif __arm64__
        uint64_t dock_spaces_offset = decode_adrp_add(dock_spaces_addr, dock_spaces_addr - baseaddr);
        NSLog(@"[tana2d-helper] (0x%llx) dock.spaces found at address 0x%llX (0x%llx)", baseaddr, dock_spaces_offset, dock_spaces_offset - baseaddr);
        dock_spaces = [(*(id *)(baseaddr + dock_spaces_offset)) retain];
#endif
    }

    uint64_t dppm_addr = hex_find_seq(baseaddr + get_dppm_offset(os_version), get_dppm_pattern(os_version));
    if (dppm_addr == 0) {
        dp_desktop_picture_manager = nil;
        NSLog(@"[tana2d-helper] could not locate pointer to dppm! moving spaces will not work!");
    } else {
#ifdef __x86_64__
        uint32_t dppm_offset = *(int32_t *)dppm_addr;
        NSLog(@"[tana2d-helper] (0x%llx) dppm found at address 0x%llX (0x%llx)", baseaddr, dppm_addr, dppm_addr - baseaddr);
        dp_desktop_picture_manager = [(*(id *)(dppm_addr + dppm_offset + 0x4)) retain];
#elif __arm64__
        uint64_t dppm_offset = decode_adrp_add(dppm_addr, dppm_addr - baseaddr);
        NSLog(@"[tana2d-helper] (0x%llx) dppm found at address 0x%llX (0x%llx)", baseaddr, dppm_offset, dppm_offset - baseaddr);
        dp_desktop_picture_manager = [(*(id *)(baseaddr + dppm_offset)) retain];
#endif

        //
        // @hack
        //
        // NOTE(asmvik): For whatever reason, in Sonoma, DPDesktopPictureManager is initialized and swapped
        // to an alternate storage location instead of where it used to be stored in previous macOS versions..
        //
        // This alternate storage location resides 8-bytes before the usual location, so we simply do
        // the subtract to arrive at the correct location in cases where the usual location is null.
        //

#ifdef __x86_64__
        if (dp_desktop_picture_manager == nil) {
            dp_desktop_picture_manager = [(*(id *)(dppm_addr + dppm_offset + 0x4 - 0x8)) retain];
        }
#elif __arm64__
        if (dp_desktop_picture_manager == nil) {
            dp_desktop_picture_manager = [(*(id *)(baseaddr + dppm_offset - 0x8)) retain];
        }
#endif
    }

    uint64_t add_space_addr = hex_find_seq(baseaddr + get_add_space_offset(os_version), get_add_space_pattern(os_version));
    if (add_space_addr == 0x0) {
        NSLog(@"[tana2d-helper] failed to get pointer to addSpace function..");
        add_space_fp = 0;
    } else {
        NSLog(@"[tana2d-helper] (0x%llx) addSpace found at address 0x%llX (0x%llx)", baseaddr, add_space_addr, add_space_addr - baseaddr);
#ifdef __x86_64__
        add_space_fp = add_space_addr;
#elif __arm64__
        add_space_fp = (uint64_t) ptrauth_sign_unauthenticated((void *) add_space_addr, ptrauth_key_asia, 0);
#endif
    }

    uint64_t remove_space_addr = hex_find_seq(baseaddr + get_remove_space_offset(os_version), get_remove_space_pattern(os_version));
    if (remove_space_addr == 0x0) {
        NSLog(@"[tana2d-helper] failed to get pointer to removeSpace function..");
        remove_space_fp = 0;
    } else {
        NSLog(@"[tana2d-helper] (0x%llx) removeSpace found at address 0x%llX (0x%llx)", baseaddr, remove_space_addr, remove_space_addr - baseaddr);
#ifdef __x86_64__
        remove_space_fp = remove_space_addr;
#elif __arm64__
        remove_space_fp = (uint64_t) ptrauth_sign_unauthenticated((void *) remove_space_addr, ptrauth_key_asia, 0);
#endif
    }

    uint64_t move_space_addr = hex_find_seq(baseaddr + get_move_space_offset(os_version), get_move_space_pattern(os_version));
    if (move_space_addr == 0x0) {
        NSLog(@"[tana2d-helper] failed to get pointer to moveSpace function..");
        move_space_fp = 0;
    } else {
        NSLog(@"[tana2d-helper] (0x%llx) moveSpace found at address 0x%llX (0x%llx)", baseaddr, move_space_addr, move_space_addr - baseaddr);
#ifdef __x86_64__
        move_space_fp = move_space_addr;
#elif __arm64__
        move_space_fp = (uint64_t) ptrauth_sign_unauthenticated((void *) move_space_addr, ptrauth_key_asia, 0);
#endif
    }

    uint64_t set_front_window_addr = hex_find_seq(baseaddr + get_set_front_window_offset(os_version), get_set_front_window_pattern(os_version));
    if (set_front_window_addr == 0x0) {
        NSLog(@"[tana2d-helper] failed to get pointer to setFrontWindow function..");
        set_front_window_fp = 0;
    } else {
        NSLog(@"[tana2d-helper] (0x%llx) setFrontWindow found at address 0x%llX (0x%llx)", baseaddr, set_front_window_addr, set_front_window_addr - baseaddr);
#ifdef __x86_64__
        set_front_window_fp = set_front_window_addr;
#elif __arm64__
        set_front_window_fp = (uint64_t) ptrauth_sign_unauthenticated((void *) set_front_window_addr, ptrauth_key_asia, 0);
#endif
    }

    animation_time_addr = hex_find_seq(baseaddr + get_fix_animation_offset(os_version), get_fix_animation_pattern(os_version));
    if (animation_time_addr == 0x0) {
        NSLog(@"[tana2d-helper] failed to get pointer to animation-time..");
    } else {
        NSLog(@"[tana2d-helper] (0x%llx) animation_time_addr found at address 0x%llX (0x%llx)", baseaddr, animation_time_addr, animation_time_addr - baseaddr);
        //
        // LOCAL PATCH: upstream zeroes Dock's space-transition animation time here.
        // That instruction governs *every* space switch, so it also removes the slide
        // for native ones (cmd+tab, Dock clicks, the numeric mission-control hotkeys);
        // upstream declined to make it optional (yabai issue #1501). The address lookup
        // above is deliberately kept so OSAX_ATTRIB_ANIM_TIME is still reported and the
        // all-attributes check in sa.m still passes -- only the write is skipped.
        //
        NSLog(@"[tana2d-helper] animation-time patch SKIPPED (local build: native Space animations preserved)");
    }
}

static inline id get_ivar_value(id instance, const char *name)
{
    id result = nil;
    object_getInstanceVariable(instance, name, (void **) &result);
    return result;
}

static inline void set_ivar_value(id instance, const char *name, id value)
{
    object_setInstanceVariable(instance, name, value);
}

static inline uint64_t get_space_id(id space)
{
    return ((uint64_t (*)(id, SEL)) objc_msgSend)(space, @selector(spid));
}

static inline id space_for_display_with_id(CFStringRef display_uuid, uint64_t space_id)
{
    NSArray *spaces_for_display = ((NSArray *(*)(id, SEL, CFStringRef)) objc_msgSend)(dock_spaces, @selector(spacesForDisplay:), display_uuid);
    for (id space in spaces_for_display) {
        if (space_id == get_space_id(space)) {
            return space;
        }
    }
    return nil;
}

static inline id display_space_for_display_uuid(CFStringRef display_uuid)
{
    id result = nil;

    NSArray *display_spaces = get_ivar_value(dock_spaces, "_displaySpaces");
    if (display_spaces != nil) {
        for (id display_space in display_spaces) {
            id display_source_space = get_ivar_value(display_space, "_currentSpace");
            uint64_t sid = get_space_id(display_source_space);
            CFStringRef uuid = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), sid);
            bool match = CFEqual(uuid, display_uuid);
            CFRelease(uuid);
            if (match) {
                result = display_space;
                break;
            }
        }
    }

    return result;
}

static inline id display_space_for_space_with_id(uint64_t space_id)
{
    NSArray *display_spaces = get_ivar_value(dock_spaces, "_displaySpaces");
    if (display_spaces != nil) {
        for (id display_space in display_spaces) {
            id display_source_space = get_ivar_value(display_space, "_currentSpace");
            if (get_space_id(display_source_space) == space_id) {
                return display_space;
            }
        }
    }
    return nil;
}

static void do_space_move(char *message)
{
    if (dock_spaces == nil || dp_desktop_picture_manager == nil || move_space_fp == 0) return;

    uint64_t source_space_id, dest_space_id, source_prev_space_id;
    unpack(source_space_id);
    unpack(dest_space_id);
    unpack(source_prev_space_id);

    bool focus_dest_space;
    unpack(focus_dest_space);

    CFStringRef source_display_uuid = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), source_space_id);
    id source_space = space_for_display_with_id(source_display_uuid, source_space_id);
    id source_display_space = display_space_for_display_uuid(source_display_uuid);

    CFStringRef dest_display_uuid = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), dest_space_id);
    id dest_space = space_for_display_with_id(dest_display_uuid, dest_space_id);
    unsigned dest_display_id = ((unsigned (*)(id, SEL, id)) objc_msgSend)(dock_spaces, @selector(displayIDForSpace:), dest_space);
    id dest_display_space = display_space_for_display_uuid(dest_display_uuid);

    if (source_prev_space_id) {
        NSArray *ns_source_space = @[ @(source_space_id) ];
        NSArray *ns_dest_space = @[ @(source_prev_space_id) ];
        id new_source_space = space_for_display_with_id(source_display_uuid, source_prev_space_id);
        SLSShowSpaces(SLSMainConnectionID(), (__bridge CFArrayRef) ns_dest_space);
        SLSHideSpaces(SLSMainConnectionID(), (__bridge CFArrayRef) ns_source_space);
        SLSManagedDisplaySetCurrentSpace(SLSMainConnectionID(), source_display_uuid, source_prev_space_id);
        set_ivar_value(source_display_space, "_currentSpace", [new_source_space retain]);
        [ns_dest_space release];
        [ns_source_space release];
    }

    asm__call_move_space(source_space, dest_space, dest_display_uuid, dock_spaces, move_space_fp);

    dispatch_sync(dispatch_get_main_queue(), ^{
        ((void (*)(id, SEL, id, unsigned, CFStringRef)) objc_msgSend)(dp_desktop_picture_manager, @selector(moveSpace:toDisplay:displayUUID:), source_space, dest_display_id, dest_display_uuid);
    });

    if (focus_dest_space) {
        uint64_t new_source_space_id = SLSManagedDisplayGetCurrentSpace(SLSMainConnectionID(), source_display_uuid);
        id new_source_space = space_for_display_with_id(source_display_uuid, new_source_space_id);
        set_ivar_value(source_display_space, "_currentSpace", [new_source_space retain]);

        NSArray *ns_dest_monitor_space = @[ @(dest_space_id) ];
        SLSHideSpaces(SLSMainConnectionID(), (__bridge CFArrayRef) ns_dest_monitor_space);
        SLSManagedDisplaySetCurrentSpace(SLSMainConnectionID(), dest_display_uuid, source_space_id);
        set_ivar_value(dest_display_space, "_currentSpace", [source_space retain]);
        [ns_dest_monitor_space release];
    }

    CFRelease(source_display_uuid);
    CFRelease(dest_display_uuid);
}

typedef void (*remove_space_call)(id space, id display_space, id dock_spaces, uint64_t space_id1, uint64_t space_id2);
static void do_space_destroy(char *message)
{
    if (dock_spaces == nil || remove_space_fp == 0) return;

    uint64_t space_id;
    unpack(space_id);

    CFStringRef display_uuid = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), space_id);
    uint64_t active_space_id = SLSManagedDisplayGetCurrentSpace(SLSMainConnectionID(), display_uuid);

    id space = space_for_display_with_id(display_uuid, space_id);
    id display_space = display_space_for_display_uuid(display_uuid);

    dispatch_sync(dispatch_get_main_queue(), ^{
        ((remove_space_call) remove_space_fp)(space, display_space, dock_spaces, space_id, space_id);
    });

    if (active_space_id == space_id) {
        uint64_t dest_space_id = SLSManagedDisplayGetCurrentSpace(SLSMainConnectionID(), display_uuid);
        id dest_space = space_for_display_with_id(display_uuid, dest_space_id);
        set_ivar_value(display_space, "_currentSpace", [dest_space retain]);
    }

    CFRelease(display_uuid);
}

static void do_space_create(char *message)
{
    if (dock_spaces == nil || add_space_fp == 0) return;

    uint64_t space_id;
    unpack(space_id);

    CFStringRef __block display_uuid = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), space_id);
    dispatch_sync(dispatch_get_main_queue(), ^{
        id new_space = macOSSequoia
                     ? [[objc_getClass("ManagedSpace") alloc] init]
                     : [[objc_getClass("Dock.ManagedSpace") alloc] init];
        id display_space = display_space_for_display_uuid(display_uuid);
        asm__call_add_space(new_space, display_space, add_space_fp);
        CFRelease(display_uuid);
    });
}

static void do_space_focus(char *message)
{
    if (dock_spaces == nil) return;

    uint64_t dest_space_id;
    unpack(dest_space_id);

    if (dest_space_id) {
        CFStringRef dest_display = SLSCopyManagedDisplayForSpace(SLSMainConnectionID(), dest_space_id);
        id source_space = macOSSequoia
                        ? ((id (*)(id, SEL, CFStringRef)) objc_msgSend)(dock_spaces, @selector(currentSpaceForDisplayUUID:), dest_display)
                        : ((id (*)(id, SEL, CFStringRef)) objc_msgSend)(dock_spaces, @selector(currentSpaceforDisplayUUID:), dest_display);
        uint64_t source_space_id = get_space_id(source_space);

        if (source_space_id != dest_space_id) {
            id dest_space = space_for_display_with_id(dest_display, dest_space_id);
            if (dest_space != nil) {
                id display_space = display_space_for_space_with_id(source_space_id);
                if (display_space != nil) {
                    NSArray *ns_source_space = @[ @(source_space_id) ];
                    NSArray *ns_dest_space = @[ @(dest_space_id) ];
                    SLSShowSpaces(SLSMainConnectionID(), (__bridge CFArrayRef) ns_dest_space);
                    SLSHideSpaces(SLSMainConnectionID(), (__bridge CFArrayRef) ns_source_space);
                    SLSManagedDisplaySetCurrentSpace(SLSMainConnectionID(), dest_display, dest_space_id);
                    set_ivar_value(display_space, "_currentSpace", [dest_space retain]);
                    [ns_dest_space release];
                    [ns_source_space release];
                }
            }
        }

        CFRelease(dest_display);
    }
}

static void do_window_scale(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;

    CGRect frame = {};
    SLSGetWindowBounds(SLSMainConnectionID(), wid, &frame);
    CGAffineTransform original_transform = CGAffineTransformMakeTranslation(-frame.origin.x, -frame.origin.y);

    CGAffineTransform current_transform;
    SLSGetWindowTransform(SLSMainConnectionID(), wid, &current_transform);

    if (CGAffineTransformEqualToTransform(current_transform, original_transform)) {
        float dx, dy, dw, dh;
        unpack(dx);
        unpack(dy);
        unpack(dw);
        unpack(dh);

        int target_width  = dw / 4;
        int target_height = target_width / (frame.size.width/frame.size.height);

        float x_scale = frame.size.width/target_width;
        float y_scale = frame.size.height/target_height;

        CGFloat transformed_x = -(dx+dw) + (frame.size.width * (1/x_scale));
        CGFloat transformed_y = -dy;

        CGAffineTransform scale = CGAffineTransformConcat(CGAffineTransformIdentity, CGAffineTransformMakeScale(x_scale, y_scale));
        CGAffineTransform transform = CGAffineTransformTranslate(scale, transformed_x, transformed_y);
        SLSSetWindowTransform(SLSMainConnectionID(), wid, transform);
    } else {
        SLSSetWindowTransform(SLSMainConnectionID(), wid, original_transform);
    }
}

/* One packet is one compositor transaction. A transform record never moves
 * the app's native frame, so AppKit's offscreen clamping cannot fight camera
 * pan. A native record moves the frame itself, in the same transaction: the
 * window is then really where it is drawn, for its backdrop blur, its child
 * windows and hit testing alike. */
static bool do_window_plane_transform(const unsigned char *message, size_t length)
{
    HwmPlaneTransform transforms[SA_PLANE_TRANSFORM_MAX_RECORDS];
    uint16_t count = 0;
    if (!hwm_plane_transform_packet_decode(message, length, transforms, SA_PLANE_TRANSFORM_MAX_RECORDS, &count)) return false;
    CGRect native[SA_PLANE_TRANSFORM_MAX_RECORDS];
    CGRect displayed[SA_PLANE_TRANSFORM_MAX_RECORDS];
    bool reset[SA_PLANE_TRANSFORM_MAX_RECORDS];
    bool present[SA_PLANE_TRANSFORM_MAX_RECORDS];
    int cid = SLSMainConnectionID();
    /* Validate this packet before enqueuing any mutation. The manager decides
     * whether native input is observed or needs a presentation update. A
     * window that closed after the frame was built is skipped: it must not
     * cost every other window its frame, nor read as a lost helper. */
    /* Every window's native bounds in one WindowServer query. A request per
     * record was a synchronous round trip for each moving window on every
     * frame: twelve windows at 60 Hz asked WindowServer 720 times a second.
     * Only a scaled record needs the native size. A frame of native moves
     * and alphas (a pan at 100%) skips the query altogether: WindowServer
     * ignores a transaction entry for a window that has closed, so nothing
     * is lost by not checking which records still name a live window. */
    bool need_bounds = false;
    for (uint16_t index = 0; index < count; ++index) {
        present[index] = hwm_plane_transform_native(transforms[index]) || hwm_plane_transform_alpha(transforms[index]) ||
                         hwm_plane_transform_document(transforms[index]);
        if (!present[index]) need_bounds = true;
    }
    if (need_bounds) {
        CFNumberRef numbers[SA_PLANE_TRANSFORM_MAX_RECORDS];
        for (uint16_t index = 0; index < count; ++index) {
            uint32_t wid = hwm_plane_transform_wid(transforms[index]);
            numbers[index] = CFNumberCreate(NULL, kCFNumberSInt32Type, &wid);
        }
        CFArrayRef list = CFArrayCreate(NULL, (const void **) numbers, count, &kCFTypeArrayCallBacks);
        for (uint16_t index = 0; index < count; ++index) CFRelease(numbers[index]);
        CFTypeRef query = list ? SLSWindowQueryWindows(cid, list, count) : NULL;
        CFTypeRef iterator = query ? SLSWindowQueryResultCopyWindows(query) : NULL;
        while (iterator && SLSWindowIteratorAdvance(iterator)) {
            uint32_t wid = SLSWindowIteratorGetWindowID(iterator);
            CGRect bounds = SLSWindowIteratorGetBounds(iterator);
            // A window can appear in several records (alpha and a move); fill each.
            for (uint16_t index = 0; index < count; ++index)
                if (!present[index] && hwm_plane_transform_wid(transforms[index]) == wid) { native[index] = bounds; present[index] = true; }
        }
        if (iterator) CFRelease(iterator);
        if (query) CFRelease(query);
        if (list) CFRelease(list);
    }
    for (uint16_t index = 0; index < count; ++index) {
        if (present[index] && !hwm_plane_transform_native(transforms[index]) && !hwm_plane_transform_alpha(transforms[index]) &&
            !hwm_plane_transform_document(transforms[index]) &&
            !hwm_plane_transform_bounds(transforms[index], native[index], &displayed[index], &reset[index])) return false;
    }
    CFTypeRef transaction = SLSTransactionCreate(cid);
    if (!transaction) return false;
    /* A fade write and the immediate alpha commit are serialized by the
     * same lock. Do not hold it during bounds reads or any worker sleep. */
    bool has_alpha=false, alpha_ok=true;
    for (uint16_t index=0;index<count;++index) has_alpha |= hwm_plane_transform_alpha(transforms[index]);
    if (has_alpha) pthread_mutex_lock(&window_fade_lock);
    for (uint16_t index = 0; index < count; ++index) {
        if (!present[index]) continue;
        uint32_t wid = hwm_plane_transform_wid(transforms[index]);
        if (hwm_plane_transform_document(transforms[index])) {
            uint32_t tags[2] = { 1u << 0, 0 }; // kCGSDocumentWindowTagBit
            SLSTransactionSetWindowTags(transaction, wid, tags, 64, transforms[index].x == 0);
        } else if (hwm_plane_transform_alpha(transforms[index])) {
            float alpha = (float) transforms[index].x;
            if (SLSTransactionSetWindowAlpha(transaction, wid, alpha)==kCGErrorSuccess) {
                struct window_fade_context *context = table_find(&window_fade_table, &wid);
                if (context) { context->cancelled=true; ++context->generation; }
            } else alpha_ok=false;
        } else if (hwm_plane_transform_native(transforms[index])) {
            CGPoint origin = CGPointMake(transforms[index].x, transforms[index].y);
            SLSTransactionMoveWindowWithGroup(transaction, wid, origin);
            SLSTransactionClearWindowLockedBounds(transaction, wid);
            SLSTransactionSetWindowTransform(transaction, wid, 0, 0, CGAffineTransformMakeTranslation(-origin.x, -origin.y));
        } else if (reset[index]) {
            SLSTransactionClearWindowLockedBounds(transaction, wid);
            SLSTransactionSetWindowTransform(transaction, wid, 0, 0,
                CGAffineTransformMakeTranslation(-native[index].origin.x, -native[index].origin.y));
        } else {
            /* A base transform alone loses to AppKit's native-move override.
             * Explicit presentation bounds remain authoritative after a drag,
             * while SLSGetWindowBounds still reports the native frame. */
            SLSTransactionSetWindowLockedBounds(transaction, wid, displayed[index]);
        }
    }
    SLSTransactionCommit(transaction, 0);
    if (has_alpha) pthread_mutex_unlock(&window_fade_lock);
    CFRelease(transaction);
    return alpha_ok;
}

static void do_window_move(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;

    int x, y;
    unpack(x);
    unpack(y);

    CGPoint point = CGPointMake(x, y);
    SLSMoveWindowWithGroup(SLSMainConnectionID(), wid, &point);

    NSArray *window_list = @[ @(wid) ];
    SLSReassociateWindowsSpacesByGeometry(SLSMainConnectionID(), (__bridge CFArrayRef) window_list);
    [window_list release];
}

static void do_window_opacity(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;
    float alpha;
    unpack(alpha);

    pthread_mutex_lock(&window_fade_lock);
    struct window_fade_context *context = table_find(&window_fade_table, &wid);
    if (context) { context->cancelled=true; ++context->generation; }
    SLSSetWindowAlpha(SLSMainConnectionID(), wid, alpha);
    pthread_mutex_unlock(&window_fade_lock);
}

/* Only the worker sleeps. Every read and write of its state, and every
 * WindowServer alpha write, is serialized against immediate transactions. */
static void *window_fade_thread_proc(void *data)
{
    struct window_fade_context *context = data;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    uint64_t step = (uint64_t) (NSEC_PER_SEC / 120) * timebase.denom / timebase.numer;
    uint64_t generation=0, start=0, total=0, index=0;
    float start_alpha=1, end_alpha=1;
    for (;;) {
        pthread_mutex_lock(&window_fade_lock);
        if (context->cancelled) {
            table_remove(&window_fade_table, &context->wid);
            pthread_mutex_unlock(&window_fade_lock);
            free(context);
            return NULL;
        }
        if (generation!=context->generation) {
            generation=context->generation;
            end_alpha=context->alpha;
            if (SLSGetWindowAlpha(SLSMainConnectionID(), context->wid, &start_alpha)!=kCGErrorSuccess) {
                table_remove(&window_fade_table, &context->wid);
                pthread_mutex_unlock(&window_fade_lock);
                free(context);
                return NULL;
            }
            total=(uint64_t) (fmax(0, context->duration) * NSEC_PER_SEC) * timebase.denom / timebase.numer;
            start=mach_absolute_time(); index=0;
        }
        uint64_t elapsed=mach_absolute_time()-start;
        float t=total ? (float)((double)elapsed/(double)total) : 1.0f;
        if (t<0) t=0; if (t>1) t=1;
        float alpha=lerp(start_alpha,t,end_alpha);
        CGError error=SLSSetWindowAlpha(SLSMainConnectionID(),context->wid,alpha);
        if (t>=1 || error!=kCGErrorSuccess) {
            table_remove(&window_fade_table,&context->wid);
            pthread_mutex_unlock(&window_fade_lock);
            free(context);
            return NULL;
        }
        ++index;
        pthread_mutex_unlock(&window_fade_lock);
        mach_wait_until(start+index*step);
    }
}

static void do_window_opacity_fade(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;
    float alpha, duration;
    unpack(alpha);
    unpack(duration);

    pthread_mutex_lock(&window_fade_lock);
    struct window_fade_context *context = table_find(&window_fade_table, &wid);
    if (context) {
        context->alpha=alpha; context->duration=duration;
        context->cancelled=false; ++context->generation;
    } else {
        context=calloc(1,sizeof(*context));
        if (context) {
            context->wid=wid; context->alpha=alpha; context->duration=duration; context->generation=1;
            table_add(&window_fade_table,&wid,context);
            pthread_t thread;
            if (pthread_create(&thread,NULL,&window_fade_thread_proc,context)==0) {
                pthread_detach(thread);
            } else {
                table_remove(&window_fade_table,&wid);
                free(context);
                SLSSetWindowAlpha(SLSMainConnectionID(),wid,alpha);
            }
        } else SLSSetWindowAlpha(SLSMainConnectionID(),wid,alpha);
    }
    pthread_mutex_unlock(&window_fade_lock);
}

static void do_window_layer(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;

    int layer;
    unpack(layer);

    SLSSetWindowSubLevel(SLSMainConnectionID(), wid, CGWindowLevelForKey(layer));
}

static void do_window_sticky(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;

    bool value;
    unpack(value);

    uint64_t tags = (1 << 11);
    if (value == 1) {
        SLSSetWindowTags(SLSMainConnectionID(), wid, &tags, 64);
    } else {
        SLSClearWindowTags(SLSMainConnectionID(), wid, &tags, 64);
    }
}

typedef void (*focus_window_call)(ProcessSerialNumber psn, uint32_t wid);
static void do_window_focus(char *message)
{
    if (set_front_window_fp == 0) return;

    int window_connection;
    ProcessSerialNumber window_psn;

    uint32_t wid;
    unpack(wid);

    SLSGetWindowOwner(SLSMainConnectionID(), wid, &window_connection);
    SLSGetConnectionPSN(SLSMainConnectionID(), &window_psn);

    ((focus_window_call) set_front_window_fp)(window_psn, wid);
}

static void do_window_shadow(char *message)
{
    uint32_t wid;
    unpack(wid);
    if (!wid) return;

    bool value;
    unpack(value);

    uint64_t tags = (1 << 3);
    if (value == 1) {
        SLSClearWindowTags(SLSMainConnectionID(), wid, &tags, 64);
    } else {
        SLSSetWindowTags(SLSMainConnectionID(), wid, &tags, 64);
    }
}

static void do_window_swap_proxy_in(char *message)
{
    int count = 0;
    unpack(count);
    if (!count) return;

    CFTypeRef transaction = SLSTransactionCreate(SLSMainConnectionID());
    for (int i = 0; i < count; ++i) {
        uint32_t wid;
        unpack(wid);
        if (!wid) continue;

        uint32_t proxy_wid;
        unpack(proxy_wid);

        SLSTransactionOrderWindowGroup(transaction, proxy_wid, 1, wid);
        SLSTransactionSetWindowSystemAlpha(transaction, wid, 0);
    }
    SLSTransactionCommit(transaction, 0);
    CFRelease(transaction);
}

static void do_window_swap_proxy_out(char *message)
{
    int count = 0;
    unpack(count);
    if (!count) return;

    CFTypeRef transaction = SLSTransactionCreate(SLSMainConnectionID());
    for (int i = 0; i < count; ++i) {
        uint32_t wid;
        unpack(wid);
        if (!wid) continue;

        uint32_t proxy_wid;
        unpack(proxy_wid);

        SLSTransactionSetWindowSystemAlpha(transaction, wid, 1.0f);
        SLSTransactionOrderWindowGroup(transaction, proxy_wid, 0, wid);
    }
    SLSTransactionCommit(transaction, 0);
    CFRelease(transaction);
}

static void do_window_order(char *message)
{
    uint32_t a_wid;
    unpack(a_wid);
    if (!a_wid) return;

    int order;
    unpack(order);

    uint32_t b_wid;
    unpack(b_wid);

    SLSOrderWindow(SLSMainConnectionID(), a_wid, order, b_wid);
}

static void do_window_order_in(char *message)
{
    int count = 0;
    unpack(count);
    if (!count) return;

    CFTypeRef transaction = SLSTransactionCreate(SLSMainConnectionID());
    for (int i = 0; i < count; ++i) {
        uint32_t wid;
        unpack(wid);
        if (!wid) continue;

        SLSTransactionOrderWindowGroup(transaction, wid, 1, 0);
    }
    SLSTransactionCommit(transaction, 0);
    CFRelease(transaction);
}

static inline CFArrayRef cfarray_of_cfnumbers(void *values, size_t size, int count, CFNumberType type)
{
    CFNumberRef temp[count];

    for (int i = 0; i < count; ++i) {
        temp[i] = CFNumberCreate(NULL, type, ((char *)values) + (size * i));
    }

    CFArrayRef result = CFArrayCreate(NULL, (const void **)temp, count, &kCFTypeArrayCallBacks);

    for (int i = 0; i < count; ++i) {
        CFRelease(temp[i]);
    }

    return result;
}

static void do_window_list_move_to_space(char *message)
{
    uint64_t sid;
    unpack(sid);

    int count = 0;
    unpack(count);

    CFArrayRef window_list_ref = cfarray_of_cfnumbers((uint32_t*)message, sizeof(uint32_t), count, kCFNumberSInt32Type);
    SLSMoveWindowsToManagedSpace(SLSMainConnectionID(), window_list_ref, sid);
    CFRelease(window_list_ref);
}

static void do_window_move_to_space(char *message)
{
    uint64_t sid;
    unpack(sid);

    uint32_t wid;
    unpack(wid);

    CFArrayRef window_list_ref = cfarray_of_cfnumbers(&wid, sizeof(uint32_t), 1, kCFNumberSInt32Type);
    SLSMoveWindowsToManagedSpace(SLSMainConnectionID(), window_list_ref, sid);
    CFRelease(window_list_ref);
}

static void do_handshake(int sockfd)
{
    uint32_t attrib = 0;

    if (dock_spaces != nil)                attrib |= OSAX_ATTRIB_DOCK_SPACES;
    if (dp_desktop_picture_manager != nil) attrib |= OSAX_ATTRIB_DPPM;
    if (add_space_fp)                      attrib |= OSAX_ATTRIB_ADD_SPACE;
    if (remove_space_fp)                   attrib |= OSAX_ATTRIB_REM_SPACE;
    if (move_space_fp)                     attrib |= OSAX_ATTRIB_MOV_SPACE;
    if (set_front_window_fp)               attrib |= OSAX_ATTRIB_SET_WINDOW;
    if (animation_time_addr)               attrib |= OSAX_ATTRIB_ANIM_TIME;
    attrib |= OSAX_ATTRIB_PLANE_TRANSFORM;
    attrib |= OSAX_ATTRIB_INPUT_SHAPE;
    attrib |= OSAX_ATTRIB_PLANE_NATIVE;
    attrib |= OSAX_ATTRIB_PLANE_ALPHA;
    attrib |= OSAX_ATTRIB_PLANE_DOCUMENT;
    attrib |= OSAX_ATTRIB_PLANE_STREAM;
    attrib |= OSAX_ATTRIB_ORDERED_FADE;

    char bytes[BUFSIZ] = {};
    int version_length = strlen(OSAX_VERSION);
    int attrib_length = sizeof(uint32_t);
    int bytes_length = version_length + 1 + attrib_length;

    memcpy(bytes, OSAX_VERSION, version_length);
    memcpy(bytes + version_length + 1, &attrib, attrib_length);
    bytes[version_length] = '\0';
    bytes[bytes_length] = '\n';

    send(sockfd, bytes, bytes_length+1, 0);
}

static bool handle_message(int sockfd, int peer_pid, char *message, size_t length)
{
    if (!message || !length) return false;
    enum sa_opcode op = *message++;
    --length;
    switch (op) {
    case SA_OPCODE_HANDSHAKE: {
        do_handshake(sockfd);
    } break;
    case SA_OPCODE_SPACE_FOCUS: {
        do_space_focus(message);
    } break;
    case SA_OPCODE_SPACE_CREATE: {
        do_space_create(message);
    } break;
    case SA_OPCODE_SPACE_DESTROY: {
        do_space_destroy(message);
    } break;
    case SA_OPCODE_SPACE_MOVE: {
        do_space_move(message);
    } break;
    case SA_OPCODE_WINDOW_MOVE: {
        do_window_move(message);
    } break;
    case SA_OPCODE_WINDOW_OPACITY: {
        do_window_opacity(message);
    } break;
    case SA_OPCODE_WINDOW_OPACITY_FADE: {
        do_window_opacity_fade(message);
    } break;
    case SA_OPCODE_WINDOW_LAYER: {
        do_window_layer(message);
    } break;
    case SA_OPCODE_WINDOW_STICKY: {
        do_window_sticky(message);
    } break;
    case SA_OPCODE_WINDOW_SHADOW: {
        do_window_shadow(message);
    } break;
    case SA_OPCODE_WINDOW_FOCUS: {
        do_window_focus(message);
    } break;
    case SA_OPCODE_WINDOW_SCALE: {
        do_window_scale(message);
    } break;
    case SA_OPCODE_WINDOW_SWAP_PROXY_IN: {
        do_window_swap_proxy_in(message);
    } break;
    case SA_OPCODE_WINDOW_SWAP_PROXY_OUT: {
        do_window_swap_proxy_out(message);
    } break;
    case SA_OPCODE_WINDOW_ORDER: {
        do_window_order(message);
    } break;
    case SA_OPCODE_WINDOW_ORDER_IN: {
        do_window_order_in(message);
    } break;
    case SA_OPCODE_WINDOW_LIST_TO_SPACE: {
        do_window_list_move_to_space(message);
    } break;
    case SA_OPCODE_WINDOW_TO_SPACE: {
        do_window_move_to_space(message);
    } break;
    case SA_OPCODE_WINDOW_PLANE_TRANSFORM: {
        return do_window_plane_transform((const unsigned char *) message, length);
    }
    case SA_OPCODE_WINDOW_INPUT_SHAPE: {
        return do_window_input_shape(peer_pid, (const unsigned char *) message, length);
    }
    default: return false;
    }
    return true;
}

static inline bool read_message(int sockfd, char *message, size_t *message_length)
{
    int bytes_read    = 0;
    int bytes_to_read = 0;

    if (read(sockfd, &bytes_to_read, sizeof(int16_t)) == sizeof(int16_t)) {
        if (bytes_to_read >= SA_SOCKET_BUFF_LEN) return false;
        if (bytes_to_read <= 0)                  return false;

        do {
            int cur_read = read(sockfd, message+bytes_read, bytes_to_read-bytes_read);
            if (cur_read <= 0) break;

            bytes_read += cur_read;
        } while (bytes_read < bytes_to_read);

        if (bytes_read != bytes_to_read) return false;
        *message_length = (size_t) bytes_read;
        return true;
    }

    return false;
}

/* Connections kept open with SA_OPCODE_PLANE_STREAM: one per manager thread
 * that draws frames, so a frame costs no connect, accept and close. They are
 * served on the same thread as every other connection, so no two commands
 * ever run at once in Dock. */
enum { PLANE_STREAM_MAX = 8 };
static int plane_stream_fds[PLANE_STREAM_MAX];
static pid_t plane_stream_pids[PLANE_STREAM_MAX];
static int plane_stream_count;

static void plane_stream_close(int index)
{
    shutdown(plane_stream_fds[index], SHUT_RDWR);
    close(plane_stream_fds[index]);
    --plane_stream_count;
    plane_stream_fds[index] = plane_stream_fds[plane_stream_count];
    plane_stream_pids[index] = plane_stream_pids[plane_stream_count];
}

/* One packet from a kept-open connection, answered with one byte. Only the
 * packets that are always answered that way are taken here: a reply of any
 * other shape would leave the manager reading the wrong bytes. */
static void plane_stream_serve(int index)
{
    int sockfd = plane_stream_fds[index];
    char message[SA_SOCKET_BUFF_LEN]; size_t message_length = 0;
    if (!read_message(sockfd, message, &message_length)) { plane_stream_close(index); return; }
    unsigned char opcode = (unsigned char) message[0];
    bool success = (opcode == SA_OPCODE_WINDOW_PLANE_TRANSFORM || opcode == SA_OPCODE_WINDOW_INPUT_SHAPE) &&
                   handle_message(sockfd, plane_stream_pids[index], message, message_length);
    unsigned char acknowledgement = success ? 1 : 0;
    if (send(sockfd, &acknowledgement, sizeof(acknowledgement), 0) != sizeof(acknowledgement)) plane_stream_close(index);
}

static void serve_connection(void)
{
    int sockfd = accept(daemon_sockfd, NULL, 0);
    if (sockfd == -1) return;

    /* A manager that gave up waiting has closed its end: replying must
     * fail quietly rather than raise SIGPIPE in Dock. */
    int enabled = 1;
    setsockopt(sockfd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    char message[SA_SOCKET_BUFF_LEN]; size_t message_length = 0;
    pid_t peer_pid = 0;
    socklen_t peer_pid_length = sizeof(peer_pid);
    bool have_peer_pid = getsockopt(sockfd, SOL_LOCAL, LOCAL_PEERPID, &peer_pid, &peer_pid_length) == 0 &&
                         peer_pid_length == sizeof(peer_pid) && peer_pid > 0;
    if (read_message(sockfd, message, &message_length)) {
        if ((unsigned char) message[0] == SA_OPCODE_PLANE_STREAM) {
            unsigned char acknowledgement = message_length == 1 && plane_stream_count < PLANE_STREAM_MAX;
            /* Bounded, so a peer that stalls partway through a packet
             * cannot hold this thread. */
            struct timeval timeout = { 1, 0 };
            if (acknowledgement && setsockopt(sockfd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) != 0) acknowledgement = 0;
            if (send(sockfd, &acknowledgement, sizeof(acknowledgement), 0) == sizeof(acknowledgement) && acknowledgement) {
                plane_stream_fds[plane_stream_count] = sockfd;
                plane_stream_pids[plane_stream_count++] = have_peer_pid ? peer_pid : 0;
                return;
            }
        } else {
            /* Legacy commands retain their existing socket contract. Only the
             * lease command rejects a missing authenticated peer credential. */
            bool success = handle_message(sockfd, have_peer_pid ? peer_pid : 0, message, message_length);
            if ((unsigned char) message[0] == SA_OPCODE_WINDOW_PLANE_TRANSFORM ||
                (unsigned char) message[0] == SA_OPCODE_WINDOW_INPUT_SHAPE) {
                unsigned char acknowledgement = success ? 1 : 0;
                send(sockfd, &acknowledgement, sizeof(acknowledgement), 0);
            }
        }
    }

    shutdown(sockfd, SHUT_RDWR);
    close(sockfd);
}

/* The socket's name in /tmp is the manager's only way in, and something can
 * remove it while Dock runs (on 2026-11-28 both of Tana2D's sockets were
 * found gone after five days). Nothing here noticed: kept-open connections
 * went on working, so frames still drew, but every new connection was
 * refused, and loading the helper again could not help, because a payload
 * already in Dock is not loaded twice. So this thread looks for the name
 * every couple of seconds and, once it has gone, listens under it again.
 * Only a missing name is taken back; anything else found there is left
 * alone. */
#ifndef DAEMON_PATH_CHECK_MS
#define DAEMON_PATH_CHECK_MS 2000
#endif
static char daemon_socket_path[104];
static uint64_t daemon_path_checked_ns;
static unsigned daemon_path_rebinds;

static int daemon_listen(const char *path)
{
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    size_t length = strlen(path);
    if (length == 0 || length >= sizeof(address.sun_path)) return -1;
    memcpy(address.sun_path, path, length + 1);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd == -1) return -1;
    if (bind(fd, (struct sockaddr *) &address, sizeof(address)) == -1) { close(fd); return -1; }
    if (chmod(path, 0600) != 0 || listen(fd, SOMAXCONN) == -1) { close(fd); unlink(path); return -1; }
    return fd;
}

static void daemon_path_keep(void)
{
    if (!daemon_socket_path[0]) return;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (daemon_path_checked_ns && now - daemon_path_checked_ns < DAEMON_PATH_CHECK_MS * 1000000ull) return;
    daemon_path_checked_ns = now;
    struct stat info;
    if (lstat(daemon_socket_path, &info) == 0 || errno != ENOENT) return;
    int fd = daemon_listen(daemon_socket_path);
    if (fd == -1) return; // Tried again at the next check.
    close(daemon_sockfd);
    daemon_sockfd = fd;
    ++daemon_path_rebinds;
}

static void *handle_connection(void *unused)
{
    /* Every frame the manager draws is applied here, and the manager keeps
     * no more than two frames waiting on this thread. At the default
     * priority a busy CPU ran it late, and the frames queued behind it. */
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    for (;;) {
        daemon_path_keep();
        struct pollfd descriptors[PLANE_STREAM_MAX + 1];
        int count = plane_stream_count;
        for (int index = 0; index < count; ++index) descriptors[index] = (struct pollfd) { plane_stream_fds[index], POLLIN, 0 };
        descriptors[count] = (struct pollfd) { daemon_sockfd, POLLIN, 0 };
        if (poll(descriptors, (nfds_t) count + 1, DAEMON_PATH_CHECK_MS) <= 0) continue;

        /* Packets already on a kept-open connection go before any connection
         * made after them, as connections are served in the order they were
         * made. Look again before accepting one. Backwards, so closing a
         * stream (which moves the last one into its place) skips nothing. */
        bool served = false;
        for (int index = count - 1; index >= 0; --index) {
            if (!descriptors[index].revents) continue;
            plane_stream_serve(index);
            served = true;
        }
        if (!served && (descriptors[count].revents & POLLIN)) serve_connection();
    }

    return NULL;
}

static TABLE_HASH_FUNC(hash_wid)
{
    return *(uint32_t *) key;
}

static TABLE_COMPARE_FUNC(compare_wid)
{
    return *(uint32_t *) key_a == *(uint32_t *) key_b;
}

static bool start_daemon(char *socket_path)
{
    unlink(socket_path);
    if ((daemon_sockfd = daemon_listen(socket_path)) == -1) {
        return false;
    }
    snprintf(daemon_socket_path, sizeof(daemon_socket_path), "%s", socket_path);

    init_instances();
    pthread_mutex_init(&window_fade_lock, NULL);
    if (pthread_mutex_init(&input_shape_lock, NULL) != 0) {
        close(daemon_sockfd); unlink(socket_path); return false;
    }
    table_init(&window_fade_table, 150, hash_wid, compare_wid);
    /* Accept no leases until their independent expiry worker is running. */
    if (pthread_create(&input_shape_cleanup_thread, NULL, &input_shape_cleanup, NULL) != 0) {
        pthread_mutex_destroy(&input_shape_lock);
        close(daemon_sockfd); unlink(socket_path); return false;
    }
    if (pthread_create(&daemon_thread, NULL, &handle_connection, NULL) != 0) {
        pthread_cancel(input_shape_cleanup_thread);
        pthread_join(input_shape_cleanup_thread, NULL);
        pthread_mutex_destroy(&input_shape_lock);
        close(daemon_sockfd); unlink(socket_path); return false;
    }

    return true;
}

__attribute__((constructor))
void load_payload(void)
{
    NSLog(@"[tana2d-helper] loaded payload..");

    const char *user = getenv("USER");
    if (!user) {
        NSLog(@"[tana2d-helper] could not get 'env USER'! abort..");
        return;
    }

    char socket_file[255];
    snprintf(socket_file, sizeof(socket_file), SA_SOCKET_PATH_FMT, user);

    if (start_daemon(socket_file)) {
        NSLog(@"[tana2d-helper] now listening..");
    } else {
        NSLog(@"[tana2d-helper] failed to spawn thread..");
    }
}
