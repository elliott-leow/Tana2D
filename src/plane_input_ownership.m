/* Route continued presses before checking the current mode. An application
 * that received a down should receive its repeats and up, even after a mode
 * change. A new down clears ownership left by a missed release. */
typedef enum { HWM_INPUT_DECIDE,HWM_INPUT_PASS,HWM_INPUT_TAKE } HWMInputOwnership;
static HWMInputOwnership hwm_input_continuation(CGEventType type, CGEventRef event,bool editing)
{
    if(type==kCGEventTapDisabledByTimeout || type==kCGEventTapDisabledByUserInput) {
        memset(hwm_keys,0,sizeof hwm_keys); hwm_spring_key=-1;
        hwm_zoom_buttons=0; hwm_tab_click=false;
        atomic_store(&hwm_key_capture,0);
        return HWM_INPUT_DECIDE;
    }
    if(type==kCGEventKeyUp || type==kCGEventKeyDown) {
        int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if(code<0 || code>=128) return HWM_INPUT_PASS;
        if(type==kCGEventKeyDown && CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat)) {
            // A held app key must not become a WM command when a mode changes.
            uint8_t held=hwm_keys[code];
            if(held==HWM_KEY_APP) return HWM_INPUT_PASS;
            if(held==HWM_KEY_OVERVIEW && hwm_overview_active)
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)CFRetain(event),HWM_OVERVIEW_KEY);
            else if(held>=HWM_KEY_DIRECTION && !hwm_paused && !hwm_suspended && !hwm_overview_active &&
                    ![NSRunLoop.currentRunLoop.currentMode isEqualToString:NSEventTrackingRunLoopMode] &&
                    !editing) {
                NSString *name=hwm_shortcut_action(event,code);
                if(hwm_key_may_repeat(held,hwm_key_action(name))) {
                    ++hwm_key_actions;
                    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(name.UTF8String),HWM_NAMED_ACTION);
                }
            }
            return HWM_INPUT_TAKE;
        }
        // Also retire a lost up before deciding who owns the next down.
        uint8_t held=hwm_key_release(code);
        if(code==hwm_spring_key) {
            hwm_spring_key=-1;
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,NULL,HWM_SPRING_END);
        } else if(held==HWM_KEY_DRAG_SPACE)
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("drag-overview-end"),HWM_NAMED_ACTION);
        if(type==kCGEventKeyUp) return held==HWM_KEY_APP ? HWM_INPUT_PASS : HWM_INPUT_TAKE;
    }
    if(type==kCGEventRightMouseDown || type==kCGEventOtherMouseDown) {
        unsigned button=(unsigned)CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
        if(button<32) hwm_zoom_buttons&=~(1u<<button);
    }
    if(type==kCGEventLeftMouseDown) hwm_tab_click=false;
    if(hwm_tab_click && (type==kCGEventLeftMouseDragged || type==kCGEventLeftMouseUp)) {
        if(type==kCGEventLeftMouseUp) hwm_tab_click=false;
        return HWM_INPUT_TAKE;
    }
    if(type==kCGEventRightMouseUp || type==kCGEventOtherMouseUp || type==kCGEventRightMouseDragged || type==kCGEventOtherMouseDragged) {
        unsigned button=(unsigned)CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
        if(button<32 && (hwm_zoom_buttons&(1u<<button))) {
            if(type==kCGEventRightMouseUp || type==kCGEventOtherMouseUp) hwm_zoom_buttons&=~(1u<<button);
            return HWM_INPUT_TAKE;
        }
    }
    return HWM_INPUT_DECIDE;
}
