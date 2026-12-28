/* Command-Return is an app key. Only offer the terminal on a confirmed
 * desktop hit. The focused app can still be on a different display. */
static uint64_t hwm_desktop_terminal_space(TanaConfigSnapshot *snapshot)
{
    if(![snapshot boolAt:@"desktopTerminal" fallback:snapshot.shortcuts[@"terminal"]!=nil] ||
       hwm_paused || hwm_suspended || hwm_overview_active || hwm_plane_select_click ||
       mission_control_is_active() || hwm_pinch_button_down()) return 0;
    // Keyboard events can carry a stale (or zero) location. Sample the cursor
    // once on key-down. The normal key owner handles repeats and release.
    CGPoint point,local;
    if(SLSGetCurrentCursorLocation(g_connection,&point)!=kCGErrorSuccess ||
       !isfinite(point.x) || !isfinite(point.y)) return 0;
    // Native hit regions may not have caught up to projected windows.
    // Never treat visible app content as a hole in the desktop.
    os_unfair_lock_lock(&hwm_resize_hit_lock);
    HWMDesktopHits *d=hwm_desktop_at_point(point);
    uint64_t space=d ? d->space : 0;
    for(size_t i=0;space && i<d->count;i++) {
        if(CGRectContainsPoint(d->occupied[i],point)) space=0;
    }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(!space) return 0;
    uint32_t wid=0;
    int owner=0,level=0;
    if(SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&wid,&owner)!=kCGErrorSuccess) return 0;
    if(owner==g_connection) hwm_plane_overlay_look_through(&point,&local,&wid,&owner);
    return wid && owner && owner!=g_connection &&
           SLSGetWindowLevel(g_connection,wid,&level)==kCGErrorSuccess &&
           level<=CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) ? space : 0;
}

/* The action bound to a key press, if any. */
static bool hwm_key_carries_function(int code)
{
    static const int keys[]={123,124,125,126, // arrows
        122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90}; // F1-F20
    for(size_t i=0;i<sizeof keys/sizeof *keys;i++) if(keys[i]==code) return true;
    return false;
}
static NSString *hwm_shortcut_at(CGEventRef event,int code,uint64_t *desktop)
{
    if(desktop) *desktop=0;
    if(code<0 || code>=128) return nil;
    CGEventFlags flags=CGEventGetFlags(event);
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    NSString *name=[snapshot actionForKeyCode:(unsigned short)code modifiers:(NSUInteger)flags];
    // macOS tags physical arrow and function keys with Function even without
    // an Fn chord (a laptop's top row needs Fn held to send F11 at all).
    if(!name && hwm_key_carries_function(code)) name=[snapshot actionForKeyCode:(unsigned short)code modifiers:((NSUInteger)flags&~NSEventModifierFlagFunction)];
    // An older terminal binding to this chord should not steal the key from
    // a document. Other explicit actions (including exec) retain priority.
    if((code==36 || code==76) && (flags&TanaShortcutModifiers)==kCGEventFlagMaskCommand &&
       (!name || [name isEqual:@"terminal"] || [name isEqual:@"terminal-keypad"])) {
        uint64_t space=hwm_desktop_terminal_space(snapshot);
        if(desktop) *desktop=space;
        name=space ? @"terminal" : nil;
    }
    name=hwm_key_action(name)!=HWM_KEY_APP ? [[name retain] autorelease] : nil;
    [snapshot release];
    return name;
}
static NSString *hwm_shortcut_action(CGEventRef event,int code)
{
    return hwm_shortcut_at(event,code,NULL);
}
