#define main reconnect_fixture_main
#include "plane_displays_reconnect_test.m"
#undef main
#include "../src/plane_saved_display.m"

int main(void) { @autoreleasepool {
    HWMPlaneCamera camera={200,-600,.5};
    CGRect bounds=CGRectMake(1700,40,1200,700);
    HWMPlanePoint p=hwm_saved_fallback(camera,bounds,CGRectMake(-3000,0,800,500),800,500);
    assert(p.x==1000 && p.y==-150); // Off the disconnected screen, centered here.
    p=hwm_saved_fallback(camera,bounds,CGRectMake(1760,90,800,500),800,500);
    assert(p.x==320 && p.y==-500);
    p=hwm_saved_fallback(camera,bounds,CGRectNull,4000,3000);
    assert(p.x==200 && p.y==-600);
    assert(!hwm_saved_display(nil) && !hwm_saved_display(@"") && !hwm_saved_display((id)@123));
    struct window *w=&windows[0];
    *w=(struct window){.id=1,.application=&app,.strip_world_x=200,.strip_world_y=-600,.strip_width=800,.strip_height=500};
    owners[0]=&fallback; spaces[0]=1;
    hwm_saved_camera(@"away",9,(HWMPlaneCamera){10000,12000,.75});
    hwm_saved_transfer(w,&fallback,@"AWAY",(HWMPlaneRect){10200,12400,900,600},false);
    assert(!hwm_reconnect_retry_due);
    NSMutableArray *planes=[NSMutableArray array];
    hwm_saved_cameras_append(planes);
    assert(planes.count==1 && [planes[0][@"space"] isEqual:@9] && [planes[0][@"x"] isEqual:@10000]);
    // Unplugged again after the first camera restoration but while a
    // late window is still waiting for a destination.
    hwm_saved_display(@"away")->camera_restored=true;
    [planes removeAllObjects];
    hwm_saved_cameras_append(planes);
    assert(planes.count==1 && [planes[0][@"x"] isEqual:@10000]);
    NSDictionary *fallbackEntry=@{@"id":@1,@"pid":@42,@"display":@"monitor",@"x":@200};
    NSDictionary *saved=hwm_saved_window_home(w,&fallback,fallbackEntry);
    assert([saved[@"display"] isEqual:@"away"] && [saved[@"x"] isEqual:@10200] && [saved[@"width"] isEqual:@900]);
    HWMPlaneRect rect={0};
    hwm_planes.count=1; hwm_planes.plane[0].space=1;
    NSData *json=[NSJSONSerialization dataWithJSONObject:saved options:0 error:nil];
    NSDictionary *again=[NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    assert(hwm_saved_local_rect(again,&fallback,&rect));
    assert(rect.x==200 && rect.y==-600 && rect.width==800 && rect.height==500);
    assert(!hwm_saved_local_rect(again,&dest,&rect));
    assert(!hwm_saved_local_rect(fallbackEntry,&fallback,&rect));
    assert(!hwm_saved_local_rect(@{@"fallback":@1},&fallback,&rect));
    NSMutableDictionary *fields=[[again[@"fallback"] mutableCopy] autorelease];
    fields[@"width"]=@0;
    assert(!hwm_saved_local_rect(@{@"fallback":fields},&fallback,&rect));
    fields[@"width"]=@"800";
    assert(!hwm_saved_local_rect(@{@"fallback":fields},&fallback,&rect));
    // A manual move or a recycled process cancels the old placement at save.
    w->strip_world_x+=1;
    assert(hwm_saved_window_home(w,&fallback,fallbackEntry)==fallbackEntry);
    w->strip_world_x-=1; app.pid++;
    assert(hwm_saved_window_home(w,&fallback,fallbackEntry)==fallbackEntry);
    app.pid--;
    // A late window on a different, already connected display. The window
    // tree is untouched in the callback. The idle retry performs the move.
    memset(hwm_reconnect,0,sizeof hwm_reconnect);
    hwm_planes.count=1; hwm_planes.plane[0]=(HWMDisplayPlane){.display=2,.space=2,.visible=true,.camera={8,9,1}};
    current=(HWMDisplayNow){.display=2,.space=2,.user=true,.spaces={2},.space_count=1};
    hwm_saved_transfer(w,&fallback,@"monitor",(HWMPlaneRect){10200,12400,900,600},true);
    assert(owners[0]==&fallback && !attempts[0]);
    hwm_reconnect_retry();
    assert(owners[0]==&dest && w->strip_world_x==10200 && w->strip_height==600 && !loads);
    puts("saved display fallback and recovery passed");
    return 0;
}}
