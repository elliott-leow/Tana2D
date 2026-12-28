#include "sa.h"
#include "../../../src/sa_transport.h"
#include "misc/plane_transform.h"
#include "misc/input_shape.h"
extern int csr_get_active_config(uint32_t *config);
#define CSR_ALLOW_UNRESTRICTED_FS 0x02
#define CSR_ALLOW_TASK_FOR_PID    0x04

extern char g_sa_socket_file[MAXLEN];
static bool hwm_sa_capabilities_known;
static uint32_t hwm_sa_capabilities;

static char osax_base_dir[MAXLEN];
static char osax_contents_dir[MAXLEN];
static char osax_contents_macos_dir[MAXLEN];
static char osax_contents_res_dir[MAXLEN];
static char osax_info_plist[MAXLEN];
static char osax_payload_dir[MAXLEN];
static char osax_payload_contents_dir[MAXLEN];
static char osax_payload_contents_macos_dir[MAXLEN];
static char osax_payload_plist[MAXLEN];
static char osax_bin_payload[MAXLEN];
static char osax_bin_loader[MAXLEN];

static char sa_plist[] =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\">\n"
    "<dict>\n"
    "<key>CFBundleDevelopmentRegion</key>\n"
    "<string>en</string>\n"
    "<key>CFBundleExecutable</key>\n"
    "<string>loader</string>\n"
    "<key>CFBundleIdentifier</key>\n"
    "<string>dev.tana2d.window-helper</string>\n"
    "<key>CFBundleInfoDictionaryVersion</key>\n"
    "<string>6.0</string>\n"
    "<key>CFBundleName</key>\n"
    "<string>Tana2D</string>\n"
    "<key>CFBundlePackageType</key>\n"
    "<string>osax</string>\n"
    "<key>CFBundleShortVersionString</key>\n"
    "<string>"OSAX_VERSION"</string>\n"
    "<key>CFBundleVersion</key>\n"
    "<string>"OSAX_VERSION"</string>\n"
    "<key>NSHumanReadableCopyright</key>\n"
    "<string>Copyright © 2019 Åsmund Vikane. All rights reserved.</string>\n"
    "<key>OSAXHandlers</key>\n"
    "<dict>\n"
    "</dict>\n"
    "</dict>\n"
    "</plist>";

static char sa_bundle_plist[] =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\">\n"
    "<dict>\n"
    "<key>CFBundleDevelopmentRegion</key>\n"
    "<string>en</string>\n"
    "<key>CFBundleExecutable</key>\n"
    "<string>payload</string>\n"
    "<key>CFBundleIdentifier</key>\n"
    "<string>dev.tana2d.window-payload</string>\n"
    "<key>CFBundleInfoDictionaryVersion</key>\n"
    "<string>6.0</string>\n"
    "<key>CFBundleName</key>\n"
    "<string>payload</string>\n"
    "<key>CFBundlePackageType</key>\n"
    "<string>BNDL</string>\n"
    "<key>CFBundleShortVersionString</key>\n"
    "<string>"OSAX_VERSION"</string>\n"
    "<key>CFBundleVersion</key>\n"
    "<string>"OSAX_VERSION"</string>\n"
    "<key>NSHumanReadableCopyright</key>\n"
    "<string>Copyright © 2019 Åsmund Vikane. All rights reserved.</string>\n"
    "<key>NSPrincipalClass</key>\n"
    "<string></string>\n"
    "</dict>\n"
    "</plist>";

static void scripting_addition_set_path(void)
{
    snprintf(osax_base_dir, sizeof(osax_base_dir), "%s", "/Library/ScriptingAdditions/tana2d.osax");

    snprintf(osax_contents_dir, sizeof(osax_contents_dir), "%s/%s", osax_base_dir, "Contents");
    snprintf(osax_contents_macos_dir, sizeof(osax_contents_macos_dir), "%s/%s", osax_contents_dir, "MacOS");
    snprintf(osax_contents_res_dir, sizeof(osax_contents_res_dir), "%s/%s", osax_contents_dir, "Resources");
    snprintf(osax_info_plist, sizeof(osax_info_plist), "%s/%s", osax_contents_dir, "Info.plist");

    snprintf(osax_payload_dir, sizeof(osax_payload_dir), "%s/%s", osax_contents_res_dir, "payload.bundle");
    snprintf(osax_payload_contents_dir, sizeof(osax_payload_contents_dir), "%s/%s", osax_payload_dir, "Contents");
    snprintf(osax_payload_contents_macos_dir, sizeof(osax_payload_contents_macos_dir), "%s/%s", osax_payload_contents_dir, "MacOS");
    snprintf(osax_payload_plist, sizeof(osax_payload_plist), "%s/%s", osax_payload_contents_dir, "Info.plist");

    snprintf(osax_bin_loader, sizeof(osax_bin_loader), "%s/%s", osax_contents_macos_dir, "loader");
    snprintf(osax_bin_payload, sizeof(osax_bin_payload), "%s/%s", osax_payload_contents_macos_dir, "payload");
}

static bool scripting_addition_create_directory(void)
{
    struct stat parent;
    if(mkdir("/Library/ScriptingAdditions",0755)!=0 && errno!=EEXIST) return false;
    if(lstat("/Library/ScriptingAdditions",&parent)!=0 || !S_ISDIR(parent.st_mode) || parent.st_uid!=0 || (parent.st_mode&0022)) return false;
    if (mkdir(osax_base_dir, 0755))                   goto err;
    if (mkdir(osax_contents_dir, 0755))               goto err;
    if (mkdir(osax_contents_macos_dir, 0755))         goto err;
    if (mkdir(osax_contents_res_dir, 0755))           goto err;
    if (mkdir(osax_payload_dir, 0755))                goto err;
    if (mkdir(osax_payload_contents_dir, 0755))       goto err;
    if (mkdir(osax_payload_contents_macos_dir, 0755)) goto err;
    return true;
err:
    return false;
}

static bool scripting_addition_write_file(char *buffer, unsigned int size, char *file, char *file_mode)
{
    FILE *handle = fopen(file, file_mode);
    if (!handle) return false;

    size_t bytes = fwrite(buffer, size, 1, handle);
    bool result = bytes == 1;
    fclose(handle);

    return result;
}

static bool scripting_addition_prepare_binaries(void)
{
    if(chmod(osax_bin_loader,0755)!=0 || chmod(osax_bin_payload,0755)!=0) return false;
    char cmd[MAXLEN];
    snprintf(cmd,sizeof(cmd),"/usr/bin/codesign -f -s - %s 2>/dev/null",osax_bin_loader);
    if(system(cmd)!=0) return false;
    snprintf(cmd,sizeof(cmd),"/usr/bin/codesign -f -s - %s 2>/dev/null",osax_bin_payload);
    return system(cmd)==0;
}

static void scripting_addition_restart_dock(void)
{
    NSArray *dock = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"];
    [dock makeObjectsPerformSelector:@selector(terminate)];
}

static bool scripting_addition_set_socket_path(void)
{
    const char *sudo_uid = getenv("SUDO_UID");

    uid_t uid = getuid();
    assert(uid == 0);

    if (sudo_uid == NULL)                  return false;
    if (sscanf(sudo_uid, "%u", &uid) != 1) return false;

    struct passwd *pw = getpwuid(uid);
    if (!pw) return false;

    snprintf(g_sa_socket_file, sizeof(g_sa_socket_file), SA_SOCKET_PATH_FMT, pw->pw_name);
    return true;
}

static bool scripting_addition_is_installed(void)
{
    if (osax_base_dir[0] == 0) scripting_addition_set_path();

    DIR *dir = opendir(osax_base_dir);
    if (!dir) return false;

    closedir(dir);
    return true;
}

static int scripting_addition_check(void)
{
    bool result = 0;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    if (scripting_addition_is_installed()) {
        NSString *payload_path = [NSString stringWithUTF8String:osax_payload_dir];
        NSBundle *payload_bundle = [NSBundle bundleWithPath:payload_path];
        NSString *ns_version = [payload_bundle objectForInfoDictionaryKey:@"CFBundleVersion"];

        bool status = string_equals([ns_version UTF8String], OSAX_VERSION);
        result = status ? 0 : 1;
    } else {
        result = 1;
    }

    [pool drain];
    return result;
}

static bool scripting_addition_remove(void)
{
    char cmd[MAXLEN];
    snprintf(cmd, sizeof(cmd), "%s %s %s", "/bin/rm -rf", osax_base_dir, "2>/dev/null");

    int code = system(cmd);
    return code == 0;
}

static int scripting_addition_install(void)
{
    umask(S_IWGRP | S_IWOTH);

    if ((scripting_addition_is_installed()) && (!scripting_addition_remove())) {
        return 1;
    }

    if (!scripting_addition_create_directory()) {
        goto cleanup;
    }

    if (!scripting_addition_write_file(sa_plist, strlen(sa_plist), osax_info_plist, "w")) {
        goto cleanup;
    }

    if (!scripting_addition_write_file(sa_bundle_plist, strlen(sa_bundle_plist), osax_payload_plist, "w")) {
        goto cleanup;
    }

    if (!scripting_addition_write_file((char *) __src_osax_loader, __src_osax_loader_len, osax_bin_loader, "wb")) {
        goto cleanup;
    }

    if (!scripting_addition_write_file((char *) __src_osax_payload, __src_osax_payload_len, osax_bin_payload, "wb")) {
        goto cleanup;
    }

    if(!scripting_addition_prepare_binaries()) goto cleanup;
    return 0;

cleanup:
    scripting_addition_remove();
    return 2;
}

/* Dock serves the socket on one thread and can pause it for tens of
 * milliseconds while WindowServer is busy. Allow for that rather than
 * report a slow reply as a lost helper. */
#define HWM_SA_TIMEOUT_MS 250
static bool hwm_sa_plane_settle(void);
static void hwm_sa_plane_stream_close(void);
static void sa_recent_layers_forget(void);

static bool scripting_addition_request_handshake(char *version, size_t capacity, uint32_t *attrib)
{
    const char bytes[] = { 0x01, 0x00, SA_OPCODE_HANDSHAKE };
    (void) hwm_sa_plane_settle();
    hwm_sa_plane_stream_close(); // Opened again only if this helper offers it.
    bool result = hwm_sa_handshake(g_sa_socket_file, bytes, sizeof(bytes), version, capacity, attrib, HWM_SA_TIMEOUT_MS);
    hwm_sa_capabilities_known = result;
    hwm_sa_capabilities = result ? *attrib : 0;
    sa_recent_layers_forget(); // A new helper (or Dock) knows nothing we set.
    return result;
}

static int scripting_addition_perform_validation(void)
{
    uint32_t attrib = 0;
    char version[SA_SOCKET_BUFF_LEN] = {0};
    bool is_latest_version_installed = scripting_addition_check() == 0;

    if (!scripting_addition_request_handshake(version, sizeof(version), &attrib)) {
        notify("scripting-addition", "connection failed!");
        return 1;
    }

    if (string_equals(version, OSAX_VERSION)) {
        if ((attrib & OSAX_ATTRIB_ALL) == OSAX_ATTRIB_ALL) {
            notify("scripting-addition", "payload v%s", version);
            return 0;
        }

        notify("scripting-addition", "payload (0x%X) doesn't support this macOS version!", attrib);
        return 1;
    }

    if (!is_latest_version_installed) {
        notify("scripting-addition", "payload is outdated, updating..");
        return scripting_addition_install();
    }

    notify("scripting-addition", "payload is outdated, restarting Dock.app..");
    scripting_addition_restart_dock();
    return 0;
}

static bool scripting_addition_is_sip_friendly(void)
{
    uint32_t config = 0;
    csr_get_active_config(&config);

    if (!(config & CSR_ALLOW_UNRESTRICTED_FS)) {
        return false;
    }

    if (!(config & CSR_ALLOW_TASK_FOR_PID)) {
        return false;
    }

    return true;
}

#ifdef __arm64__
static bool scripting_addition_is_arm64e_enabled(void)
{
    char bootargs[2048];
    size_t len = sizeof(bootargs) - 1;

    if (sysctlbyname("kern.bootargs", bootargs, &len, NULL, 0) == 0) {
        if (strnstr(bootargs, "-arm64e_preview_abi", len)) {
            return true;
        }
    }

    return false;
}
#endif

static bool mach_loader_inject_payload(void)
{
    FILE *handle = popen("/Library/ScriptingAdditions/tana2d.osax/Contents/MacOS/loader", "r");
    if (!handle) return false;

    int result = pclose(handle);
    if (WIFEXITED(result)) {
        return WEXITSTATUS(result) == 0;
    } else if (WIFSIGNALED(result)) {
        return false;
    } else if (WIFSTOPPED(result)) {
        return false;
    }

    return false;
}

int scripting_addition_uninstall(void)
{
    if (!scripting_addition_is_sip_friendly()) {
        warn("Tana2D: System Integrity Protection: Filesystem Protections and Debugging Restrictions must be disabled!\n");
        notify("scripting-addition", "System Integrity Protection: Filesystem Protections and Debugging Restrictions must be disabled!");
        return 1;
    }

    if (!is_root()) {
        warn("Tana2D: scripting-addition must be uninstalled as root!\n");
        notify("scripting-addition", "must be uninstalled as root!");
        return 1;
    }

    if (!scripting_addition_is_installed()) return  0;
    if (!scripting_addition_remove())       return -1;
    return 0;
}

int scripting_addition_load(void)
{
    int result = 0;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    if (!is_root()) {
        warn("Tana2D: scripting-addition must be loaded as root!\n");
        notify("scripting-addition", "must be loaded as root!");
        result = 1;
        goto out;
    }

    if (!scripting_addition_is_sip_friendly()) {
        warn("Tana2D: System Integrity Protection: Filesystem Protections and Debugging Restrictions must be disabled!\n");
        notify("scripting-addition", "System Integrity Protection: Filesystem Protections and Debugging Restrictions must be disabled!");
        result = 1;
        goto out;
    }

    if (scripting_addition_check() != 0) {
        result = scripting_addition_install();
        if (result != 0) goto out;
    }

#ifdef __arm64__
    if (!scripting_addition_is_arm64e_enabled()) {
        warn("Tana2D: missing required nvram boot-arg '-arm64e_preview_abi'!\n");
        notify("scripting-addition", "missing required nvram boot-arg '-arm64e_preview_abi'!");
        result = 1;
        goto out;
    }
#endif

    if (!mach_loader_inject_payload()) {
        warn("Tana2D: scripting-addition failed to inject payload into Dock.app!\n");
        notify("scripting-addition", "failed to inject payload into Dock.app!");
        result = 1;
        goto out;
    }

    if (scripting_addition_set_socket_path()) {
        result = scripting_addition_perform_validation();
    }

out:
    [pool drain];
    return result;
}

#define sa_payload_init() char bytes[SA_SOCKET_BUFF_LEN]; int16_t length = 1+sizeof(length)
#define pack(v) memcpy(bytes+length, &v, sizeof(v)); length += sizeof(v)
#define sa_payload_send(op) *(int16_t*)bytes = length-sizeof(length), bytes[sizeof(length)] = op, scripting_addition_send_bytes(bytes, length)

// Between begin and end, commands sent from this thread are handed to the
// helper without waiting for each one; end waits for all of them together.
static __thread HwmSaPipeline hwm_sa_pipeline;
static __thread int hwm_sa_batch_depth;
static __thread void (*hwm_sa_batch_barrier)(void);
static __thread HwmPlaneTransform hwm_sa_plane_transforms[SA_PLANE_TRANSFORM_MAX_RECORDS];
static __thread uint16_t hwm_sa_plane_transform_count;
/* A plane-only frame does not wait for its acknowledgement: the helper's one
 * transaction is atomic, so the frame is already whole. Replies are read
 * before anything else talks to the helper.
 *
 * Up to HWM_SA_PLANE_IN_FLIGHT frames may be awaiting their reply at once.
 * Waiting for each frame's reply before handing over the next tied every
 * frame to Dock's scheduling: when its helper thread ran late (a busy CPU),
 * the frame thread sat in that wait, missed its own vsync, and the gesture
 * it was drawing fell behind. With the helper that far behind, a further
 * frame is not queued up for it: its records are carried into the next
 * frame, newer records for a window replacing older, so what the helper
 * applies when it catches up is where the windows are now, not a backlog of
 * where they were. Replies come back in the order the frames were sent. */
enum { HWM_SA_PLANE_IN_FLIGHT = 2 };
static __thread int hwm_sa_plane_pending_fds[HWM_SA_PLANE_IN_FLIGHT];
static __thread long long hwm_sa_plane_pending_deadlines[HWM_SA_PLANE_IN_FLIGHT];
static __thread int hwm_sa_plane_pending_count;
static __thread bool hwm_sa_plane_pending_failed; // A collected reply said no, or never came.
static __thread uint16_t hwm_sa_plane_carried; // Records held over from a frame the helper was not ready for.
static __thread bool hwm_sa_plane_held; // The last deferred send kept its records instead.
static __thread bool hwm_sa_plane_defer;
/* Client handoff diagnostics. ACK means transaction submitted, not displayed. */
static __thread uint64_t hwm_sa_frames_sent,hwm_sa_frames_held,hwm_sa_replies;
static __thread long long hwm_sa_ack_wait_total_ms,hwm_sa_ack_wait_max_ms;
/* Every other wait on the helper: ordinary commands (a batch of them shares
 * one HWM_SA_TIMEOUT_MS deadline), unbatched commands, and handing a frame
 * over, including connecting and, for a frame that is not deferred, its
 * reply. These hold the frame thread up just as a deferred reply's wait does. */
static __thread long long hwm_sa_command_wait_total_ms,hwm_sa_command_wait_max_ms;
static inline void hwm_sa_command_waited(long long began)
{
    long long waited = began >= 0 ? hwm_sa_monotonic_ms() - began : 0;
    if (waited <= 0) return;
    hwm_sa_command_wait_total_ms += waited;
    if (waited > hwm_sa_command_wait_max_ms) hwm_sa_command_wait_max_ms = waited;
}
static bool hwm_sa_commands_flush(void)
{
    long long began = hwm_sa_monotonic_ms();
    bool flushed = hwm_sa_pipeline_flush(&hwm_sa_pipeline);
    hwm_sa_command_waited(began);
    return flushed;
}

static bool hwm_sa_plane_flush(void);

/* A helper that offers it keeps one connection open per thread for these
 * packets: a frame then costs a send and a read on each side instead of a
 * connect, an accept and two closes as well. A frame awaiting its reply on
 * that connection is marked HWM_SA_PLANE_ON_STREAM in place of a socket of
 * its own; replies come back on it in the order the frames were sent. */
enum { HWM_SA_PLANE_ON_STREAM = -1 };
static __thread int hwm_sa_plane_stream = -1;
static __thread long long hwm_sa_plane_stream_retry; // After a refused or failed open, not tried again before this.
static pthread_key_t hwm_sa_plane_stream_key; // Closes a thread's connection when the thread exits.
static pthread_once_t hwm_sa_plane_stream_once = PTHREAD_ONCE_INIT;

static void hwm_sa_plane_stream_release(void *value) { close((int) (intptr_t) value - 1); }
static void hwm_sa_plane_stream_key_create(void) { pthread_key_create(&hwm_sa_plane_stream_key, hwm_sa_plane_stream_release); }

/* Close this thread's connection. Frames still awaiting a reply on it are
 * counted as lost, as with a helper that closed their own sockets. */
static void hwm_sa_plane_stream_close(void)
{
    if (hwm_sa_plane_stream < 0) return;
    close(hwm_sa_plane_stream);
    hwm_sa_plane_stream = -1;
    pthread_setspecific(hwm_sa_plane_stream_key, NULL);
    int kept = 0;
    for (int index = 0; index < hwm_sa_plane_pending_count; ++index) {
        if (hwm_sa_plane_pending_fds[index] == HWM_SA_PLANE_ON_STREAM) { hwm_sa_plane_pending_failed = true; continue; }
        hwm_sa_plane_pending_fds[kept] = hwm_sa_plane_pending_fds[index];
        hwm_sa_plane_pending_deadlines[kept++] = hwm_sa_plane_pending_deadlines[index];
    }
    hwm_sa_plane_pending_count = kept;
}

/* This thread's open connection, opening it if the helper offers one. */
static int hwm_sa_plane_stream_open(long long deadline)
{
    if (hwm_sa_plane_stream >= 0) return hwm_sa_plane_stream;
    if (!hwm_sa_capabilities_known || !(hwm_sa_capabilities & OSAX_ATTRIB_PLANE_STREAM)) return -1;
    long long now = hwm_sa_monotonic_ms();
    if (now < 0 || now < hwm_sa_plane_stream_retry) return -1;
    pthread_once(&hwm_sa_plane_stream_once, hwm_sa_plane_stream_key_create);
    const unsigned char hello[] = { 0x01, 0x00, SA_OPCODE_PLANE_STREAM };
    unsigned char acknowledgement = 0;
    /* Made after any frame still waiting in the helper's queue and answered
     * once those are applied, so nothing sent on it can overtake them. */
    int fd = hwm_sa_connect(g_sa_socket_file, deadline);
    if (fd >= 0 && hwm_sa_send_all(fd, hello, sizeof(hello), deadline) &&
        hwm_sa_receive_byte(fd, &acknowledgement, deadline) && acknowledgement == 1) {
        hwm_sa_plane_stream = fd;
        pthread_setspecific(hwm_sa_plane_stream_key, (void *) (intptr_t) (fd + 1));
        return fd;
    }
    if (fd >= 0) close(fd);
    // Refused, as when every slot is taken, or no helper: a connection per frame for now.
    hwm_sa_plane_stream_retry = now + 1000;
    return -1;
}

/* Retire the oldest outstanding frame with the reply read for it. */
static void hwm_sa_plane_retire_oldest(bool received, unsigned char acknowledgement, long long waited)
{
    int fd = hwm_sa_plane_pending_fds[0];
    --hwm_sa_plane_pending_count;
    memmove(hwm_sa_plane_pending_fds, hwm_sa_plane_pending_fds + 1, sizeof(*hwm_sa_plane_pending_fds) * (size_t) hwm_sa_plane_pending_count);
    memmove(hwm_sa_plane_pending_deadlines, hwm_sa_plane_pending_deadlines + 1, sizeof(*hwm_sa_plane_pending_deadlines) * (size_t) hwm_sa_plane_pending_count);
    if (!received || acknowledgement != 1) hwm_sa_plane_pending_failed = true;
    if(waited>0) { hwm_sa_ack_wait_total_ms+=waited; if(waited>hwm_sa_ack_wait_max_ms) hwm_sa_ack_wait_max_ms=waited; }
    ++hwm_sa_replies;
    if (fd != HWM_SA_PLANE_ON_STREAM) close(fd);
    /* A reply that never came would otherwise be read as a later frame's. */
    else if (!received) hwm_sa_plane_stream_close();
}
/* Read the oldest outstanding reply, waiting for it. One that has arrived
 * (usually so by the next frame) is read without asking first whether it has. */
static void hwm_sa_plane_collect_oldest(void)
{
    if (hwm_sa_plane_pending_count <= 0) return;
    int fd = hwm_sa_plane_pending_fds[0] == HWM_SA_PLANE_ON_STREAM ? hwm_sa_plane_stream : hwm_sa_plane_pending_fds[0];
    long long deadline = hwm_sa_plane_pending_deadlines[0];
    /* Collected after the clock slept, the reply has long been waiting: its
     * deadline passing meanwhile says nothing about the helper. Still look. */
    long long now = hwm_sa_monotonic_ms();
    if (now >= 0 && deadline <= now) deadline = now + 1;
    unsigned char acknowledgement = 0;
    int arrived = hwm_sa_try_receive_byte(fd, &acknowledgement);
    bool received = arrived > 0 || (arrived < 0 && hwm_sa_receive_byte(fd, &acknowledgement, deadline));
    hwm_sa_plane_retire_oldest(received, acknowledgement, hwm_sa_monotonic_ms()-now);
}
/* Read the replies that have already arrived, without waiting for the rest. */
static void hwm_sa_plane_reap(void)
{
    while (hwm_sa_plane_pending_count > 0) {
        unsigned char acknowledgement = 0;
        int fd = hwm_sa_plane_pending_fds[0] == HWM_SA_PLANE_ON_STREAM ? hwm_sa_plane_stream : hwm_sa_plane_pending_fds[0];
        int arrived = hwm_sa_try_receive_byte(fd, &acknowledgement);
        // A reply, or the helper closing the socket without one.
        if (arrived >= 0) { hwm_sa_plane_retire_oldest(arrived > 0, acknowledgement, 0); continue; }
        long long now = hwm_sa_monotonic_ms();
        if (!(now >= 0 && hwm_sa_plane_pending_deadlines[0] <= now)) return;
        hwm_sa_plane_collect_oldest();
    }
}
/* Wait for every outstanding reply. False if any frame was refused or lost. */
static bool hwm_sa_plane_settle(void)
{
    while (hwm_sa_plane_pending_count > 0) hwm_sa_plane_collect_oldest();
    bool success = !hwm_sa_plane_pending_failed;
    hwm_sa_plane_pending_failed = false;
    return success;
}

/* Wait for the frames submitted with scripting_addition_batch_end_deferred,
 * and apply any records a frame held back, so that what WindowServer is
 * asked next reflects everything the manager has drawn. */
bool scripting_addition_settle(void)
{
    bool settled = hwm_sa_plane_settle();
    if (!hwm_sa_plane_carried) return settled;
    if (hwm_sa_batch_depth > 0 && hwm_sa_batch_barrier) hwm_sa_batch_barrier();
    return hwm_sa_plane_flush() && settled;
}

void scripting_addition_batch_begin(void)
{
    ++hwm_sa_batch_depth;
}

void scripting_addition_batch_set_barrier(void (*barrier)(void))
{
    hwm_sa_batch_barrier=barrier;
}

// Wait until everything queued so far has been applied, leaving the batch open.
bool scripting_addition_batch_flush(void)
{
    if(hwm_sa_batch_depth>0 && hwm_sa_batch_barrier) hwm_sa_batch_barrier();
    bool settled = hwm_sa_plane_settle();
    return hwm_sa_plane_flush() && hwm_sa_commands_flush() && settled;
}

bool scripting_addition_batch_end(void)
{
    if (hwm_sa_batch_depth > 0) --hwm_sa_batch_depth;
    return hwm_sa_batch_depth > 0 ? true : scripting_addition_batch_flush();
}

/* As batch_end, but a closing batch of transforms alone is handed over without
 * waiting for its reply. The result covers the previous deferred packet and
 * the hand-over of this one; scripting_addition_settle collects the rest. */
bool scripting_addition_batch_end_deferred(void)
{
    if (hwm_sa_batch_depth > 1) { --hwm_sa_batch_depth; return true; }
    if (hwm_sa_batch_depth > 0) --hwm_sa_batch_depth;
    // Replies that have arrived are read now; those still to come are not waited for.
    hwm_sa_plane_reap();
    bool settled = !hwm_sa_plane_pending_failed;
    hwm_sa_plane_pending_failed = false;
    if (!hwm_sa_commands_flush()) { hwm_sa_plane_transform_count = 0; hwm_sa_plane_carried = 0; return false; }
    hwm_sa_plane_defer = true;
    bool sent = hwm_sa_plane_flush();
    hwm_sa_plane_defer = false;
    return sent && settled;
}

static bool scripting_addition_send_bytes(char *bytes, int length)
{
    if (length <= 0) return false;
    if(hwm_sa_batch_depth>0 && hwm_sa_batch_barrier) hwm_sa_batch_barrier();
    /* An ordinary command following transforms must not overtake their
     * absolute transaction on the helper socket. */
    if (!hwm_sa_plane_settle() || !hwm_sa_plane_flush()) return false;
    if (hwm_sa_batch_depth > 0) return hwm_sa_pipeline_send(&hwm_sa_pipeline, g_sa_socket_file, bytes, (size_t) length, HWM_SA_TIMEOUT_MS);
    long long began = hwm_sa_monotonic_ms();
    bool sent = hwm_sa_send(g_sa_socket_file, bytes, (size_t) length, HWM_SA_TIMEOUT_MS);
    hwm_sa_command_waited(began);
    return sent;
}

/* The plane payload replies with one byte: 1 after its single absolute
 * transform transaction is submitted, 0 for malformed input or failure to
 * create the transaction. Unlike legacy commands, this makes backend failure observable. */
static bool hwm_sa_plane_deliver(const unsigned char *bytes, size_t length, bool defer, long long start);
static bool hwm_sa_plane_send(const unsigned char *bytes, size_t length, bool defer)
{
    hwm_sa_plane_held = false;
    if (defer) {
        hwm_sa_plane_reap();
        if (hwm_sa_plane_pending_count >= HWM_SA_PLANE_IN_FLIGHT) { ++hwm_sa_frames_held; hwm_sa_plane_held = true; return true; }
    } else if (!hwm_sa_plane_settle()) return false;
    long long start = hwm_sa_monotonic_ms();
    bool delivered = hwm_sa_plane_deliver(bytes, length, defer, start);
    hwm_sa_command_waited(start);
    return delivered;
}
/* Connects if need be and sends; without defer, also waits for the reply. */
static bool hwm_sa_plane_deliver(const unsigned char *bytes, size_t length, bool defer, long long start)
{
    if (!bytes || !length || start < 0 || start > LLONG_MAX - HWM_SA_TIMEOUT_MS) return false;
    long long deadline = start + HWM_SA_TIMEOUT_MS;
    int stream = hwm_sa_plane_stream_open(deadline);
    if (stream >= 0) {
        if (hwm_sa_send_all(stream, bytes, length, deadline)) {
            ++hwm_sa_frames_sent;
            if (defer) {
                hwm_sa_plane_pending_fds[hwm_sa_plane_pending_count] = HWM_SA_PLANE_ON_STREAM;
                hwm_sa_plane_pending_deadlines[hwm_sa_plane_pending_count++] = deadline;
                return true;
            }
            unsigned char acknowledgement = 0;
            if (hwm_sa_receive_byte(stream, &acknowledgement, deadline)) return acknowledgement == 1;
            hwm_sa_plane_stream_close();
            return false;
        }
        /* Closed by a Dock that restarted, or backed up past the deadline:
         * this frame goes on a connection of its own. */
        hwm_sa_plane_stream_close();
    }
    int fd = hwm_sa_connect(g_sa_socket_file, deadline);
    if (fd < 0) return false;
    bool success = hwm_sa_send_all(fd, bytes, length, deadline);
    if(success) ++hwm_sa_frames_sent;
    if (success && defer) {
        hwm_sa_plane_pending_fds[hwm_sa_plane_pending_count] = fd;
        hwm_sa_plane_pending_deadlines[hwm_sa_plane_pending_count++] = deadline;
        return true;
    }
    unsigned char acknowledgement = 0;
    if (success) success = hwm_sa_receive_byte(fd, &acknowledgement, deadline) && acknowledgement == 1;
    close(fd);
    return success;
}

/* Input-shape packets are intentionally unbatched: each is a 500ms lease and
 * needs its ACK before the caller can rely on the native hit target. */
static bool hwm_sa_input_shape_send(const unsigned char *bytes, size_t length)
{
    if (!bytes || !length || length > INT16_MAX) return false;
    unsigned char wire[SA_SOCKET_BUFF_LEN];
    if (!hwm_input_shape_wire_encode(wire, sizeof(wire), bytes, length)) return false;
    return hwm_sa_plane_send(wire, length + sizeof(int16_t), false);
}

static bool hwm_sa_plane_flush(void)
{
    if (!hwm_sa_plane_transform_count) return true;
    /* All earlier ordinary commands must reach Dock before an absolute
     * compositor transaction is committed. */
    if (!hwm_sa_commands_flush()) {
        hwm_sa_plane_transform_count = 0; hwm_sa_plane_carried = 0;
        return false;
    }
    while (hwm_sa_plane_transform_count) {
        uint16_t count = hwm_sa_plane_transform_count;
        unsigned char bytes[SA_SOCKET_BUFF_LEN];
        size_t payload_length = 0;
        if (!hwm_plane_transform_packet_encode(bytes + sizeof(int16_t), sizeof(bytes) - sizeof(int16_t),
                                               hwm_sa_plane_transforms, count, &payload_length) ||
            payload_length > INT16_MAX) {
            hwm_sa_plane_transform_count = 0; hwm_sa_plane_carried = 0;
            return false;
        }
        int16_t wire_length = (int16_t) payload_length;
        memcpy(bytes, &wire_length, sizeof(wire_length));
        if (!hwm_sa_plane_send(bytes, payload_length + sizeof(wire_length), hwm_sa_plane_defer)) {
            hwm_sa_plane_transform_count = 0; hwm_sa_plane_carried = 0;
            return false;
        }
        // The helper is behind: these records go with the next frame instead.
        if (hwm_sa_plane_held) { hwm_sa_plane_carried = count; return true; }
        hwm_sa_plane_transform_count = 0; hwm_sa_plane_carried = 0;
    }
    return true;
}

/* Queue one record for the frame's transaction. A record carried over from
 * a frame the helper was not ready for is replaced by a newer one for the
 * same window and kind: only the latest placement matters. */
static bool hwm_sa_plane_queue(HwmPlaneTransform transform)
{
    // Native moves and projections write the same position. Match the
    // last carried write, including when a window changed placement mode
    // at the menu bar. Alpha and document remain independent records.
    uint16_t carried = hwm_sa_plane_carried;
    if (carried > hwm_sa_plane_transform_count) carried = hwm_sa_plane_transform_count;
    while (carried) {
        uint16_t index = --carried;
        if ((hwm_sa_plane_transforms[index].wid ^ transform.wid) & ~HWM_PLANE_TRANSFORM_NATIVE) continue;
        hwm_sa_plane_transforms[index] = transform;
        return hwm_sa_batch_depth > 0 || hwm_sa_plane_flush();
    }
    if (hwm_sa_plane_transform_count == SA_PLANE_TRANSFORM_MAX_RECORDS) {
        if(hwm_sa_batch_barrier) hwm_sa_batch_barrier();
        if(!hwm_sa_plane_flush()) return false;
    }
    hwm_sa_plane_transforms[hwm_sa_plane_transform_count++] = transform;
    return hwm_sa_batch_depth > 0 || hwm_sa_plane_flush();
}

bool scripting_addition_plane_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_PLANE_TRANSFORM);
}

bool scripting_addition_plane_native_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_PLANE_NATIVE);
}

bool scripting_addition_plane_alpha_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_PLANE_ALPHA);
}

bool scripting_addition_ordered_fade_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_ORDERED_FADE);
}

bool scripting_addition_plane_document_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_PLANE_DOCUMENT);
}

/* Joins the frame's compositor transaction, like an immediate alpha. */
bool scripting_addition_set_document(uint32_t wid, bool document)
{
    if (!wid || (wid & HWM_PLANE_TRANSFORM_FLAGS) || !scripting_addition_plane_document_supported()) return false;
    HwmPlaneTransform transform = { wid | HWM_PLANE_TRANSFORM_DOCUMENT, document ? 1 : 0, 0, 1, 1 };
    return hwm_plane_transform_valid(transform) && hwm_sa_plane_queue(transform);
}

bool scripting_addition_input_shape_supported(void)
{
    return hwm_sa_capabilities_known && (hwm_sa_capabilities & OSAX_ATTRIB_INPUT_SHAPE);
}

bool scripting_addition_set_input_shape(uint32_t wid, CGRect local_rect)
{
    unsigned char bytes[HWM_INPUT_SHAPE_PACKET_SET_BYTES];
    HwmInputShapeRequest request = { wid, local_rect };
    if (!scripting_addition_input_shape_supported() || !hwm_input_shape_packet_encode(bytes, sizeof(bytes), &request)) return false;
    /* Unknown/old helpers leave the capability clear and return false here;
     * callers retain their existing no-input-shape fallback. */
    if (hwm_sa_batch_depth > 0 && hwm_sa_batch_barrier) hwm_sa_batch_barrier();
    /* Drain ordinary commands and queued transforms before this unbatched
     * lease command opens a separate ACK socket. */
    if (!hwm_sa_commands_flush() || !hwm_sa_plane_flush()) return false;
    return hwm_sa_input_shape_send(bytes, sizeof(bytes));
}

bool scripting_addition_clear_input_shape(void)
{
    unsigned char bytes[HWM_INPUT_SHAPE_PACKET_CLEAR_BYTES];
    if (!scripting_addition_input_shape_supported() || !hwm_input_shape_packet_encode_clear(bytes, sizeof(bytes))) return false;
    if (hwm_sa_batch_depth > 0 && hwm_sa_batch_barrier) hwm_sa_batch_barrier();
    if (!hwm_sa_commands_flush() || !hwm_sa_plane_flush()) return false;
    return hwm_sa_input_shape_send(bytes, sizeof(bytes));
}

bool scripting_addition_set_plane_transform_xy(uint32_t wid, double x, double y, double scale_x, double scale_y)
{
    if (!scripting_addition_plane_supported() || !wid || (wid & HWM_PLANE_TRANSFORM_FLAGS) || !isfinite(scale_x) || scale_x <= 0 ||
        !isfinite(scale_y) || scale_y <= 0) return false;
    if (isnan(x) || isnan(y)) {
        CGRect native = CGRectNull;
        if (!(isnan(x) && isnan(y)) || scale_x != 1 || scale_y != 1 ||
            SLSGetWindowBounds(SLSMainConnectionID(), wid, &native) != kCGErrorSuccess ||
            !isfinite(native.origin.x) || !isfinite(native.origin.y)) return false;
        x = native.origin.x;
        y = native.origin.y;
    } else if (scale_x == 1 && scale_y == 1) {
        /* The deployed protocol reserves exactly (1,1) at the native origin
         * for an explicit reset (the NAN,NAN branch above). A live projection
         * can pass through that point during a grab. Encode its width one
         * double step below unity so even older helpers keep the bounds locked.
         * The difference is below a pixel for any supported desktop size. */
        scale_x = nextafter(1.0, 0.0);
    }
    HwmPlaneTransform transform = { wid, x, y, scale_x, scale_y };
    if (!hwm_plane_transform_valid(transform)) return false;
    return hwm_sa_plane_queue(transform);
}

bool scripting_addition_set_plane_transform(uint32_t wid, double x, double y, double scale)
{
    return scripting_addition_set_plane_transform_xy(wid, x, y, scale, scale);
}

/* Move the native frame within the frame's plane transaction. */
bool scripting_addition_set_plane_native(uint32_t wid, double x, double y)
{
    if (!scripting_addition_plane_native_supported() || !wid || (wid & HWM_PLANE_TRANSFORM_FLAGS)) return false;
    HwmPlaneTransform transform = { wid | HWM_PLANE_TRANSFORM_NATIVE, x, y, 1, 1 };
    if (!hwm_plane_transform_valid(transform)) return false;
    return hwm_sa_plane_queue(transform);
}


bool scripting_addition_focus_space(uint64_t sid)
{
    if (hwm_sa_capabilities_known && !(hwm_sa_capabilities & OSAX_ATTRIB_DOCK_SPACES)) return false;
    sa_payload_init();
    pack(sid);
    return sa_payload_send(SA_OPCODE_SPACE_FOCUS);
}

bool scripting_addition_create_space(uint64_t sid)
{
    sa_payload_init();
    pack(sid);
    return sa_payload_send(SA_OPCODE_SPACE_CREATE);
}

bool scripting_addition_destroy_space(uint64_t sid)
{
    sa_payload_init();
    pack(sid);
    return sa_payload_send(SA_OPCODE_SPACE_DESTROY);
}

bool scripting_addition_move_space_to_display(uint64_t src_sid, uint64_t dst_sid, uint64_t src_prev_sid, bool focus)
{
    sa_payload_init();
    pack(src_sid);
    pack(dst_sid);
    pack(src_prev_sid);
    pack(focus);
    return sa_payload_send(SA_OPCODE_SPACE_MOVE);
}

bool scripting_addition_move_space_after_space(uint64_t src_sid, uint64_t dst_sid, bool focus)
{
    uint64_t dummy_sid = 0;
    sa_payload_init();
    pack(src_sid);
    pack(dst_sid);
    pack(dummy_sid);
    pack(focus);
    return sa_payload_send(SA_OPCODE_SPACE_MOVE);
}

bool scripting_addition_move_window(uint32_t wid, int x, int y)
{
    sa_payload_init();
    pack(wid);
    pack(x);
    pack(y);
    return sa_payload_send(SA_OPCODE_WINDOW_MOVE);
}

bool scripting_addition_set_opacity(uint32_t wid, float opacity, float duration)
{
    // Older workers could write after a later hide or reveal. The manager
    // samples tile fades itself on those helpers. Other alpha changes take
    // effect immediately without starting an uncancellable worker.
    if (!scripting_addition_ordered_fade_supported()) duration = 0;
    /* An immediate change joins the frame's compositor transaction, so it
     * lands together with the movement queued beside it. */
    if (duration <= 0.0f && wid && !(wid & HWM_PLANE_TRANSFORM_FLAGS) && scripting_addition_plane_alpha_supported()) {
        HwmPlaneTransform transform = { wid | HWM_PLANE_TRANSFORM_ALPHA, opacity, 0, 1, 1 };
        if (hwm_plane_transform_valid(transform)) return hwm_sa_plane_queue(transform);
    }
    sa_payload_init();
    pack(wid);
    pack(opacity);
    pack(duration);
    return sa_payload_send(duration > 0.0f ? SA_OPCODE_WINDOW_OPACITY_FADE : SA_OPCODE_WINDOW_OPACITY);
}

/* Every focus change sets its window's layer, a command that waits for
 * Dock's reply. Hover hands focus back and forth across the same few
 * windows: a layer this process set moments ago is not set again. Every
 * layer change goes through here, so the record cannot go stale by our own
 * hand; it is forgotten after two seconds and whenever the helper reconnects. */
struct sa_recent_layer { uint32_t wid; int layer; long long time; };
static struct sa_recent_layer sa_recent_layers[16];
static unsigned sa_recent_layer_next;
static void sa_recent_layers_forget(void) { memset(sa_recent_layers, 0, sizeof(sa_recent_layers)); }
bool scripting_addition_set_layer(uint32_t wid, int layer)
{
    long long now = hwm_sa_monotonic_ms();
    struct sa_recent_layer *recent = NULL;
    for (int i = 0; i < 16; ++i) if (sa_recent_layers[i].wid == wid) { recent = &sa_recent_layers[i]; break; }
    if (recent && recent->layer == layer && now >= 0 && now - recent->time < 2000) return true;
    if (recent) recent->wid = 0;
    sa_payload_init();
    pack(wid);
    pack(layer);
    bool result = (sa_payload_send(SA_OPCODE_WINDOW_LAYER));
    if (result && wid && now >= 0) sa_recent_layers[sa_recent_layer_next++ % 16] = (struct sa_recent_layer) { wid, layer, now };
    return result;
}

bool scripting_addition_set_sticky(uint32_t wid, bool sticky)
{
    sa_payload_init();
    pack(wid);
    pack(sticky);
    return sa_payload_send(SA_OPCODE_WINDOW_STICKY);
}

bool scripting_addition_set_shadow(uint32_t wid, bool shadow)
{
    sa_payload_init();
    pack(wid);
    pack(shadow);
    return sa_payload_send(SA_OPCODE_WINDOW_SHADOW);
}

bool scripting_addition_focus_window(uint32_t wid)
{
    sa_payload_init();
    pack(wid);
    return sa_payload_send(SA_OPCODE_WINDOW_FOCUS);
}

bool scripting_addition_scale_window(uint32_t wid, float x, float y, float w, float h)
{
    sa_payload_init();
    pack(wid);
    pack(x);
    pack(y);
    pack(w);
    pack(h);
    return sa_payload_send(SA_OPCODE_WINDOW_SCALE);
}


bool scripting_addition_swap_window_proxy_in(struct window_animation *animation_list, int animation_count)
{
    uint32_t dummy_wid = 0;
    sa_payload_init();
    pack(animation_count);
    for (int i = 0; i < animation_count; ++i) {
        if (__atomic_load_n(&animation_list[i].skip, __ATOMIC_RELAXED)) {
            pack(dummy_wid);
        } else {
            pack(animation_list[i].wid);
            pack(animation_list[i].proxy.id);
        }
    }
    return sa_payload_send(SA_OPCODE_WINDOW_SWAP_PROXY_IN);
}

bool scripting_addition_swap_window_proxy_out(struct window_animation *animation_list, int animation_count)
{
    uint32_t dummy_wid = 0;
    sa_payload_init();
    pack(animation_count);
    for (int i = 0; i < animation_count; ++i) {
        if (__atomic_load_n(&animation_list[i].skip, __ATOMIC_RELAXED)) {
            pack(dummy_wid);
        } else {
            pack(animation_list[i].wid);
            pack(animation_list[i].proxy.id);
        }
    }
    return sa_payload_send(SA_OPCODE_WINDOW_SWAP_PROXY_OUT);
}

bool scripting_addition_order_window(uint32_t a_wid, int order, uint32_t b_wid)
{
    sa_payload_init();
    pack(a_wid);
    pack(order);
    pack(b_wid);
    return sa_payload_send(SA_OPCODE_WINDOW_ORDER);
}

extern int g_connection;
bool scripting_addition_order_window_in(uint32_t *window_list, int window_count)
{
    uint32_t dummy_wid = 0;
    uint8_t ordered_in = 0;

    sa_payload_init();
    pack(window_count);
    for (int i = 0; i < window_count; ++i) {
        SLSWindowIsOrderedIn(g_connection, window_list[i], &ordered_in);
        if (ordered_in) {
            pack(dummy_wid);
        } else {
            pack(window_list[i]);
        }
    }
    return sa_payload_send(SA_OPCODE_WINDOW_ORDER_IN);
}

bool scripting_addition_move_window_list_to_space(uint64_t sid, uint32_t *window_list, int window_count)
{
    sa_payload_init();
    pack(sid);
    pack(window_count);
    for (int i = 0; i < window_count; ++i) {
        pack(window_list[i]);
    }
    return sa_payload_send(SA_OPCODE_WINDOW_LIST_TO_SPACE);
}

bool scripting_addition_move_window_to_space(uint64_t sid, uint32_t wid)
{
    sa_payload_init();
    pack(sid);
    pack(wid);
    return sa_payload_send(SA_OPCODE_WINDOW_TO_SPACE);
}

#undef sa_payload_init
#undef pack
#undef sa_payload_send
