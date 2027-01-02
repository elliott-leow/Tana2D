/* Only cache for the duration of Quit. A display can move or disappear
 * between admission and exit, so the original global origin may be stale. */
typedef struct {
    unsigned count;
    struct { uint64_t space; CGRect bounds; } entries[16];
} HWMQuitDisplays;

static bool hwm_quit_valid_frame(CGRect frame)
{
    return hwm_position_valid(frame.origin.x) && hwm_position_valid(frame.origin.y) &&
           frame.size.width>0 && frame.size.width<=INT_MAX &&
           frame.size.height>0 && frame.size.height<=INT_MAX;
}

static CGRect hwm_quit_bounds(HWMQuitDisplays *displays,uint64_t space)
{
    if(!space) return CGRectZero;
    for(unsigned i=0;i<displays->count;++i)
        if(displays->entries[i].space==space) return displays->entries[i].bounds;
    uint32_t display=space_is_user(space) ? space_display_id(space) : 0;
    if(!display) return CGRectZero;
    CGRect bounds=display_bounds_constrained(display,false);
    if(!hwm_quit_valid_frame(bounds)) return CGRectZero;
    if(displays->count<sizeof(displays->entries)/sizeof(displays->entries[0])) {
        displays->entries[displays->count].space=space;
        displays->entries[displays->count++].bounds=bounds;
    }
    return bounds;
}

/* Leave a deliberately offset window alone if the top is still draggable.
 * Preserve its original size even when the new screen is smaller. */
static CGRect hwm_quit_reachable(CGRect frame,CGRect bounds)
{
    double x0=CGRectGetMinX(bounds),x1=CGRectGetMaxX(bounds);
    double y0=CGRectGetMinY(bounds),y1=CGRectGetMaxY(bounds);
    double width=frame.size.width,height=frame.size.height;
    double grip=fmin(64,width);
    if(frame.origin.x+width<x0+grip || frame.origin.x>x1-grip)
        frame.origin.x=fmax(x0,fmin(frame.origin.x,x1-width));
    if(frame.origin.y<y0 || frame.origin.y>y1-fmin(16,height))
        frame.origin.y=fmax(y0,fmin(frame.origin.y,y1-height));
    return frame;
}

static void hwm_quit_restore(struct window *window,HWMQuitDisplays *displays)
{
    if(!window->strip_remembered || !window_manager_is_window_eligible(window) ||
       window_check_flag(window,WINDOW_FULLSCREEN)) return;
    uint64_t current=window_space(window->id);
    if(current && !space_is_user(current)) return;

    uint64_t original=window->strip_original_space;
    CGRect bounds=hwm_quit_bounds(displays,original);
    if(CGRectIsEmpty(bounds) || (current!=original &&
       !scripting_addition_move_window_to_space(original,window->id))) {
        bounds=hwm_quit_bounds(displays,current);
    }
    if(!CGRectIsEmpty(bounds)) {
        CGRect frame=window->strip_original_frame;
        if(hwm_quit_valid_frame(frame) ||
           (SLSGetWindowBounds(g_connection,window->id,&frame)==kCGErrorSuccess && hwm_quit_valid_frame(frame))) {
            frame=hwm_quit_reachable(frame,bounds);
            window_manager_set_window_frame(window,frame.origin.x,frame.origin.y,frame.size.width,frame.size.height);
            scripting_addition_move_window(window->id,frame.origin.x,frame.origin.y);
        }
    }
    // The helper accepts CGWindowLevelKey, even if geometry could not be recovered.
    scripting_addition_set_layer(window->id,window->strip_original_layer);
}
