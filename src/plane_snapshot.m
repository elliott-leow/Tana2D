/* A WindowServer bounds call usually takes much less than a millisecond, but
 * it can block for half a second. Never wait that long on the input loop.
 * At most one copy is outstanding. Its worker owns only ids and values. */
static bool hwm_snapshot_rect_valid(CGRect r)
{
    return !CGRectIsNull(r) && isfinite(r.origin.x) && isfinite(r.origin.y) &&
           isfinite(r.size.width) && isfinite(r.size.height) && r.size.width>0 && r.size.height>0;
}
/* Native dragging needs the anchor and presentation from one instant.
 * Bound the wait as for the camera below. Only the event thread submits
 * work. If a read misses its deadline, leave that one worker alone and
 * discard its answer: even the next mouse event may be a different press.
 * Return -1 for a late read, 0 for a missing window, 1 for a fresh pair. */
static int hwm_drag_read_frames(uint32_t wid,CGRect *native,CGRect *shown)
{
    static dispatch_group_t group;
    static CGRect anchor,presentation;
    static bool found;
    if(!group) group=dispatch_group_create();
    if(dispatch_group_wait(group,DISPATCH_TIME_NOW)) return -1;
    dispatch_group_async(group,dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE,0),^{
        found=hwm_plane_window_frames(wid,&anchor,&presentation);
    });
    if(dispatch_group_wait(group,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_MSEC))) return -1;
    if(!found || !hwm_snapshot_rect_valid(anchor) || !hwm_snapshot_rect_valid(presentation)) return 0;
    *native=anchor; *shown=presentation;
    return true;
}

typedef struct {
    uint32_t id;
    const void *identity;
    CGRect desired,native,shown;
} HWMFrameSample;
typedef struct {
    dispatch_group_t done;
    uint64_t epoch,started;
    int count;
    HWMFrameSample samples[];
} HWMFrameRead;
static HWMFrameRead *hwm_pending_read;
static void hwm_read_sample(HWMFrameRead *read)
{
    for(int base=0;base<read->count;base+=64) {
        uint32_t ids[64]; CGRect native[64],shown[64]; bool found[64];
        int n=MIN(64,read->count-base);
        for(int i=0;i<n;i++) ids[i]=read->samples[base+i].id;
        hwm_zoom_read_bounds(ids,n,native,shown,found);
        for(int i=0;i<n;i++) {
            read->samples[base+i].native=found[i] && hwm_snapshot_rect_valid(native[i]) ? native[i] : CGRectNull;
            read->samples[base+i].shown=found[i] && hwm_snapshot_rect_valid(shown[i]) ? shown[i] : CGRectNull;
        }
    }
}
static bool hwm_finish_sample(HWMFrameRead *read,HWMNativeTile *tiles,int count,uint64_t epoch)
{
    bool current=count==read->count && epoch==read->epoch &&
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-read->started<50*NSEC_PER_MSEC;
    for(int i=0;current && i<count;i++)
        current=read->samples[i].id==tiles[i].window->id && read->samples[i].identity==tiles[i].window &&
                CGRectEqualToRect(read->samples[i].desired,tiles[i].desired);
    if(current) for(int i=0;i<count;i++) {
        tiles[i].native=read->samples[i].native; tiles[i].shown=read->samples[i].shown;
    }
    dispatch_release(read->done); free(read); hwm_pending_read=NULL;
    return current;
}
static bool hwm_zoom_snapshot(HWMNativeTile *tiles,int count,uint64_t epoch)
{
    if(hwm_pending_read) {
        if(dispatch_group_wait(hwm_pending_read->done,DISPATCH_TIME_NOW)) return count==0;
        if(hwm_finish_sample(hwm_pending_read,tiles,count,epoch)) return true;
    }
    if(!count) return true;
    HWMFrameRead *read=malloc(sizeof(*read)+count*sizeof(HWMFrameSample));
    if(!read) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_MSEC),dispatch_get_main_queue(),^{hwm_wake();}); return false; }
    read->done=dispatch_group_create(); read->count=count; read->epoch=epoch;
    for(int i=0;i<count;i++) {
        read->samples[i].id=tiles[i].window->id;
        read->samples[i].identity=tiles[i].window;
        read->samples[i].desired=tiles[i].desired;
    }
    read->started=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dispatch_queue_t queue=dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE,0);
    dispatch_group_async(read->done,queue,^{hwm_read_sample(read);});
    if(dispatch_group_wait(read->done,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_MSEC))) {
        hwm_pending_read=read;
        dispatch_group_notify(read->done,queue,^{ hwm_wake(); });
        return false;
    }
    if(hwm_finish_sample(read,tiles,count,epoch)) return true;
    hwm_wake(); return false;
}
