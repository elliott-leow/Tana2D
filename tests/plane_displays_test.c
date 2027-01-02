#include <assert.h>
#include <stdio.h>
#include "../src/plane_displays.h"

static HWMDisplayNow display(uint32_t id,uint64_t current,bool user,HWMPlaneRect frame,const uint64_t *spaces,int count)
{
    HWMDisplayNow d={.display=id,.space=current,.user=user,.frame=frame,.space_count=count};
    for(int i=0;i<count;i++) d.spaces[i]=spaces[i];
    return d;
}

static bool near(double a,double b) { return fabs(a-b)<1e-9; }

int main(void)
{
    const HWMPlaneRect left={0,0,1710,1112}, right={1710,-200,2560,1440};
    const uint64_t a_spaces[]={11,12}, b_spaces[]={21};
    HWMDisplayPlanes set={0};
    uint64_t removed[8]; int removed_count=-1;

    // One display: one plane, on the desktop it shows.
    HWMDisplayNow one[]={display(1,11,true,left,a_spaces,2)};
    hwm_display_planes_sync(&set,one,1,removed,&removed_count);
    assert(set.count==1 && set.plane[0].space==11 && set.plane[0].display==1 && removed_count==0);
    assert(!set.plane[0].kept && set.plane[0].camera.scale==1);

    // A second display joins: it gets a plane of its own, the first keeps its own.
    set.plane[0].camera=(HWMPlaneCamera){400,-30,.5}; set.plane[0].kept=true;
    HWMDisplayNow two[]={display(1,11,true,left,a_spaces,2),display(2,21,true,right,b_spaces,1)};
    two[0].backing_scale=2; two[1].backing_scale=1;
    hwm_display_planes_sync(&set,two,2,removed,&removed_count);
    assert(set.plane[0].visible && set.plane[0].backing_scale==2);
    assert(set.plane[1].visible && set.plane[1].backing_scale==1);
    assert(set.count==2 && removed_count==0);
    assert(hwm_display_overlaps_other(&set,1,(HWMPlaneRect){1710,-500,400,301}));
    assert(!hwm_display_overlaps_other(&set,1,(HWMPlaneRect){1710,-500,400,300}));
    assert(!hwm_display_overlaps_other(&set,2,(HWMPlaneRect){1710,-500,400,301}));
    assert(set.plane[0].space==11 && set.plane[0].kept && near(set.plane[0].camera.x,400));
    assert(set.plane[1].space==21 && set.plane[1].display==2 && !set.plane[1].kept);
    assert(hwm_display_planes_for_space(&set,21)==1 && hwm_display_planes_for_display(&set,1)==0);
    assert(hwm_display_planes_for_space(&set,99)==-1 && hwm_display_planes_for_space(&set,0)==-1);

    // The plane under a point; the edge between them belongs to the right one.
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){100,100})==0);
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){1710,100})==1);
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){1709.5,100})==0);
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){1800,-150})==1);
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){100,-150})==-1); // above the left display: no display
    assert(hwm_display_planes_at(&set,(HWMPlanePoint){NAN,0})==-1);

    // A point on another display is "elsewhere"; off every display it is not.
    assert(hwm_display_planes_elsewhere(&set,left,(HWMPlanePoint){2000,100}));
    assert(!hwm_display_planes_elsewhere(&set,left,(HWMPlanePoint){100,100}));
    assert(!hwm_display_planes_elsewhere(&set,left,(HWMPlanePoint){-500,100}));
    assert(!hwm_display_planes_elsewhere(&set,right,(HWMPlanePoint){3000,0}));

    // The user switches the right display to another desktop: its plane
    // keeps its own Space (Tana2D brings that back), frames follow moves.
    const uint64_t b_more[]={21,22};
    HWMPlaneRect moved={-2560,0,2560,1440};
    HWMDisplayNow other[]={display(1,11,true,left,a_spaces,2),display(2,22,true,moved,b_more,2)};
    hwm_display_planes_sync(&set,other,2,removed,&removed_count);
    assert(set.count==2 && removed_count==0 && set.plane[1].space==21 && set.plane[1].frame.x==-2560);

    // Native fullscreen in front on a display: its plane remains.
    HWMDisplayNow full[]={display(1,11,true,left,a_spaces,2),display(2,900,false,moved,b_more,2)};
    hwm_display_planes_sync(&set,full,2,removed,&removed_count);
    assert(set.plane[0].visible && !set.plane[1].visible);
    assert(set.count==2 && removed_count==0 && set.plane[1].space==21);

    // An empty desktop list during reconfiguration is not evidence that
    // the existing desktop was deleted, even if another desktop is current.
    HWMDisplayNow incomplete[]={display(1,11,true,left,a_spaces,2),display(2,22,true,moved,NULL,0)};
    hwm_display_planes_sync(&set,incomplete,2,removed,&removed_count);
    assert(set.count==2 && removed_count==0 && set.plane[1].space==21 && set.plane[1].display==2);
    hwm_display_planes_sync(&set,full,2,removed,&removed_count);
    assert(set.count==2 && removed_count==0 && set.plane[1].space==21);
    HWMDisplayPlanes partial_unplug={0};
    hwm_display_planes_sync(&partial_unplug,two,2,NULL,NULL);
    HWMDisplayNow survivor[]={display(1,11,true,left,NULL,0)};
    hwm_display_planes_sync(&partial_unplug,survivor,1,removed,&removed_count);
    assert(partial_unplug.count==1 && partial_unplug.plane[0].space==11 && removed_count==1 && removed[0]==21);

    // The plane's desktop is removed: the display's plane moves to the one it shows.
    const uint64_t b_left[]={22};
    HWMDisplayNow gone[]={display(1,11,true,left,a_spaces,2),display(2,22,true,moved,b_left,1)};
    hwm_display_planes_sync(&set,gone,2,removed,&removed_count);
    assert(set.count==2 && removed_count==1 && removed[0]==21 && set.plane[1].space==22 && set.plane[1].display==2);
    hwm_display_planes_sync(&set,gone,2,removed,&removed_count);
    assert(removed_count==0); // The old view is rehomed only once.
    assert(hwm_display_rehome_owned(21,21)); // Still on the retired view.
    assert(hwm_display_rehome_owned(21,0));  // Ownership already dropped.
    assert(!hwm_display_rehome_owned(21,11)); // Another display adopted it.
    assert(!hwm_display_rehome_owned(0,0));
    assert(hwm_display_capture_owned(21,21));
    assert(!hwm_display_capture_owned(21,11) && !hwm_display_capture_owned(21,0));
    // ...or to its first desktop, if fullscreen is shown.
    HWMDisplayNow gone_full[]={display(1,11,true,left,a_spaces,2),display(2,901,false,moved,(const uint64_t[]){23},1)};
    hwm_display_planes_sync(&set,gone_full,2,removed,&removed_count);
    assert(set.count==2 && removed_count==1 && removed[0]==22 && set.plane[1].space==23);

    // The display is disconnected and macOS moves its desktop to the one
    // that remains. The remaining display keeps its plane; the other plane
    // goes, and its Space is reported so its windows can be re-homed.
    const uint64_t merged[]={11,12,23};
    HWMDisplayNow unplugged[]={display(1,11,true,left,merged,3)};
    hwm_display_planes_sync(&set,unplugged,1,removed,&removed_count);
    assert(set.count==1 && set.plane[0].space==11 && set.plane[0].kept);
    assert(removed_count==1 && removed[0]==23);
    // Even when the merged desktop is the one macOS shows afterwards, the
    // display's own plane stays: the merged one is not the current one of
    // a display that had it before... unless it was. Here it is shown.
    HWMDisplayPlanes two_planes={0};
    hwm_display_planes_sync(&two_planes,two,2,NULL,NULL);
    HWMDisplayNow shows_merged[]={display(1,21,true,left,(const uint64_t[]){11,12,21},3)};
    hwm_display_planes_sync(&two_planes,shows_merged,1,removed,&removed_count);
    assert(two_planes.count==1 && removed_count==1);
    assert(two_planes.plane[0].space==11 && removed[0]==21);

    // A reconnect with a new user desktop is safe only when the old Space
    // is no longer on another display, and the new desktop is visible.
    HWMDisplayNow returned[]={display(1,11,true,left,a_spaces,2),display(2,31,true,right,(const uint64_t[]){31},1)};
    assert(hwm_display_reconnect_space_safe(21,2,31,returned,2));
    assert(hwm_display_reconnect_space_safe(31,2,31,returned,2));
    returned[0].spaces[returned[0].space_count++]=21;
    assert(!hwm_display_reconnect_space_safe(21,2,31,returned,2));
    returned[0].space_count--;
    returned[1].user=false; returned[1].space=999;
    assert(!hwm_display_reconnect_space_safe(21,2,31,returned,2));
    assert(!hwm_display_reconnect_space_safe(0,2,31,returned,2));

    // End-to-end display-model fixture: old Space migrates and is selected,
    // then the monitor returns with a different desktop after old Space vanishes.
    HWMDisplayPlanes hotplug={0};
    hwm_display_planes_sync(&hotplug,two,2,NULL,NULL);
    hotplug.plane[1].camera=(HWMPlaneCamera){320,-40,.75}; hotplug.plane[1].kept=true;
    HWMDisplayPlane remembered=hotplug.plane[1];
    hwm_display_planes_sync(&hotplug,shows_merged,1,removed,&removed_count);
    assert(hotplug.count==1 && hotplug.plane[0].space==11 && removed_count==1 && removed[0]==21);
    returned[1].user=true; returned[1].space=31;
    hwm_display_planes_sync(&hotplug,returned,2,removed,&removed_count);
    int reconnected=hwm_display_planes_for_display(&hotplug,2);
    assert(reconnected>=0 && hotplug.plane[reconnected].space==31);
    assert(hwm_display_reconnect_space_safe(remembered.space,2,hotplug.plane[reconnected].space,returned,2));
    assert(remembered.kept && near(remembered.camera.x,320) && near(remembered.camera.scale,.75));

    HWMReconnectWindowState original={1,100,11,50,60,800,600}, unchanged=original;
    assert(hwm_display_reconnect_window_unchanged(original,unchanged));
    unchanged.x++; assert(!hwm_display_reconnect_window_unchanged(original,unchanged)); unchanged=original;
    unchanged.width++; assert(!hwm_display_reconnect_window_unchanged(original,unchanged)); unchanged=original;
    unchanged.space++; assert(!hwm_display_reconnect_window_unchanged(original,unchanged)); unchanged=original;
    unchanged.identity++; assert(!hwm_display_reconnect_window_unchanged(original,unchanged)); unchanged=original;
    unchanged.pid++; assert(!hwm_display_reconnect_window_unchanged(original,unchanged)); unchanged=original;
    original.identity=0; assert(!hwm_display_reconnect_window_unchanged(original,unchanged));

    // A display disconnected with its desktop gone with it.
    HWMDisplayPlanes pair={0};
    hwm_display_planes_sync(&pair,two,2,NULL,NULL);
    hwm_display_planes_sync(&pair,one,1,removed,&removed_count);
    assert(pair.count==1 && pair.plane[0].space==11 && removed_count==1 && removed[0]==21);

    // Spaces spanning displays: every display shows the same desktop; one plane.
    HWMDisplayPlanes span={0};
    HWMDisplayNow spanning[]={display(1,11,true,left,a_spaces,2),display(2,11,true,right,a_spaces,2)};
    hwm_display_planes_sync(&span,spanning,2,removed,&removed_count);
    assert(span.count==1 && span.plane[0].display==1 && removed_count==0);
    assert(span.display_count==2);
    // Shared Space lists and enumeration order must not move an existing
    // plane to the other display while it is covered by fullscreen.
    HWMDisplayPlanes shared={.count=1};
    shared.plane[0]=(HWMDisplayPlane){.display=2,.space=21,.camera={12,34,.7},.kept=true};
    HWMDisplayNow overlap[]={display(1,900,false,left,(const uint64_t[]){21},1),
                             display(2,901,false,right,(const uint64_t[]){21},1)};
    hwm_display_planes_sync(&shared,overlap,2,removed,&removed_count);
    assert(shared.count==1 && shared.plane[0].display==2 && shared.plane[0].camera.x==12 && removed_count==0);
    HWMDisplayPlanes migrated={.count=1};
    migrated.plane[0]=(HWMDisplayPlane){.display=1,.space=21,.uuid="old-monitor"};
    HWMDisplayNow moved_space[]={display(2,21,true,right,(const uint64_t[]){21},1)};
    hwm_display_planes_sync(&migrated,moved_space,1,removed,&removed_count);
    assert(migrated.count==1 && migrated.plane[0].display==2 && !migrated.plane[0].uuid[0]);

    // Starting while a display shows fullscreen: its plane uses its first desktop.
    HWMDisplayPlanes start={0};
    HWMDisplayNow at_start[]={display(1,11,true,left,a_spaces,2),display(2,950,false,right,b_spaces,1)};
    hwm_display_planes_sync(&start,at_start,2,NULL,NULL);
    assert(start.count==2 && start.plane[1].space==21);
    // A display with no desktop at all has no plane.
    HWMDisplayPlanes bare={0};
    HWMDisplayNow none[]={display(1,11,true,left,a_spaces,2),display(2,950,false,right,NULL,0)};
    hwm_display_planes_sync(&bare,none,2,NULL,NULL);
    assert(bare.count==1 && bare.display_count==2);
    // Nothing connected (the display asleep): no planes; null outputs are fine.
    hwm_display_planes_sync(&bare,NULL,0,NULL,NULL);
    assert(bare.count==0 && bare.display_count==0);

    // Landing: the pointer keeps its place in the window at the new zoom.
    HWMPlaneRect bounds={1710,-200+38,2560,1440-38};
    HWMPlaneCamera camera={1000,500,.5};
    HWMPlaneRect shown={1600,300,800,600}; // drawn at 100% on the left display
    HWMPlanePoint pointer={2000,316};       // half way across, 16 pt into the title bar
    HWMPlanePoint world=hwm_display_plane_landing(shown,1,pointer,800,600,bounds,camera);
    // In the destination the window is drawn at half size around the same pointer.
    double drawn_x=bounds.x+(world.x-camera.x)*camera.scale, drawn_y=bounds.y+(world.y-camera.y)*camera.scale;
    assert(near((pointer.x-drawn_x)/(800*camera.scale),.5));
    assert(near((pointer.y-drawn_y)/(600*camera.scale),16.0/600));
    // From a zoomed-out plane to one at 100%.
    HWMPlanePoint full_world=hwm_display_plane_landing((HWMPlaneRect){2100,300,800,600},.25,(HWMPlanePoint){2200,350},800,600,
                                                       bounds,(HWMPlaneCamera){0,0,1});
    assert(near(full_world.x,2200-bounds.x-.5*800) && near(full_world.y,350-bounds.y-(50/150.0)*600));
    // The title bar never lands above the usable screen.
    HWMPlanePoint high=hwm_display_plane_landing((HWMPlaneRect){1500,-650,800,600},1,(HWMPlanePoint){1900,-150},800,600,
                                                 bounds,(HWMPlaneCamera){0,0,1});
    assert(near(high.y,0));
    // At the edges the whole tile stays usable, including a release in the padding.
    HWMPlanePoint edge=hwm_display_plane_landing(shown,1,(HWMPlanePoint){1400,316},800,600,bounds,(HWMPlaneCamera){0,0,1});
    assert(near(edge.x,0));
    HWMPlanePoint low=hwm_display_plane_landing((HWMPlaneRect){4250,1200,800,600},1,(HWMPlanePoint){4260,1210},
                                               800,600,bounds,camera);
    assert(near(low.x,camera.x+bounds.width/camera.scale-800) && near(low.y,camera.y+bounds.height/camera.scale-600));
    // The hand was 25% across and 50% down before fitting, at half zoom.
    HWMPlanePoint fitted=hwm_display_plane_landing((HWMPlaneRect){-1100,100,1600,1200},.5,(HWMPlanePoint){-900,400},
                                                   1000,800,(HWMPlaneRect){-1500,-100,1200,900},(HWMPlaneCamera){-50,-20,.5});
    assert(near(fitted.x,-50+1200-250) && near(fitted.y,-20+1000-400));
    // Degenerate input stays finite.
    HWMPlanePoint odd=hwm_display_plane_landing(shown,0,pointer,0,0,bounds,(HWMPlaneCamera){0,0,0});
    assert(isfinite(odd.x) && isfinite(odd.y));

    puts("plane displays: ok");
    return 0;
}
