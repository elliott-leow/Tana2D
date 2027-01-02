#include <assert.h>
#include <stdatomic.h>
#import "../src/plane_commands.h"
#import "../src/plane_shortcuts.h"
static int hwm_spring_key=-1;
static uint32_t hwm_zoom_buttons;
static bool hwm_tab_click,hwm_paused,hwm_suspended,hwm_overview_active;
static _Atomic int hwm_key_capture;
static unsigned hwm_key_actions;
static NSString *command;
static NSString *hwm_shortcut_action(CGEventRef e,int code) { (void)e;(void)code; return command; }
enum { HWM_NAMED_ACTION,HWM_OVERVIEW_KEY,HWM_SPRING_END };
static int posted,action;
static NSString *sent;
static void post(void *data,int kind)
{
    posted++; action=kind;
    if(kind==HWM_OVERVIEW_KEY) CFRelease(data);
    else if(kind==HWM_NAMED_ACTION) { sent=@((char *)data); free(data); }
}
#define event_loop_post(loop,type,data,kind) post(data,kind)
#include "../src/plane_input_ownership.m"

int main(void)
{
    @autoreleasepool {
        for(NSString *name in hwm_default_shortcuts()) assert(hwm_key_action(name)!=HWM_KEY_APP);
        for(NSString *name in @[@"",@"drag-overview",@"strip-1",@"tabs",@"typo",@"goto:0",@"goto:-1",@"goto:3x",
               @"goto:4294967296",@"summon:",@"exec:  ",@"jump:\tfoo",@"layout-save:",@"save-place: "])
            assert(hwm_key_action(name)==HWM_KEY_APP);
        assert(!hwm_key_action([NSString stringWithFormat:@"terminal%Cfoo",(unichar)0]));
        for(NSString *name in @[@"goto:7",@"summon:4294967295",@"exec:echo hello",@"jump:com.apple.Finder\t",
               @"save-place:Notes",@"mouse-mode",@"setup",@"overview-close",@"layout-load:Second"])
            assert(hwm_key_action(name)==HWM_KEY_ONCE);
        CGEventRef e=CGEventCreateKeyboardEvent(NULL,49,true);
        CGEventSetFlags(e,0);
        assert(hwm_key_plain(e,49) && !hwm_key_plain(e,53));
        CGEventSetFlags(e,kCGEventFlagMaskCommand); assert(!hwm_key_plain(e,49));
        hwm_keys[49]=HWM_KEY_ONCE;
        assert(hwm_input_continuation(kCGEventKeyUp,e,false)==HWM_INPUT_TAKE && !posted);
        hwm_keys[49]=HWM_KEY_DRAG_SPACE;
        assert(hwm_input_continuation(kCGEventKeyUp,e,false)==HWM_INPUT_TAKE && posted==1 && [sent isEqual:@"drag-overview-end"]);
        assert(hwm_input_continuation(kCGEventKeyUp,e,false)==HWM_INPUT_PASS);
        hwm_keys[49]=HWM_KEY_ONCE; hwm_spring_key=49;
        assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_DECIDE && action==HWM_SPRING_END && hwm_spring_key==-1);
        assert(hwm_input_continuation(kCGEventKeyUp,e,false)==HWM_INPUT_PASS);
        CGEventSetIntegerValueField(e,kCGKeyboardEventAutorepeat,1);
        hwm_overview_active=true;
        assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_PASS);
        hwm_keys[49]=HWM_KEY_OVERVIEW;
        assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_TAKE && action==HWM_OVERVIEW_KEY);
        hwm_overview_active=false; posted=0;
        for(NSString *move in @[@"move-down",@"move-up",@"move-left",@"move-right"]) {
            command=move; hwm_keys[49]=hwm_key_action(move);
            assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_TAKE && [sent isEqual:move]);
            command=@"left";
            assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_TAKE && [sent isEqual:move]);
            command=move; assert(hwm_input_continuation(kCGEventKeyDown,e,true)==HWM_INPUT_TAKE);
        }
        assert(posted==4 && hwm_key_actions==4);
        CFRelease(e);
        for(int key=36;key<=76;key+=40) {
            e=CGEventCreateKeyboardEvent(NULL,key,true);
            CGEventSetIntegerValueField(e,kCGKeyboardEventAutorepeat,1);
            for(NSString *one in @[@"terminal",@"maximize"]) {
                hwm_keys[key]=hwm_key_action(one);
                assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_TAKE);
                assert(hwm_input_continuation(kCGEventKeyUp,e,true)==HWM_INPUT_TAKE);
                assert(hwm_input_continuation(kCGEventKeyDown,e,false)==HWM_INPUT_PASS);
                assert(hwm_input_continuation(kCGEventKeyUp,e,false)==HWM_INPUT_PASS);
            }
            CFRelease(e);
        }
        assert(posted==4 && hwm_key_actions==4);
        e=CGEventCreateMouseEvent(NULL,kCGEventOtherMouseDown,CGPointZero,3);
        hwm_zoom_buttons=8;
        assert(hwm_input_continuation(kCGEventOtherMouseDown,e,false)==HWM_INPUT_DECIDE);
        assert(hwm_input_continuation(kCGEventOtherMouseUp,e,false)==HWM_INPUT_DECIDE);
        hwm_tab_click=true;
        assert(hwm_input_continuation(kCGEventLeftMouseDragged,e,true)==HWM_INPUT_TAKE);
        assert(hwm_input_continuation(kCGEventLeftMouseUp,e,true)==HWM_INPUT_TAKE && !hwm_tab_click);
        hwm_key_capture=1; hwm_tab_click=true; hwm_spring_key=49; hwm_zoom_buttons=8;
        hwm_input_continuation(kCGEventTapDisabledByTimeout,NULL,false);
        assert(!hwm_key_capture && !hwm_tab_click && !hwm_zoom_buttons && !hwm_keys[49] && hwm_spring_key==-1);
        CFRelease(e);
        puts("shortcut validity, repeats, key releases and mouse ownership passed");
    }
}
