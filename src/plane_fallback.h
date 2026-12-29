#pragma once
#include "plane_displays.h"
#include "plane_tile_geometry.h"

/* Coordinates for a missing display are meaningless on the temporary
 * plane. Preserve a visible native origin, otherwise center at the current
 * camera. A window wider than the screen keeps its title bar accessible. */
static HWMPlanePoint hwm_saved_fallback(HWMPlaneCamera camera,CGRect bounds,CGRect frame,double width,double height)
{
    double scale=camera.scale>0 ? camera.scale : 1;
    double dx=fmax(0,bounds.size.width/scale-width),dy=fmax(0,bounds.size.height/scale-height);
    bool visible=!CGRectIsNull(frame) && CGRectIntersectsRect(frame,bounds);
    double x=visible ? (frame.origin.x-bounds.origin.x)/scale : dx*.5;
    double y=visible ? (frame.origin.y-bounds.origin.y)/scale : dy*.5;
    return (HWMPlanePoint){camera.x+fmax(0,fmin(dx,x)),camera.y+fmax(0,fmin(dy,y))};
}

/* macOS can report several frames still on the departed screen. Find
 * room on the surviving desktop first. If the window cannot fit beside
 * its neighbours, stagger the title bars without moving the camera. */
static HWMPlanePoint hwm_rehome_fallback(struct view *view,struct window *w,HWMPlaneCamera camera,
                                         CGRect bounds,CGRect frame,double width,double height)
{
    HWMPlanePoint origin=hwm_saved_fallback(camera,bounds,frame,width,height);
    if(!hwm_plane_camera_valid(camera) || CGRectIsEmpty(bounds)) return origin;
    HWMPlaneRect occupied[256];
    size_t count=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n && count<256;n=window_node_find_next_leaf(n))
        for(int i=0;i<n->window_count && count<256;i++) {
            struct window *other=window_manager_find_window(&g_window_manager,n->window_list[i]);
            if(!other || other==w) continue;
            HWMPlaneRect r={other->strip_world_x,other->strip_world_y,other->strip_width,other->strip_height};
            if(hwm_plane_rect_valid(r)) occupied[count++]=r;
        }
    if(!count) return origin;
    HWMPlanePoint free;
    double vw=bounds.size.width/camera.scale,vh=bounds.size.height/camera.scale;
    HWMPlaneRect target={origin.x,origin.y,width,height};
    if(hwm_plane_nearest_free(target,occupied,count,0,&free) &&
       free.x>=camera.x && free.y>=camera.y && free.x+width<=camera.x+vw && free.y+height<=camera.y+vh) return free;
    double step=32/camera.scale;
    for(size_t i=0;i<=count;i++) {
        HWMPlanePoint p=origin;
        if(i) {
            double rows=fmax(1,floor(vh/step)-1);
            p.y=camera.y+fmod(floor((origin.y-camera.y)/step)+i,rows)*step;
            p.x=camera.x+fmod(origin.x-camera.x+i*step,fmax(step,vw-fmin(width,160/camera.scale)));
        }
        bool covered=false;
        for(size_t j=0;j<count && !covered;j++)
            covered=fabs(p.x-occupied[j].x)<step && fabs(p.y-occupied[j].y)<step;
        if(!covered) return p;
    }
    return origin;
}
