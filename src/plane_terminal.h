#pragma once

/* A launch can outlast a trip to another display. Match only new Ghostty
 * windows, in request order. A canceled launch must expire, and an
 * unrelated application must never consume a terminal's destination. */
typedef struct { uint64_t space; uint32_t display; double time; uint64_t token; } HWMTerminalRequest;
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
static uint64_t hwm_terminal_expect(uint64_t space,uint32_t display,double now)
{
    if(!space || !display) return 0;
    if(hwm_terminal_count==sizeof hwm_terminal_requests/sizeof *hwm_terminal_requests)
        hwm_terminal_remove(0);
    hwm_terminal_requests[hwm_terminal_count++]=(HWMTerminalRequest){space,display,now,++hwm_terminal_serial};
    return hwm_terminal_serial;
}
static bool hwm_terminal_pending(double now)
{
    while(hwm_terminal_count && now-hwm_terminal_requests[0].time>5) hwm_terminal_remove(0);
    return hwm_terminal_count!=0;
}
static HWMTerminalRequest hwm_terminal_take(NSString *bundle,double now)
{
    if(!hwm_terminal_pending(now) || ![bundle isEqual:@"com.mitchellh.ghostty"]) return (HWMTerminalRequest){0};
    return hwm_terminal_remove(0);
}
