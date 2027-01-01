/* Freeze the destination display at key-down for both launch paths. On a
 * window, the focused app decides whether we can use the key at all. */
static uint64_t hwm_return_space(bool *overWindow)
{
    if(overWindow) *overWindow=false;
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
    for(size_t i=0;overWindow && space && i<d->count;i++) {
        if(CGRectContainsPoint(d->occupied[i],point)) { *overWindow=true; break; }
    }
    os_unfair_lock_unlock(&hwm_resize_hit_lock);
    if(!overWindow || !space || *overWindow) return space;
    uint32_t wid=0;
    int owner=0,level=0;
    if(SLSFindWindowAndOwner(g_connection,0,1,0,&point,&local,&wid,&owner)!=kCGErrorSuccess) return 0;
    if(owner==g_connection) hwm_plane_overlay_look_through(&point,&local,&wid,&owner);
    if(!wid || !owner || owner==g_connection || SLSGetWindowLevel(g_connection,wid,&level)!=kCGErrorSuccess) return 0;
    *overWindow=level==CGWindowLevelForKey(kCGNormalWindowLevelKey) || level==CGWindowLevelForKey(kCGFloatingWindowLevelKey);
    return *overWindow || level<=CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) ? space : 0;
}

static bool hwm_return_available(void)
{
    return !hwm_paused && !hwm_suspended && !hwm_overview_active && !hwm_plane_select_click &&
           !atomic_load(&hwm_plane_hidden) && !mission_control_is_active() && !hwm_pinch_button_down();
}

static bool hwm_return_in_docs(bool *knownPage)
{
    *knownPage=false;
    uint32_t wid=atomic_load(&hwm_return_browser_window);
    if(!wid || wid!=atomic_load(&hwm_click_published_focus)) return false;
    // Tab changes invalidate the old title before AX can fetch the new one.
    bool stale=false;
    NSString *title=hwm_ax_title_peek(wid,&stale);
    *knownPage=!stale && title.length;
    return !*knownPage || [title localizedCaseInsensitiveContainsString:@"Google Docs"];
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
    // Resolve explicit bindings (including exec and jump) first. Older
    // terminal bindings on Command-Return follow the same app policy.
    if(code==36 || code==76) {
        CGEventFlags mods=flags&TanaShortcutModifiers;
        if(mods==kCGEventFlagMaskCommand && (!name || [name isEqual:@"terminal"] || [name isEqual:@"terminal-keypad"])) {
            name=nil;
            bool knownPage,overWindow;
            if(hwm_return_available() && !hwm_return_in_docs(&knownPage)) {
                uint64_t space=hwm_return_space(&overWindow);
                if(space && (overWindow ? hwm_focused_app_terminal(snapshot,knownPage) :
                             [snapshot boolAt:@"desktopTerminal" fallback:snapshot.shortcuts[@"terminal"]!=nil])) {
                    if(desktop) *desktop=space;
                    name=@"terminal";
                }
            }
        } else if(!name && mods==(kCGEventFlagMaskCommand|kCGEventFlagMaskShift) &&
                  [snapshot boolAt:@"maximizeReturn" fallback:snapshot.shortcuts[@"maximize"]!=nil] &&
                  hwm_return_available() && atomic_load(&hwm_click_published_focus)) {
            name=@"maximize";
        }
    }
    // The global binding needs only the destination. Don't repeat the
    // Command-Return hit test or wait until the model thread runs the action.
    if(desktop && !*desktop && ([name isEqual:@"terminal"] || [name isEqual:@"terminal-keypad"]))
        *desktop=hwm_return_space(NULL);
    name=hwm_key_action(name)!=HWM_KEY_APP ? [[name retain] autorelease] : nil;
    [snapshot release];
    return name;
}
static NSString *hwm_shortcut_action(CGEventRef event,int code)
{
    return hwm_shortcut_at(event,code,NULL);
}
