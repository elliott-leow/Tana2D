/* App rules can run while the model is placing a new window. A stale
 * title must never trigger an AX round trip on that thread. */
static bool hwm_rule_can_refresh(struct window *w)
{
    return w && w->ref && (!w->strip_ruled || w->strip_rule_waiting) &&
           w->strip_added>0 && hwm_now()-w->strip_added<4;
}

static void hwm_rule_title_ready(uint32_t wid)
{
    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(uintptr_t)wid,HWM_APPLY_RULE_LATE);
}

static NSString *hwm_rule_title(struct window *w,bool late)
{
    bool stale=false;
    NSString *title=w->ref ? hwm_ax_title_peek_window(w->id,w->ref,&stale) : nil;
    if(!stale && title) return title;
    // For a late notification, only the asynchronous cache for the current
    // AX element is authoritative. A reused window number is not enough.
    if(late) return nil;
    if(!stale && w->title && !w->title_stale && CFGetTypeID(w->title)==CFStringGetTypeID())
        return (NSString *)w->title;
    if(!hwm_rule_can_refresh(w)) return nil;
    (void)hwm_ax_title(w->id,w->ref,nil,hwm_now(),^(uint32_t wid,NSString *value) {
        (void)value;
        hwm_rule_title_ready(wid);
    });
    // A read requested by the browser or the labels could have finished
    // between the peek and registering the callback.
    title=hwm_ax_title_peek_window(w->id,w->ref,&stale);
    return stale ? nil : title;
}

static void hwm_rule_applied(struct window *w,bool by_title,bool matched)
{
    w->strip_ruled=true;
    // Apply a base app rule once, without losing a more specific title
    // match that arrives during the original four-second admission window.
    w->strip_rule_waiting=by_title && !matched;
}
