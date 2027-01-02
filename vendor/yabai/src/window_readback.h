#pragma once

/* WindowServer can retire a window between enumeration and readback.
 * Failed reads must never reuse the previous window's data, print NaN or
 * choose a display from uninitialized coordinates. */
static inline bool window_real_frame(CGRect frame)
{
    return isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
           isfinite(frame.size.width) && isfinite(frame.size.height) &&
           frame.size.width > 0 && frame.size.height > 0 && !CGRectIsInfinite(frame);
}

static inline CGRect window_query_frame(uint32_t wid, CGRect fallback)
{
    CGRect frame = CGRectZero;
    if (SLSGetWindowBounds(g_connection, wid, &frame) == kCGErrorSuccess && window_real_frame(frame)) return frame;
    return window_real_frame(fallback) ? fallback : CGRectZero;
}

static inline char *window_query_name(pid_t pid, char *buffer, uint32_t capacity)
{
    if (pid <= 0 || proc_name(pid, buffer, capacity) <= 0) return "";
    return buffer;
}

static inline char *window_query_text(char *text)
{
    if (!text || !*text) return "";
    char *escaped = ts_string_escape(text);
    return escaped ? escaped : text;
}

static inline char *window_string_ts(CFTypeRef value)
{
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return "";
    char *text = ts_cfstring_copy(value);
    return text ? text : "";
}
