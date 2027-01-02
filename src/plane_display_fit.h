#pragma once
#include "plane_values.h"

/* A fitted dimension is temporary. Keep the size from before the first
 * constraint, but let a subsequent user/app resize replace it independently
 * on each axis. Native frames can round to whole points. */
static inline double hwm_display_preference(double current,double fitted,double preferred)
{
    return fitted>0 && fabs(current-fitted)<=1 && preferred>fitted ? preferred : current;
}

static inline CGSize hwm_display_preferred_size(struct window *w)
{
    CGSize fitted=w->strip_display_fitted,preferred=w->strip_display_preferred;
    return CGSizeMake(hwm_display_preference(w->strip_width,fitted.width,preferred.width),
                      hwm_display_preference(w->strip_height,fitted.height,preferred.height));
}

static inline void hwm_display_read_preference(struct window *w,NSDictionary *entry)
{
    double width=hwm_saved_number(entry[@"preferred_width"]),height=hwm_saved_number(entry[@"preferred_height"]);
    w->strip_display_fitted=CGSizeMake(w->strip_width,w->strip_height);
    w->strip_display_preferred=CGSizeMake(width>w->strip_width && width<=20000 ? width : 0,
                                         height>w->strip_height && height<=20000 ? height : 0);
}

// Until the app acknowledges the AX resize, its old native size must
// not overwrite this placement on the first frame at 100%.
static inline void hwm_display_request_size(struct window *w)
{
    w->strip_native_resize_pending=false;
    if(!hwm_zoom_restore_sizes) hwm_zoom_restore_sizes=[NSMutableSet new];
    [hwm_zoom_restore_sizes addObject:@(w->id)];
}

/* Use the padded work area in macOS points at native zoom. Zooming the
 * workspace must never change the app's font size, grid or native bounds.
 * Run on placement only, never during a pan or a normal layout pass. */
static inline void hwm_display_fit_window(struct window *w,CGRect bounds)
{
    if(!window_can_resize(w) || !(w->strip_width>0 && w->strip_height>0) ||
       !isfinite(w->strip_width) || !isfinite(w->strip_height) ||
       !isfinite(bounds.size.width) || !isfinite(bounds.size.height) ||
       bounds.size.width<160 || bounds.size.height<=100) return;
    CGSize preferred=hwm_display_preferred_size(w);
    CGSize fitted=CGSizeMake(fmin(preferred.width,fmax(w->strip_min_width,floor(bounds.size.width))),
                             fmin(preferred.height,floor(bounds.size.height)));
    w->strip_display_preferred=preferred;
    w->strip_display_fitted=fitted;
    if(w->strip_width==fitted.width && w->strip_height==fitted.height) return;
    w->strip_width=fitted.width;
    w->strip_height=fitted.height;
    hwm_display_request_size(w);
}
