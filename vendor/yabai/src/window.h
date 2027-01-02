#ifndef WINDOW_H
#define WINDOW_H

const CFStringRef kAXFullscreenAttribute = CFSTR("AXFullScreen");

#define AX_WINDOW_MINIMIZED_INDEX      0
#define AX_WINDOW_DEMINIMIZED_INDEX    1
#define AX_WINDOW_DESTROYED_INDEX      2

#define AX_WINDOW_DESTROYED      (1 << AX_WINDOW_DESTROYED_INDEX)
#define AX_WINDOW_MINIMIZED      (1 << AX_WINDOW_MINIMIZED_INDEX)
#define AX_WINDOW_DEMINIMIZED    (1 << AX_WINDOW_DEMINIMIZED_INDEX)
#define AX_WINDOW_ALL            (AX_WINDOW_DESTROYED |\
                                  AX_WINDOW_MINIMIZED |\
                                  AX_WINDOW_DEMINIMIZED)

static const char *ax_window_notification_str[] =
{
    [AX_WINDOW_DESTROYED_INDEX]      = "kAXUIElementDestroyedNotification",
    [AX_WINDOW_MINIMIZED_INDEX]      = "kAXWindowMiniaturizedNotification",
    [AX_WINDOW_DEMINIMIZED_INDEX]    = "kAXWindowDeminiaturizedNotification"
};

static CFStringRef ax_window_notification[] =
{
    [AX_WINDOW_DESTROYED_INDEX]      = kAXUIElementDestroyedNotification,
    [AX_WINDOW_MINIMIZED_INDEX]      = kAXWindowMiniaturizedNotification,
    [AX_WINDOW_DEMINIMIZED_INDEX]    = kAXWindowDeminiaturizedNotification
};

#define WINDOW_PROPERTY_LIST \
    WINDOW_PROPERTY_ENTRY("id",                   WINDOW_PROPERTY_ID,                  0x000000001) \
    WINDOW_PROPERTY_ENTRY("pid",                  WINDOW_PROPERTY_PID,                 0x000000002) \
    WINDOW_PROPERTY_ENTRY("app",                  WINDOW_PROPERTY_APP,                 0x000000004) \
    WINDOW_PROPERTY_ENTRY("title",                WINDOW_PROPERTY_TITLE,               0x000000008) \
    WINDOW_PROPERTY_ENTRY("scratchpad",           WINDOW_PROPERTY_SCRATCHPAD,          0x000000010) \
    WINDOW_PROPERTY_ENTRY("frame",                WINDOW_PROPERTY_FRAME,               0x000000020) \
    WINDOW_PROPERTY_ENTRY("role",                 WINDOW_PROPERTY_ROLE,                0x000000040) \
    WINDOW_PROPERTY_ENTRY("subrole",              WINDOW_PROPERTY_SUBROLE,             0x000000080) \
    WINDOW_PROPERTY_ENTRY("root-window",          WINDOW_PROPERTY_ROOT_WINDOW,         0x000000100) \
    WINDOW_PROPERTY_ENTRY("display",              WINDOW_PROPERTY_DISPLAY,             0x000000200) \
    WINDOW_PROPERTY_ENTRY("space",                WINDOW_PROPERTY_SPACE,               0x000000400) \
    WINDOW_PROPERTY_ENTRY("level",                WINDOW_PROPERTY_LEVEL,               0x000000800) \
    WINDOW_PROPERTY_ENTRY("sub-level",            WINDOW_PROPERTY_SUB_LEVEL,           0x000001000) \
    WINDOW_PROPERTY_ENTRY("layer",                WINDOW_PROPERTY_LAYER,               0x000002000) \
    WINDOW_PROPERTY_ENTRY("sub-layer",            WINDOW_PROPERTY_SUB_LAYER,           0x000004000) \
    WINDOW_PROPERTY_ENTRY("opacity",              WINDOW_PROPERTY_OPACITY,             0x000008000) \
    WINDOW_PROPERTY_ENTRY("split-type",           WINDOW_PROPERTY_SPLIT_TYPE,          0x000010000) \
    WINDOW_PROPERTY_ENTRY("split-child",          WINDOW_PROPERTY_SPLIT_CHILD,         0x000020000) \
    WINDOW_PROPERTY_ENTRY("stack-index",          WINDOW_PROPERTY_STACK_INDEX,         0x000040000) \
    WINDOW_PROPERTY_ENTRY("can-move",             WINDOW_PROPERTY_CAN_MOVE,            0x000080000) \
    WINDOW_PROPERTY_ENTRY("can-resize",           WINDOW_PROPERTY_CAN_RESIZE,          0x000100000) \
    WINDOW_PROPERTY_ENTRY("has-focus",            WINDOW_PROPERTY_HAS_FOCUS,           0x000200000) \
    WINDOW_PROPERTY_ENTRY("has-shadow",           WINDOW_PROPERTY_HAS_SHADOW,          0x000400000) \
    WINDOW_PROPERTY_ENTRY("has-parent-zoom",      WINDOW_PROPERTY_HAS_PARENT_ZOOM,     0x000800000) \
    WINDOW_PROPERTY_ENTRY("has-fullscreen-zoom",  WINDOW_PROPERTY_HAS_FULLSCREEN_ZOOM, 0x001000000) \
    WINDOW_PROPERTY_ENTRY("has-ax-reference",     WINDOW_PROPERTY_HAS_AX_REFERENCE,    0x002000000) \
    WINDOW_PROPERTY_ENTRY("is-native-fullscreen", WINDOW_PROPERTY_IS_FULLSCREEN,       0x004000000) \
    WINDOW_PROPERTY_ENTRY("is-visible",           WINDOW_PROPERTY_IS_VISIBLE,          0x008000000) \
    WINDOW_PROPERTY_ENTRY("is-minimized",         WINDOW_PROPERTY_IS_MINIMIZED,        0x010000000) \
    WINDOW_PROPERTY_ENTRY("is-hidden",            WINDOW_PROPERTY_IS_HIDDEN,           0x020000000) \
    WINDOW_PROPERTY_ENTRY("is-floating",          WINDOW_PROPERTY_IS_FLOATING,         0x040000000) \
    WINDOW_PROPERTY_ENTRY("is-sticky",            WINDOW_PROPERTY_IS_STICKY,           0x080000000) \
    WINDOW_PROPERTY_ENTRY("is-grabbed",           WINDOW_PROPERTY_IS_GRABBED,          0x100000000)

enum window_property
{
#define WINDOW_PROPERTY_ENTRY(n, p, v) p = v,
    WINDOW_PROPERTY_LIST
#undef WINDOW_PROPERTY_ENTRY
};

static uint64_t window_property_val[] =
{
#define WINDOW_PROPERTY_ENTRY(n, p, v) p,
    WINDOW_PROPERTY_LIST
#undef WINDOW_PROPERTY_ENTRY
};

static char *window_property_str[] =
{
#define WINDOW_PROPERTY_ENTRY(n, p, v) n,
    WINDOW_PROPERTY_LIST
#undef WINDOW_PROPERTY_ENTRY
};

struct window
{
    struct application *application;
    AXUIElementRef ref;
    uint32_t id;
    uint32_t *volatile id_ptr;
    CFStringRef role;
    CFStringRef subrole;
    CFStringRef title;
    bool title_stale; /* the application reported a new title that has not been fetched yet */
    CGRect frame;
    CGRect windowed_frame;
    bool is_root;
    bool is_child;   /* attached to a parent window in WindowServer */
    bool is_modal;   /* AXModal when it was created */
    bool is_eligible;
    uint64_t admit_since; /* read_os_timer() when admission was first armed (WINDOW_ADMIT) */
    bool admit_float;     /* floated by default as it appeared; decided again for WINDOW_ADMIT_FLOAT_MS */
    bool admit_unread;    /* its application did not say what it is as it appeared (window_create) */
    bool admit_rereading; /* asked again (ax_window_reread); WINDOW_REREAD not handled yet */
    uint8_t notification;
    uint8_t rule_flags;
    uint8_t flags;
    float opacity;
    int layer;
    char *scratchpad;
    double strip_width, strip_saved_width, strip_world_x, strip_from_x, strip_from_width, strip_start;
    uint64_t strip_column;
    double strip_min_width;
    CGSize strip_display_preferred, strip_display_fitted;
    uint32_t strip_rule_anchor;
    double strip_weight,strip_world_y,strip_from_y,strip_height,strip_from_height;
    CGRect strip_float_restore;
    CGRect strip_float_from, strip_float_target, strip_float_last;
    double strip_float_start;
    bool strip_float_animating;
    double strip_close_start;
    float strip_close_alpha;
    double strip_close_restore_at; /* when a close request still unanswered gets its opacity back */
    double strip_reveal_suspect_at; /* when the sweep first found it marked hidden where the camera shows it; 0 for never */
    double strip_alpha_suspect_at; /* when the sweep first found it transparent while it should show; 0 for never */
    bool strip_close_pending;
    bool strip_float_full,strip_ordered_out;
    /* In native fullscreen on a Space of its own. Its tile left the plane and
     * strip_fullscreen_world keeps the world rect it returns to. */
    bool strip_fullscreen_away;
    CGRect strip_fullscreen_world;
    /* A display-sized frame waiting to be asked about (strip_fullscreen_probe),
     * and the last such size the application said was not fullscreen. */
    bool strip_fullscreen_probe;
    CGSize strip_fullscreen_checked;
    /* A secondary window following its owner tile (plane_satellite.m): the
     * offset from the owner's world origin, where it was last drawn and at
     * what scale, and whether AppKit has been given that frame. */
    uint32_t strip_owner;
    CGPoint strip_owner_delta, strip_sat_shown;
    double strip_sat_scale, strip_sat_moved;
    bool strip_sat_synced;
    uint8_t strip_sat_failures;
    CGRect strip_last_frame;
    double strip_last_offset;
    double strip_last_camera_y;
    double strip_last_plane_scale;
    bool strip_initialized, strip_full_width, strip_offscreen;
    double strip_native_resize_until;
    unsigned int strip_native_resize_events;
    bool strip_size_pending;
    bool strip_native_resize_pending,strip_native_move_pending,strip_native_move_confirmed,strip_transform_dirty;
    bool strip_size_confirmed;
    double strip_size_sent_at;
    CGRect strip_original_frame;
    uint64_t strip_original_space;
    int strip_original_layer;
    bool strip_remembered;
    double strip_vel_x, strip_vel_y, strip_vel_width, strip_vel_height;
    bool strip_plane_scaled, strip_placed;
    bool strip_close_ghost; /* vacated its place in the strip while it fades out */
    double strip_ghost_time;
    float strip_alpha; /* opacity Tana last requested; 0 means untouched */
    double strip_fade_start, strip_fade_duration;
    uint64_t strip_fade_delivery;
    float strip_fade_from, strip_fade_to;
    CGRect strip_float_saved;
    int strip_shelf;          /* which stacked strip the window lives on */
    double strip_last_shift;  /* retained for legacy shelf floats */
    double strip_added;       /* when Tana first saw the window */
    uint64_t strip_launch_space; /* bound once, retained through asynchronous admission */
    uint32_t strip_launch_display;
    uint32_t strip_launch_opener;
    pid_t strip_launch_opener_pid;
    double strip_launch_opener_added;
    CGPoint strip_launch_camera;
    bool strip_launch_camera_valid;
    float strip_rule_alpha;   /* opacity fixed by a rule; 0 means none */
    bool strip_no_border, strip_sticky, strip_attention, strip_ruled, strip_rule_waiting;
    CGRect strip_float_home;  /* resting place of a float carried off with its strip */
    bool strip_float_homed;
    double strip_native_verified_at;
    uint64_t strip_native_verified_epoch;
    CGPoint strip_server_moved; /* last WindowServer move past AppKit's menu-bar clamp */
    int strip_native_failures; /* native placements that failed since the camera last moved */
    bool strip_native_riding;  /* at 100% in motion: the native frame itself follows the camera */
    bool strip_undocumented;   /* Tana2D took its document tag while it lies under the menu bar */
    uint32_t strip_plane_display; /* display of the plane its world position is on (plane_displays.m); 0 unknown */
    double strip_plane_pinned;    /* when it was last sent back to its plane's desktop */
    bool strip_plane_carried;     /* just carried onto this plane: its first frame there is projected afresh */
};

enum window_flag
{
    WINDOW_SHADOW     = 0x01,
    WINDOW_FULLSCREEN = 0x02,
    WINDOW_MINIMIZE   = 0x04,
    WINDOW_FLOAT      = 0x08,
    WINDOW_STICKY     = 0x10,
    WINDOW_WINDOWED   = 0x20,
    WINDOW_MOVABLE    = 0x40,
    WINDOW_RESIZABLE  = 0x80
};

enum window_rule_flag
{
    WINDOW_RULE_MANAGED    = 0x01,
    WINDOW_RULE_FULLSCREEN = 0x02,
    WINDOW_RULE_MFF        = 0x04,
    WINDOW_RULE_MFF_VALUE  = 0x08
};

static inline bool window_check_flag(struct window *w, enum window_flag x) { return w->flags & x; }
static inline void window_clear_flag(struct window *w, enum window_flag x) { w->flags &= ~x; }
static inline void window_set_flag(struct window *w, enum window_flag x) { w->flags |= x; }

static inline bool window_check_rule_flag(struct window *w, enum window_rule_flag x) { return w->rule_flags & x; }
static inline void window_clear_rule_flag(struct window *w, enum window_rule_flag x) { w->rule_flags &= ~x; }
static inline void window_set_rule_flag(struct window *w, enum window_rule_flag x) { w->rule_flags |= x; }

CFStringRef window_display_uuid(uint32_t wid);
uint32_t window_display_id(uint32_t wid);
uint64_t window_space(uint32_t wid);
uint64_t *window_space_list(uint32_t wid, int *count);
void window_unknown_serialize(FILE *rsp, uint32_t wid, uint64_t flags);
void window_serialize(FILE *rsp, struct window *window, uint64_t flags);
char *window_property_title_ts(uint32_t wid);
char *window_title_ts(struct window *window);
CFStringRef window_title(struct window *window);
bool window_shadow(uint32_t wid);
float window_opacity(uint32_t wid);
uint32_t window_parent(uint32_t wid);
int window_level(uint32_t wid);
int window_sub_level(uint32_t wid);
uint64_t window_tags(uint32_t wid);
bool window_is_sticky(uint32_t wid);
CGPoint window_ax_origin(struct window *window);
CGRect window_ax_frame(struct window *window);
CFStringRef window_ax_role(struct window *window);
CFStringRef window_role(struct window *window);
char *window_role_ts(struct window *window);
CFStringRef window_ax_subrole(struct window *window);
CFStringRef window_subrole(struct window *window);
char *window_subrole_ts(struct window *window);
bool window_ax_can_move(struct window *window);
bool window_can_move(struct window *window);
bool window_ax_can_resize(struct window *window);
bool window_can_resize(struct window *window);
bool window_can_minimize(struct window *window);
bool window_is_undersized(struct window *window);
bool window_is_fullscreen(struct window *window);
bool window_is_real(struct window *window);
bool window_is_standard(struct window *window);
bool window_has_window_role(struct window *window);
bool window_is_dialog(struct window *window);
bool window_has_transient_role(struct window *window);
void window_refresh_admission(struct window *window, bool modal);
bool ax_element_is_modal(AXUIElementRef element);
bool window_level_is_standard(struct window *window);
bool window_is_unknown(struct window *window);
/* Seconds window_create and window_observe wait for a new window's
 * application on the frame thread. Long enough for one drawing its first
 * frame (64 ms seen), not for one starting up: what that does not answer is
 * asked again (window->admit_unread, the adoption sweep). */
#define WINDOW_CREATE_TIMEOUT 0.1f
bool window_observe(struct window *window);
void window_unobserve(struct window *window);
struct window *window_create(struct application *application, AXUIElementRef window_ref, uint32_t window_id);
void window_destroy(struct window *window);
// Unobserves and destroys a window that has gone; never waits long on a busy application.
void window_release(struct window *window);
// Frees windows parked by window_release whose application has answered or quit.
void window_release_parked(void);

#endif
