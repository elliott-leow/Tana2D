#pragma once
#include "plane_displays.h"

/* Only one display draws at a time. Keep the projected rectangles of each
 * visible desktop until it draws again, so a key or wheel press can beat
 * hover to the other screen. Protected by hwm_resize_hit_lock. */
enum { HWM_MAX_HITS=512 };
typedef struct {
    uint64_t space;
    uint32_t display;
    CGRect bounds,screen;
    CGRect occupied[HWM_MAX_HITS];
    size_t count;
    bool native;
} HWMDesktopHits;
static HWMDesktopHits hwm_desktop_hits[HWM_DISPLAY_PLANES];

static void hwm_workspace_publish_desktops(const HWMDisplayPlanes *planes)
{
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        const HWMDisplayPlane *p=i<planes->count ? &planes->plane[i] : NULL;
        HWMDesktopHits *d=&hwm_desktop_hits[i];
        if(!p || !p->visible) { d->space=0; continue; }
        CGRect bounds=CGRectMake(p->frame.x,p->frame.y,p->frame.width,p->frame.height);
        if(d->space!=p->space || d->display!=p->display || !CGRectEqualToRect(d->bounds,bounds)) {
            d->space=p->space;
            d->display=p->display;
            d->bounds=bounds;
            d->screen=CGRectNull;
        }
    }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
}

static void hwm_desktop_publish_hits(uint64_t space,CGRect screen,const HWMPlaneResizeHit *hits,size_t count,bool native)
{
    for(int i=0;space && i<HWM_DISPLAY_PLANES;i++) {
        HWMDesktopHits *d=&hwm_desktop_hits[i];
        if(d->space!=space) continue;
        if(count>HWM_MAX_HITS) { d->screen=CGRectNull; break; }
        d->screen=CGRectIntersection(screen,d->bounds);
        d->native=native;
        d->count=count;
        for(size_t j=0;j<count;j++) d->occupied[j]=hits[j].frame;
        break;
    }
}

static HWMDesktopHits *hwm_desktop_at_point(CGPoint point)
{
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        HWMDesktopHits *d=&hwm_desktop_hits[i];
        if(d->space && CGRectContainsPoint(d->screen,point)) return d;
    }
    return NULL;
}
