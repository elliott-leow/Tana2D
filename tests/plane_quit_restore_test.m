#import <Cocoa/Cocoa.h>
#include <assert.h>
#include "../src/plane_values.h"
enum { WINDOW_FULLSCREEN=1, g_connection=1 };
struct window {
    uint32_t id,flags;
    bool strip_remembered,eligible;
    uint64_t strip_original_space;
    CGRect strip_original_frame;
    int strip_original_layer;
};
static uint64_t current;
static int transfers,frames,moves,layers,reads,queries;
static bool transferOK;
static CGRect applied,observed;
static bool window_manager_is_window_eligible(struct window *w) { return w->eligible; }
#define window_check_flag(w,flag) ((w)->flags & (flag))
static uint64_t window_space(uint32_t id) { assert(id==7); return current; }
static bool space_is_user(uint64_t sid) { return sid!=4 && sid!=5; } // Also true for a stale ID.
static uint32_t space_display_id(uint64_t sid) { assert(sid); return sid==1 ? 101 : sid==2 ? 102 : 0; }
static CGRect display_bounds_constrained(uint32_t did,bool ignore)
{
    assert(!ignore && (did==101 || did==102)); ++queries;
    return did==101 ? CGRectMake(0,25,1440,855) : CGRectMake(-1920,-75,1920,1000);
}
static CGError SLSGetWindowBounds(int conn,uint32_t id,CGRect *f)
{
    assert(conn==g_connection && id==7); ++reads; *f=observed; return kCGErrorSuccess;
}
static bool scripting_addition_move_window_to_space(uint64_t sid,uint32_t id)
{
    assert(id==7 && (sid==1 || sid==2) && sid!=current); ++transfers;
    if(transferOK) current=sid;
    return transferOK;
}
static void window_manager_set_window_frame(struct window *w,float x,float y,float width,float height)
{
    assert(w->id==7 && frames==0); ++frames; applied=CGRectMake(x,y,width,height);
}
static void scripting_addition_move_window(uint32_t id,float x,float y)
{
    assert(id==7 && frames==1 && x==applied.origin.x && y==applied.origin.y); ++moves;
}
static void scripting_addition_set_layer(uint32_t id,int layer) { assert(id==7 && layer==9); ++layers; }
#include "../src/plane_quit_restore.m"
static HWMQuitDisplays displays;
static struct window make(uint64_t original,uint64_t actual,CGRect frame)
{
    current=actual; transfers=frames=moves=layers=reads=0; transferOK=true;
    applied=CGRectZero; observed=CGRectNull;
    return (struct window){.id=7,.strip_remembered=true,.eligible=true,
        .strip_original_space=original,.strip_original_frame=frame,.strip_original_layer=9};
}
static void check(struct window w,CGRect expected,int attempts)
{
    hwm_quit_restore(&w,&displays);
    assert(layers==1 && transfers==attempts);
    assert(frames==1 && moves==1 && CGRectEqualToRect(expected,applied));
}
int main(void)
{
    CGRect left=CGRectMake(-1130,-40,800,610);
    CGRect reachable=CGRectMake(0,25,800,610);
    // A removed desktop must never receive a move, even if its type still reads as zero.
    check(make(5,1,left),reachable,0);
    check(make(3,1,left),reachable,0);
    check(make(0,1,left),reachable,0);
    check(make(2,1,left),left,1);
    assert(current==2);
    struct window w=make(2,1,left); transferOK=false; check(w,reachable,1);
    assert(current==1);
    check(make(2,2,left),left,0);
    check(make(1,1,CGRectMake(2000,1700,800,610)),CGRectMake(640,270,800,610),0);
    check(make(1,1,CGRectMake(-3100,0,2500,1500)),CGRectMake(0,25,2500,1500),0);
    CGRect offset=CGRectMake(-690,60,800,610);
    check(make(1,1,offset),offset,0); // Deliberately partially offscreen.
    CGRect small=CGRectMake(1415,865,25,15);
    check(make(1,1,small),small,0);
    assert(!reads && queries==2);
    w=make(1,1,CGRectNull); observed=reachable; check(w,reachable,0); assert(reads==1);
    w=make(1,1,CGRectMake(0,0,DBL_MAX,100));
    hwm_quit_restore(&w,&displays); assert(!frames && !moves && layers==1 && reads==1);
    w=make(0,3,left);
    hwm_quit_restore(&w,&displays); assert(!frames && !moves && !transfers && layers==1);
    for(int i=0;i<4;++i) {
        w=make(2,i==3 ? 4 : 1,left);
        if(i==0) w.strip_remembered=false;
        if(i==1) w.eligible=false;
        if(i==2) w.flags|=WINDOW_FULLSCREEN;
        hwm_quit_restore(&w,&displays); assert(!frames && !moves && !transfers && !layers);
    }
    puts("Quit restores reachable window frames after display and Space changes.");
}
