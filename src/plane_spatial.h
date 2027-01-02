/* Immutable interval tree for conservative rectangle queries. Rebuild when
 * workspace geometry or membership changes. Coordinates are world points. */
#ifndef HWM_PLANE_SPATIAL_H
#define HWM_PLANE_SPATIAL_H
#include <stdlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <math.h>
typedef struct { double x,y,w,h,max_right; uint32_t id; size_t ordinal; } HWMSpatialEntry;
typedef struct { HWMSpatialEntry *entries; size_t count; } HWMSpatialIndex;
static int hwm_spatial_compare(const void *a,const void *b)
{
    const HWMSpatialEntry *x=a,*y=b;
    return x->x<y->x ? -1 : x->x>y->x ? 1 : x->id<y->id ? -1 : x->id>y->id;
}
static double hwm_spatial_prepare_range(HWMSpatialEntry *entries,size_t lo,size_t hi)
{
    if(lo==hi) return -INFINITY;
    size_t mid=lo+(hi-lo)/2;
    double right=entries[mid].x+entries[mid].w;
    entries[mid].max_right=fmax(right,fmax(hwm_spatial_prepare_range(entries,lo,mid),hwm_spatial_prepare_range(entries,mid+1,hi)));
    return entries[mid].max_right;
}
static void hwm_spatial_prepare(HWMSpatialIndex *index)
{
    if(index->count>1) qsort(index->entries,index->count,sizeof(*index->entries),hwm_spatial_compare);
    hwm_spatial_prepare_range(index->entries,0,index->count);
}
typedef bool (*HWMSpatialVisit)(const HWMSpatialEntry *,void *);
static bool hwm_spatial_query_range(const HWMSpatialIndex *index,size_t lo,size_t hi,double left,double top,double right,double bottom,HWMSpatialVisit visit,void *context)
{
    if(lo==hi) return true;
    size_t mid=lo+(hi-lo)/2;
    const HWMSpatialEntry *e=&index->entries[mid];
    if(e->max_right<left) return true;
    if(!hwm_spatial_query_range(index,lo,mid,left,top,right,bottom,visit,context)) return false;
    if(e->x<=right && e->x+e->w>=left && e->y<=bottom && e->y+e->h>=top && !visit(e,context)) return false;
    return e->x>right || hwm_spatial_query_range(index,mid+1,hi,left,top,right,bottom,visit,context);
}
static bool hwm_spatial_query(const HWMSpatialIndex *index,double left,double top,double right,double bottom,HWMSpatialVisit visit,void *context)
{
    return hwm_spatial_query_range(index,0,index->count,left,top,right,bottom,visit,context);
}
#endif
