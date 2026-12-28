/* Display-clock transitions for floating windows and safe closure. */
static bool hwm_close_fade=true;
static int hwm_close_style; /* 1 sinks as it fades */
/* Set wherever a float glide or closing starts. While it is clear no
 * window can need those renderers, so a frame skips walking every window for
 * them; hwm_render_transitions clears it once a walk finds nothing left. */
static bool hwm_transitions_live;

static CGRect hwm_mix_frame(CGRect from,CGRect to,double p)
{
    return CGRectMake(round(from.origin.x+(to.origin.x-from.origin.x)*p),
                      round(from.origin.y+(to.origin.y-from.origin.y)*p),
                      round(from.size.width+(to.size.width-from.size.width)*p),
                      round(from.size.height+(to.size.height-from.size.height)*p));
}

/* Plane zoom is a compositor-only transform. Before a window leaves plane
 * ownership, restore its native transform so floating, pause, unmanage and
 * shutdown never inherit a stale scaled or translated surface. */
static bool hwm_plane_reset_transform(struct window *w)
{
    if(!w || !w->strip_plane_scaled) return true;
    hwm_batch_begin();
    bool queued=scripting_addition_set_plane_transform(w->id,NAN,NAN,1);
    /* A queue acceptance is not a reset. Force the current (possibly outer)
     * batch to acknowledge the clear before an ownership transition can drop
     * this window from the renderer. */
    bool accepted=queued && hwm_batch_settle();
    hwm_batch_end();
    if(!accepted) {
        w->strip_transform_dirty=true;
        return false;
    }
    w->strip_plane_scaled=false;
    return true;
}

/* Restore several native transforms in one compositor transaction and one
 * acknowledgement, so windows that are ready together hand over together. */
static void hwm_plane_reset_transforms(struct window **list,int count)
{
    if(count<=0) return;
    hwm_batch_begin();
    bool queued=true;
    for(int i=0;i<count;i++) if(list[i]->strip_plane_scaled) queued&=scripting_addition_set_plane_transform(list[i]->id,NAN,NAN,1);
    bool accepted=queued && hwm_batch_settle();
    hwm_batch_end();
    for(int i=0;i<count;i++) {
        if(accepted) list[i]->strip_plane_scaled=false;
        else list[i]->strip_transform_dirty=true;
    }
}

static void hwm_plane_reset_all_transforms(void)
{
    table_for(struct window *w,g_window_manager.window, { (void)hwm_plane_reset_transform(w); })
}

static void hwm_float_to(struct window *w,CGRect target)
{
    CGRect source=w->strip_float_animating ? w->strip_float_last : CGRectNull;
    if(CGRectIsNull(source) && SLSGetWindowBounds(g_connection,w->id,&source)!=kCGErrorSuccess) source=w->frame;
    w->strip_float_from=source; w->strip_float_last=source;
    w->strip_float_target=target; w->strip_float_start=hwm_now();
    w->strip_float_animating=true; hwm_transitions_live=true; hwm_wake();
}

static bool hwm_render_floating(double now)
{
    bool active=false;
    table_for(struct window *w,g_window_manager.window, {
        if(!w->strip_float_animating) continue;
        bool managed=window_manager_find_managed_window(&g_window_manager,w)!=NULL;
        if(managed || window_check_flag(w,WINDOW_MINIMIZE) || window_check_flag(w,WINDOW_FULLSCREEN) ||
           w->application->is_hidden || g_mouse_state.window==w) {
            w->strip_float_animating=false;
            /* A floating window has no plane renderer to reveal it later. */
            if(!managed && w->strip_offscreen) hwm_visibility_set(w,false,CGRectNull);
            continue;
        }
        double elapsed=now-w->strip_float_start;
        CGRect f=hwm_mix_frame(w->strip_float_from,w->strip_float_target,hstrip_spring_progress(elapsed,hwm_duration));
        CGRect last=w->strip_float_last;
        struct view *view=hwm_view();
        bool hidden=view && !CGRectIntersectsRect(f,hwm_screen(view));
        if(hidden) hwm_visibility_set(w,true,f);
        if(!CGSizeEqualToSize(f.size,last.size)) {
            ++hwm_resize_operations;
            hwm_resize_submit(w,f,true);
        }
        bool move_failed=false;
        if(w->strip_offscreen || !CGRectEqualToRect(f,last)) {
            if(!scripting_addition_move_window(w->id,f.origin.x,f.origin.y)) {
                ++hwm_move_failures; hwm_backend_ok=false; move_failed=true;
            } else { w->strip_float_last=f; if(!hidden) hwm_visibility_set(w,false,f); }
        }
        w->strip_float_animating=elapsed<hwm_duration ||
            ((hwm_resize_busy(w) || move_failed) && elapsed<hwm_duration+1);
        /* A failed final placement must not strand a floating interactive
         * window at alpha zero after the bounded retry period. */
        if(move_failed && !w->strip_float_animating && w->strip_offscreen)
            hwm_visibility_set(w,false,CGRectNull);
        active|=w->strip_float_animating;
    })
    return active;
}

static const double HWMCloseDuration=.15;
static void hwm_close_animated(struct window *w)
{
    if(w->strip_close_pending) return;
    float alpha=1;
    if(SLSGetWindowAlpha(g_connection,w->id,&alpha)!=kCGErrorSuccess) alpha=1;
    w->strip_close_alpha=alpha; w->strip_close_start=hwm_now();
    w->strip_close_pending=true; hwm_transitions_live=true;
    // One request: the helper fades on its own clock, so the fade stays even
    // whatever else this frame is doing.
    scripting_addition_set_opacity(w->id,0,hwm_duration>.01 && hwm_close_fade ? HWMCloseDuration : 0);
    if(hwm_close_style==1 && hwm_duration>.01 && w->strip_close_ghost) {
        // A ghost has left the layout, so its own spring is free to carry it down.
        double elapsed=hwm_now()-w->strip_start, unused;
        w->strip_from_x=hwm_window_sample(w->strip_from_x,w->strip_world_x,w->strip_vel_x,elapsed,hwm_window_zeta,&unused);
        w->strip_from_y=hwm_window_sample(w->strip_from_y,w->strip_world_y,w->strip_vel_y,elapsed,hwm_window_zeta,&unused);
        w->strip_from_width=w->strip_width; w->strip_from_height=w->strip_height;
        w->strip_world_x=w->strip_from_x; w->strip_world_y=w->strip_from_y+fmin(120,w->strip_height*.12);
        w->strip_vel_x=w->strip_vel_y=w->strip_vel_width=w->strip_vel_height=0; w->strip_start=hwm_now();
    }
    hwm_wake();
}

static bool hwm_render_closing(double now)
{
    bool active=false;
    table_for(struct window *w,g_window_manager.window, {
        if(w->strip_close_restore_at>0) {
            /* Still here after the request had time to land: the application
             * declined, or is asking first (a save sheet). */
            if(now>=w->strip_close_restore_at) {
                w->strip_close_restore_at=0;
                /* What it had when the close began, unless that was caught
                 * mid-fade at nothing: then what its state says it should be. */
                float alpha=w->strip_offscreen ? 0 :
                    (w->strip_close_alpha>.05f ? w->strip_close_alpha : hwm_window_alpha(w));
                if(!scripting_addition_set_opacity(w->id,alpha,.14)) hwm_alpha_resync=true;
            }
            else active=true;
        }
        if(!w->strip_close_pending) continue;
        double t=(now-w->strip_close_start)/HWMCloseDuration;
        if(t<1) active=true;
        else {
            w->strip_close_pending=false;
            // AXClose preserves normal save prompts. Opacity comes back if
            // the application refuses to close or presents a confirmation,
            // but not at once: restored with the request, an application
            // that takes a moment to close (Electron, close animations)
            // faded back in over its neighbours before it went.
            hwm_close_submit(w);
            w->strip_close_restore_at=now+.3; active=true;
        }
    })
    return active;
}

static bool hwm_render_transitions(double now)
{
    if(!hwm_transitions_live) return false;
    bool active=hwm_render_floating(now);
    active|=hwm_render_closing(now);
    if(!active) hwm_transitions_live=false;
    return active;
}

static void hwm_cancel_closing(void)
{
    table_for(struct window *w,g_window_manager.window, {
        if(!w->strip_close_pending && w->strip_close_restore_at<=0) continue;
        w->strip_close_pending=false; w->strip_close_restore_at=0;
        /* Offscreen windows remain hidden. A fade that began at zero is not
         * a useful restore target for a visible window. */
        float alpha=w->strip_offscreen ? 0 :
            (w->strip_close_alpha>.05f ? w->strip_close_alpha : hwm_window_alpha(w));
        if(!scripting_addition_set_opacity(w->id,alpha,0)) hwm_alpha_resync=true;
    })
}
