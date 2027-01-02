#pragma once

/* A new installation needs a working shortcut even without Ghostty.
 * Never substitute another launcher for a user-supplied command. */
static NSString *hwm_terminal_default(bool ghostty)
{
    return ghostty ? @"/usr/bin/open -n -b com.mitchellh.ghostty" : @"/usr/bin/open -n -b com.apple.Terminal";
}

/* A launch can outlast a trip to another display. Match in request order
 * within each app, even if a second launcher finishes first. */
typedef enum { HWM_TERM_UNKNOWN, HWM_TERM_GHOSTTY, HWM_TERM_APPLE } HWMTerminalApp;
static HWMTerminalApp hwm_terminal_app(NSString *bundle)
{
    if([bundle isEqual:@"com.mitchellh.ghostty"]) return HWM_TERM_GHOSTTY;
    if([bundle isEqual:@"com.apple.Terminal"]) return HWM_TERM_APPLE;
    return HWM_TERM_UNKNOWN;
}
typedef struct {
    uint64_t space; uint32_t display; double time; uint64_t token; HWMTerminalApp app;
    uint32_t opener; pid_t opener_pid; double opener_added;
    HWMPlaneCamera camera;
} HWMTerminalRequest;
static HWMTerminalRequest hwm_terminal_requests[8];
static size_t hwm_terminal_count;
static uint64_t hwm_terminal_serial;

static HWMTerminalRequest hwm_terminal_remove(size_t index)
{
    HWMTerminalRequest request=hwm_terminal_requests[index];
    --hwm_terminal_count;
    memmove(hwm_terminal_requests+index,hwm_terminal_requests+index+1,(hwm_terminal_count-index)*sizeof(request));
    return request;
}
static void hwm_terminal_cancel(uint64_t token)
{
    for(size_t i=0;i<hwm_terminal_count;i++)
        if(hwm_terminal_requests[i].token==token) { hwm_terminal_remove(i); return; }
}
static uint64_t hwm_terminal_expect(uint64_t space,uint32_t display,double now,HWMTerminalApp app,struct window *opener)
{
    if(!space || !display || !app) return 0;
    if(hwm_terminal_count==sizeof hwm_terminal_requests/sizeof *hwm_terminal_requests)
        hwm_terminal_remove(0);
    HWMTerminalRequest request={.space=space,.display=display,.time=now,.token=++hwm_terminal_serial,.app=app};
    if(opener && opener->application) {
        request.opener=opener->id; request.opener_pid=opener->application->pid; request.opener_added=opener->strip_added;
        request.camera=(HWMPlaneCamera){opener->strip_last_offset,opener->strip_last_camera_y,opener->strip_last_plane_scale};
    }
    hwm_terminal_requests[hwm_terminal_count++]=request;
    return hwm_terminal_serial;
}
static bool hwm_terminal_pending(double now)
{
    while(hwm_terminal_count && now-hwm_terminal_requests[0].time>5) hwm_terminal_remove(0);
    return hwm_terminal_count!=0;
}
static HWMTerminalRequest hwm_terminal_take(NSString *bundle,double now)
{
    if(!hwm_terminal_pending(now)) return (HWMTerminalRequest){0};
    HWMTerminalApp app=hwm_terminal_app(bundle);
    for(size_t i=0;i<hwm_terminal_count;i++)
        if(hwm_terminal_requests[i].app==app) return hwm_terminal_remove(i);
    return (HWMTerminalRequest){0};
}
