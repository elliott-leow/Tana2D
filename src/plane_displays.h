#ifndef TANA_PLANE_DISPLAYS_H
#define TANA_PLANE_DISPLAYS_H

/* One plane per display. With "Displays have separate Spaces" (the macOS
 * default) every display shows a desktop of its own, and each of those
 * desktops is a plane with its own windows and its own camera. The plane
 * under the pointer is live: gestures, shortcuts, hover and new windows act
 * on it. The others rest exactly as they were last drawn, their camera kept
 * here until the pointer brings them back.
 *
 * This header is the pure part (tests/plane_displays_test.c): keeping the
 * planes in step with the displays, finding the plane under a point, and
 * where a window carried from one plane to another lands. The runtime is
 * plane_displays.m. */
#include "plane_geometry.h"

enum { HWM_DISPLAY_PLANES = 8, HWM_DISPLAY_SPACES = 16 };

typedef struct {
    uint32_t display;        // CGDirectDisplayID showing this plane
    uint64_t space;          // the display's plane Space
    HWMPlaneRect frame;      // the display's bounds, in global points
    /* The camera while another plane is live. x is kept for completeness:
     * the engine keeps every view's x itself (view->strip_offset). */
    HWMPlaneCamera camera;
    bool fit, workspace;     // hwm_plane_fit_active, hwm_zoom_workspace
    bool kept;               // camera holds a saved value
    double backing_scale;   // Pixels per point, independent of the live frame clock.
    char uuid[128];         // Cached while connected. A disconnected display may have no UUID.
    bool visible;           // Its desktop was showing at the last Space/display change.
    bool retiring;          // Removal announced, the surviving display scan runs before sync.
} HWMDisplayPlane;

typedef struct {
    HWMDisplayPlane plane[HWM_DISPLAY_PLANES];
    int count;
    /* Every active display, with or without a plane: a display showing a
     * fullscreen Space has none, but windows must still not spill onto it. */
    HWMPlaneRect display_frame[HWM_DISPLAY_PLANES];
    uint32_t display_id[HWM_DISPLAY_PLANES];
    int display_count;
} HWMDisplayPlanes;

/* A display as WindowServer reports it now: its current Space, whether that
 * is an ordinary desktop (not native fullscreen), and its desktops. */
typedef struct {
    uint32_t display;
    uint64_t space;
    bool user;
    HWMPlaneRect frame;
    uint64_t spaces[HWM_DISPLAY_SPACES]; // its ordinary desktops, in order
    int space_count;
    double backing_scale;
} HWMDisplayNow;

static inline bool hwm_display_rect_contains(HWMPlaneRect r,HWMPlanePoint p)
{
    return isfinite(p.x) && isfinite(p.y) && r.width>0 && r.height>0 &&
           p.x>=r.x && p.x<r.x+r.width && p.y>=r.y && p.y<r.y+r.height;
}

static inline int hwm_display_planes_for_space(const HWMDisplayPlanes *set,uint64_t space)
{
    if(!set || !space) return -1;
    for(int i=0;i<set->count;i++) if(set->plane[i].space==space) return i;
    return -1;
}

static inline int hwm_display_planes_for_display(const HWMDisplayPlanes *set,uint32_t display)
{
    if(!set || !display) return -1;
    for(int i=0;i<set->count;i++) if(set->plane[i].display==display) return i;
    return -1;
}

/* The plane whose display is under the point, or -1 (a display showing
 * native fullscreen, or with Spaces spanning displays, any but the first). */
static inline int hwm_display_planes_at(const HWMDisplayPlanes *set,HWMPlanePoint point)
{
    if(!set) return -1;
    for(int i=0;i<set->count;i++) if(hwm_display_rect_contains(set->plane[i].frame,point)) return i;
    return -1;
}

/* Whether the point is on a display other than `own` (any display at all,
 * plane or not). Off every display counts as not: that is where a plane
 * keeps the windows it is not showing. */
static inline bool hwm_display_planes_elsewhere(const HWMDisplayPlanes *set,HWMPlaneRect own,HWMPlanePoint point)
{
    if(!set || hwm_display_rect_contains(own,point)) return false;
    for(int i=0;i<set->display_count;i++) if(hwm_display_rect_contains(set->display_frame[i],point)) return true;
    return false;
}

/* A tile entirely outside its own display can still have a corner on
 * another display even when its center lies outside all displays. */
static inline bool hwm_display_overlaps_other(const HWMDisplayPlanes *set,uint32_t own,HWMPlaneRect frame)
{
    for(int i=0;i<set->display_count;i++)
        if(set->display_id[i]!=own && hwm_plane_rects_overlap(frame,set->display_frame[i])) return true;
    return false;
}

static inline bool hwm_display_now_has_space(const HWMDisplayNow *d,uint64_t space)
{
    for(int i=0;i<d->space_count && i<HWM_DISPLAY_SPACES;i++) if(d->spaces[i]==space) return true;
    return false;
}

/* The desktop a display's plane uses when it needs one: the one shown, or,
 * while native fullscreen is shown, its first desktop. */
static inline uint64_t hwm_display_now_desktop(const HWMDisplayNow *d)
{
    if(d->user && d->space) return d->space;
    return d->space_count>0 ? d->spaces[0] : 0;
}

/* Brings `set` in step with the displays now connected. A plane follows its
 * Space when displays are rearranged, and its display when its Space is gone
 * (the desktop was removed). A plane whose display was disconnected, or
 * whose Space now belongs to a display that already has a plane (macOS moves
 * a disconnected display's desktops to one that remains), is removed: its
 * Space is reported in `removed` so its windows can be given a new home.
 * Every display with a desktop gets a plane. With Spaces spanning displays
 * every display shows the same Space, and there is one plane. */
static inline void hwm_display_planes_sync(HWMDisplayPlanes *set,const HWMDisplayNow *now,int count,
                                           uint64_t *removed,int *removed_count)
{
    if(removed_count) *removed_count=0;
    if(!set) return;
    if(count<0) count=0;
    if(count>HWM_DISPLAY_PLANES) count=HWM_DISPLAY_PLANES;
    set->display_count=0;
    for(int i=0;i<count;i++) { set->display_frame[set->display_count]=now[i].frame; set->display_id[set->display_count++]=now[i].display; }
    HWMDisplayPlane kept[HWM_DISPLAY_PLANES]; int kept_count=0;
    bool claimed[HWM_DISPLAY_PLANES]={false};
    for(int pass=0;pass<2;pass++) for(int i=0;i<set->count;i++) {
        HWMDisplayPlane p=set->plane[i];
        if(!p.space) continue;
        int found=-1;
        // A connected display with no desktop list may be mid-reconfigure.
        // Keep its plane until a complete scan can confirm removal; still
        // process disconnected displays and other displays normally.
        for(int d=0;d<count;d++)
            if(now[d].display==p.display && now[d].space_count<=0) { found=d; break; }
        // Pass 0 places planes whose Space is the one their display shows,
        // so a desktop merged in from a disconnected display never displaces
        // the plane already there. Pass 1 places the rest.
        // Space lists can overlap (including when Spaces span displays).
        // Prefer the plane's existing display before list order so a reorder
        // or transient duplicate does not send its camera to another screen.
        for(int home=1;home>=0 && found<0;home--) for(int d=0;d<count && found<0;d++)
            if((now[d].display==p.display)==(home!=0) && hwm_display_now_has_space(&now[d],p.space) &&
               (pass==1 || now[d].space==p.space)) found=d;
        // A disconnected display's migrated Space must not displace the
        // surviving display's own plane merely because macOS selected it.
        bool home_connected=false, resident=false;
        for(int d=0;d<count;d++) if(now[d].display==p.display) home_connected=true;
        if(!home_connected && found>=0) for(int k=0;k<set->count;k++)
            if(set->plane[k].space && set->plane[k].display==now[found].display &&
               hwm_display_now_has_space(&now[found],set->plane[k].space)) resident=true;
        if(resident) {
            if(pass==0) continue;
            found=-1;
        }
        if(pass==0 && found<0) continue;
        if(pass==1) {
            bool done=false;
            for(int k=0;k<kept_count && !done;k++) done=kept[k].space==p.space;
            if(done) continue;
            if(found<0) {
                // Its Space is gone: the display keeps a plane on another desktop.
                for(int d=0;d<count && found<0;d++) if(now[d].display==p.display && hwm_display_now_desktop(&now[d])) found=d;
                if(found>=0) p.space=hwm_display_now_desktop(&now[found]);
            }
        }
        bool duplicate=false;
        for(int k=0;k<kept_count && !duplicate;k++) duplicate=kept[k].space==p.space;
        if(found<0 || claimed[found] || duplicate) {
            if(removed && removed_count && *removed_count<HWM_DISPLAY_PLANES) removed[(*removed_count)++]=set->plane[i].space;
            set->plane[i].space=0;
            continue;
        }
        // A replacement desktop keeps the camera, but the old view still
        // owns its windows and must be rehomed by the refresh path.
        if(p.space!=set->plane[i].space && removed && removed_count && *removed_count<HWM_DISPLAY_PLANES)
            removed[(*removed_count)++]=set->plane[i].space;
        claimed[found]=true;
        // A moved Space must not retain its old monitor's UUID if the new
        // display's UUID is temporarily unavailable during reconfiguration.
        if(p.display!=now[found].display) p.uuid[0]='\0';
        p.display=now[found].display; p.frame=now[found].frame;
        p.backing_scale=now[found].backing_scale; p.visible=now[found].space==p.space;
        p.retiring=false;
        kept[kept_count++]=p;
        set->plane[i].space=0; // placed; pass 1 skips it
    }
    for(int d=0;d<count && kept_count<HWM_DISPLAY_PLANES;d++) {
        if(claimed[d]) continue;
        uint64_t space=hwm_display_now_desktop(&now[d]);
        bool taken=!space;
        for(int k=0;k<kept_count && !taken;k++) taken=kept[k].space==space;
        if(taken) continue;
        kept[kept_count++]=(HWMDisplayPlane){.display=now[d].display,.space=space,.frame=now[d].frame,
            .camera={0,0,1},.backing_scale=now[d].backing_scale,.visible=now[d].space==space};
        claimed[d]=true;
    }
    for(int k=0;k<kept_count;k++) set->plane[k]=kept[k];
    set->count=kept_count;
}

/* A returning monitor can take its saved plane on a new desktop only if
 * that desktop is visible and the old desktop has not survived elsewhere.
 * This avoids taking over a Space the user deliberately moved. */
static inline bool hwm_display_reconnect_space_safe(uint64_t old_space,uint32_t display,
                                                     uint64_t current,const HWMDisplayNow *now,int count)
{
    if(!old_space || !display || !current || !now || count<=0) return false;
    bool visible=false;
    for(int i=0;i<count;i++) {
        if(now[i].display==display && now[i].user && now[i].space==current &&
           hwm_display_now_has_space(&now[i],current)) visible=true;
        if(now[i].display!=display && hwm_display_now_has_space(&now[i],old_space)) return false;
    }
    return visible;
}

typedef struct {
    uintptr_t identity;
    int64_t pid;
    uint64_t space;
    double x,y,width,height;
} HWMReconnectWindowState;

/* Exact fallback state is conservative: layout or user changes both cancel
 * restoration, so an automatic rearrangement cannot overwrite a user edit. */
static inline bool hwm_display_reconnect_window_unchanged(HWMReconnectWindowState saved,HWMReconnectWindowState current)
{
    return saved.identity && saved.identity==current.identity && saved.pid==current.pid &&
           saved.space && saved.space==current.space && saved.x==current.x && saved.y==current.y &&
           saved.width==current.width && saved.height==current.height;
}

/* A stale node in a retired view must not take a window back from a view
 * that already adopted it. An unmanaged window may still need recovery. */
static inline bool hwm_display_rehome_owned(uint64_t retired,uint64_t managed)
{
    return retired && (!managed || managed==retired);
}

/* A stale node must not make the disconnected display claim a window that
 * has already moved to a different view (or left management). */
static inline bool hwm_display_capture_owned(uint64_t home,uint64_t managed)
{
    return home && managed==home;
}

/* Where a window carried onto another plane lands, in that plane's world.
 * Keep the grabbed fraction of the original window under the pointer at
 * the destination zoom, sliding inward only as far as the edges require.
 * shown has the painted origin and the unscaled size BEFORE fitting. */
static inline HWMPlanePoint hwm_display_plane_landing(HWMPlaneRect shown,double from_scale,HWMPlanePoint pointer,
                                                     double width,double height,HWMPlaneRect bounds,HWMPlaneCamera camera)
{
    if(!(from_scale>0) || !isfinite(from_scale)) from_scale=1;
    if(!(camera.scale>0) || !isfinite(camera.scale)) camera.scale=1;
    if(!(width>0)) width=1;
    if(!(height>0)) height=1;
    double fx=(pointer.x-shown.x)/((shown.width>0 ? shown.width : width)*from_scale);
    double fy=(pointer.y-shown.y)/((shown.height>0 ? shown.height : height)*from_scale);
    if(!isfinite(fx)) fx=.5;
    if(!isfinite(fy)) fy=0;
    fx=fmax(0,fmin(1,fx)); fy=fmax(0,fmin(1,fy));
    double x=(pointer.x-bounds.x)/camera.scale-fx*width;
    double y=(pointer.y-bounds.y)/camera.scale-fy*height;
    // Keep the top left accessible even for an oversized fixed-size app.
    return (HWMPlanePoint){camera.x+fmax(0,fmin(bounds.width/camera.scale-width,x)),
                           camera.y+fmax(0,fmin(bounds.height/camera.scale-height,y))};
}

#endif
