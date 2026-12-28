#pragma once
#import <Cocoa/Cocoa.h>
#include <string.h>

/* Keep shortcut validation and the daemon dispatcher on the same set of
 * commands. Internal event tokens are never global keyboard shortcuts. */
static bool hwm_navigation_command(const char *name)
{
    return !strcmp(name,"view-back") || !strcmp(name,"view-forward") || !strcmp(name,"save-view") ||
        !strcmp(name,"recall-view") || !strncmp(name,"save-place:",11) || !strncmp(name,"visit-place:",12) ||
        !strncmp(name,"remove-place:",13) || !strncmp(name,"summon:",7) || !strcmp(name,"return-window") ||
        !strcmp(name,"mark-window") || !strcmp(name,"clear-marks") || !strcmp(name,"group-windows") || !strcmp(name,"tile-marked");
}
/* Unknown daemon tokens must not commit a pending navigation. */
static bool hwm_named_action_requires_navigation_flush(const char *name)
{
    if(!name) return false;
    if(hwm_navigation_command(name)) return true;
    if(!strcmp(name,"reload-config") || !strcmp(name,"arrange-grid") || !strcmp(name,"tile-screen") || !strcmp(name,"maximize") ||
       !strcmp(name,"select-window") || !strcmp(name,"select-window-alt") || !strcmp(name,"fit-all") ||
       !strcmp(name,"fit-focused") || !strcmp(name,"actual-size") || !strcmp(name,"quit") ||
       !strcmp(name,"commands") || !strcmp(name,"palette") || !strcmp(name,"remember-width") || !strcmp(name,"pinch-app") ||
       !strcmp(name,"remember-floating") || !strcmp(name,"remember-beside") || !strcmp(name,"float") ||
       !strcmp(name,"full") || !strcmp(name,"center") || !strcmp(name,"home") || !strcmp(name,"pause") ||
       !strcmp(name,"reflow") || !strcmp(name,"close") || !strcmp(name,"terminal") || !strcmp(name,"browser") ||
       !strcmp(name,"swap-left") || !strcmp(name,"swap-right") || !strcmp(name,"float-alt") || !strcmp(name,"full-alt") || !strcmp(name,"terminal-keypad") ||
       !strcmp(name,"full-keypad") || !strcmp(name,"undo") || !strcmp(name,"redo") || !strcmp(name,"preset-width") ||
       !strcmp(name,"previous") || !strcmp(name,"utility-mark") || !strcmp(name,"utility") ||
       !strcmp(name,"mark") || !strcmp(name,"jump-mark") || !strcmp(name,"find-window") || !strcmp(name,"tidy")) return true;
    return !strncmp(name,"exec:",5) || !strncmp(name,"jump:",5) || !strncmp(name,"goto:",5) ||
           !strncmp(name,"layout-load:",12) || !strncmp(name,"layout-save:",12);
}

/* Preserve ownership and the original action through autorepeat. Changing
 * modifiers while holding an arrow cannot turn focus movement into a move. */
enum { HWM_KEY_APP, HWM_KEY_ONCE, HWM_KEY_DRAG_SPACE, HWM_KEY_OVERVIEW, HWM_KEY_DIRECTION };
static uint8_t hwm_key_action(NSString *action)
{
    const char *name=action.UTF8String;
    if(!name || !*name || strlen(name)!=[action lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return HWM_KEY_APP;
    static const char *directions[]={"left","right","up","down","move-left","move-right","move-up","move-down","swap-left","swap-right"};
    for(size_t i=0;i<sizeof directions/sizeof *directions;i++)
        if(!strcmp(name,directions[i])) return (uint8_t)(HWM_KEY_DIRECTION+i);
    if(!strcmp(name,"overview") || !strcmp(name,"overview-close") || !strcmp(name,"setup") ||
       !strcmp(name,"fullscreen") || !strcmp(name,"mouse-mode") || !strcmp(name,"spring-browse")) return HWM_KEY_ONCE;
    if(!hwm_named_action_requires_navigation_flush(name)) return HWM_KEY_APP;
    const char *arg=strchr(name,':');
    if(!arg) return HWM_KEY_ONCE;
    arg++;
    if(!*arg || !arg[strspn(arg," \t\r\n")]) return HWM_KEY_APP;
    if(!strncmp(name,"goto:",5) || !strncmp(name,"summon:",7)) {
        if(arg[strspn(arg,"0123456789")]) return HWM_KEY_APP;
        unsigned long long wid=strtoull(arg,NULL,10);
        if(!wid || wid>UINT32_MAX) return HWM_KEY_APP;
    }
    if(!strncmp(name,"jump:",5) && strcspn(arg,"\t")<=strspn(arg," ")) return HWM_KEY_APP;
    return HWM_KEY_ONCE;
}
static bool hwm_key_may_repeat(uint8_t held,uint8_t current)
{
    return held>=HWM_KEY_DIRECTION && held==current;
}

static bool hwm_key_plain(CGEventRef event,int code)
{
    return CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==code &&
        !(CGEventGetFlags(event)&(kCGEventFlagMaskCommand|kCGEventFlagMaskAlternate|kCGEventFlagMaskControl|
                                   kCGEventFlagMaskShift|kCGEventFlagMaskSecondaryFn));
}
static uint8_t hwm_keys[128];
static uint8_t hwm_key_release(int code)
{
    if(code<0 || code>=128) return HWM_KEY_APP;
    uint8_t claimed=hwm_keys[code]; hwm_keys[code]=HWM_KEY_APP;
    return claimed;
}
