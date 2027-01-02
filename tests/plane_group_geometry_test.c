#include <assert.h>
#include "../src/plane_group_geometry.h"
int main(void) {
    HWMPlaneRect a={0,0,300,200}, b={310,0,250,200};
    unsigned edge=hwm_group_adjacent_edge(a,b,HWM_EDGE_RIGHT,10);
    assert(edge==HWM_EDGE_LEFT);
    HWMPlaneRect moved=hwm_group_edge_rect(b,edge,40,0);
    assert(moved.x==350 && moved.width==210);
    double xmin=-20000,xmax=20000,ymin=-20000,ymax=20000;
    hwm_group_limit_delta(a,HWM_EDGE_RIGHT,&xmin,&xmax,&ymin,&ymax);
    hwm_group_limit_delta(b,edge,&xmin,&xmax,&ymin,&ymax);
    assert(xmax==90 && xmin==-140);
    HWMPlaneRect c={310,200,250,200};
    assert(!hwm_group_adjacent_edge(a,c,HWM_EDGE_RIGHT,10));
    HWMPlaneRect scaled=hwm_group_edge_rect(b,HWM_EDGE_RIGHT|HWM_EDGE_BOTTOM,40,-20);
    assert(scaled.width==290 && scaled.height==180 && scaled.x==310);
    return 0;
}
