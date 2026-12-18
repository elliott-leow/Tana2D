#include <assert.h>
#include <stdio.h>
#include "../src/plane_spatial.h"
static bool record(const HWMSpatialEntry *e,void *ctx) { ((bool *)ctx)[e->id]=true; return true; }
int main(void)
{
    enum { N=1000 }; HWMSpatialEntry entries[N];
    srand(42);
    for(int i=0;i<N;i++) entries[i]=(HWMSpatialEntry){rand()%2000-1000,rand()%2000-1000,rand()%800,rand()%800,0,(uint32_t)i,0};
    HWMSpatialIndex index={entries,N}; hwm_spatial_prepare(&index);
    for(int k=0;k<1000;k++) {
        double x=rand()%2500-1250,y=rand()%2500-1250,w=rand()%400,h=rand()%400;
        bool found[N]={0}; assert(hwm_spatial_query(&index,x,y,x+w,y+h,record,found));
        for(int i=0;i<N;i++) { HWMSpatialEntry e=entries[i]; bool expected=e.x<=x+w && e.x+e.w>=x && e.y<=y+h && e.y+e.h>=y; assert(found[e.id]==expected); }
    }
    puts("plane_spatial_test: ok");
}
