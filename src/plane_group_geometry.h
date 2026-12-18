#ifndef HWM_PLANE_GROUP_GEOMETRY_H
#define HWM_PLANE_GROUP_GEOMETRY_H
#include "plane_resize_geometry.h"
/* Each affected edge has the same displacement. The opposite edge stays fixed. */
static inline HWMPlaneRect hwm_group_edge_rect(HWMPlaneRect r,unsigned edge,double dx,double dy)
{
    if(edge&HWM_EDGE_LEFT) { r.x+=dx; r.width-=dx; }
    else if(edge&HWM_EDGE_RIGHT) r.width+=dx;
    if(edge&HWM_EDGE_TOP) { r.y+=dy; r.height-=dy; }
    else if(edge&HWM_EDGE_BOTTOM) r.height+=dy;
    return r;
}
static inline void hwm_group_limit_delta(HWMPlaneRect r,unsigned edge,double *xmin,double *xmax,double *ymin,double *ymax)
{
    if(edge&HWM_EDGE_LEFT) { *xmin=fmax(*xmin,r.width-20000); *xmax=fmin(*xmax,r.width-160); }
    if(edge&HWM_EDGE_RIGHT) { *xmin=fmax(*xmin,160-r.width); *xmax=fmin(*xmax,20000-r.width); }
    if(edge&HWM_EDGE_TOP) { *ymin=fmax(*ymin,r.height-20000); *ymax=fmin(*ymax,r.height-100); }
    if(edge&HWM_EDGE_BOTTOM) { *ymin=fmax(*ymin,100-r.height); *ymax=fmin(*ymax,20000-r.height); }
}
/* Neighbours may be separated by the configured window gap. Require actual
 * overlap on the other axis so that corner contact does not resize a row. */
static inline unsigned hwm_group_adjacent_edge(HWMPlaneRect a,HWMPlaneRect b,unsigned edge,double gap)
{
    double tolerance=fmax(2,gap+2),xo=fmin(a.x+a.width,b.x+b.width)-fmax(a.x,b.x),yo=fmin(a.y+a.height,b.y+b.height)-fmax(a.y,b.y);
    unsigned result=0;
    if(yo>1 && (edge&HWM_EDGE_LEFT) && fabs(a.x-(b.x+b.width))<=tolerance) result|=HWM_EDGE_RIGHT;
    if(yo>1 && (edge&HWM_EDGE_RIGHT) && fabs(a.x+a.width-b.x)<=tolerance) result|=HWM_EDGE_LEFT;
    if(xo>1 && (edge&HWM_EDGE_TOP) && fabs(a.y-(b.y+b.height))<=tolerance) result|=HWM_EDGE_BOTTOM;
    if(xo>1 && (edge&HWM_EDGE_BOTTOM) && fabs(a.y+a.height-b.y)<=tolerance) result|=HWM_EDGE_TOP;
    return result;
}
#endif
