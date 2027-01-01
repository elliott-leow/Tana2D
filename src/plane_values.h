#pragma once

#import <Foundation/Foundation.h>
#include <CoreGraphics/CGGeometry.h>
#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>

/* Validate external input at the boundary. A finite double can still be
 * too large to keep even quarter-point positions distinct. Never clamp a
 * real pan or substitute a different window for an invalid identifier. */
static inline bool hwm_position_valid(double v)
{
    return isfinite(v) && fabs(v)<0x1p51;
}
static inline bool hwm_id_valid(double v)
{
    return v>=1 && v<=UINT32_MAX && v==floor(v);
}
static inline double hwm_saved_number(id value)
{
    if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((CFTypeRef)value)==CFBooleanGetTypeID()) return NAN;
    double v=[value doubleValue];
    return hwm_position_valid(v) ? v : NAN;
}
static inline bool hwm_saved_identity(id entry)
{
    if(![entry isKindOfClass:NSDictionary.class]) return false;
    double pid=hwm_saved_number(entry[@"pid"]);
    return hwm_id_valid(hwm_saved_number(entry[@"id"])) && pid>=1 && pid<=INT_MAX && pid==floor(pid);
}
static inline bool hwm_saved_geometry(id entry)
{
    return [entry isKindOfClass:NSDictionary.class] &&
        isfinite(hwm_saved_number(entry[@"x"])) && isfinite(hwm_saved_number(entry[@"y"]));
}
static inline bool hwm_saved_camera_valid(id entry)
{
    if(!hwm_saved_geometry(entry)) return false;
    // Fit-all views may legitimately go below the interactive zoom floor.
    double scale=hwm_saved_number(entry[@"scale"]);
    return scale>=DBL_EPSILON && scale<=1;
}
static inline int hwm_saved_mark(id key)
{
    if(![key isKindOfClass:NSString.class] || [key length]>3) return -1;
    int code=[key intValue];
    return code>=0 && code<128 && [key isEqual:@(code).stringValue] ? code : -1;
}

/* CGRectNull contains infinities. A stale or failed WindowServer query
 * should return an explicit invalid flag, never an exception in the daemon. */
static inline bool hwm_report_frame(CGRect *frame,bool available)
{
    if(available && isfinite(frame->origin.x) && isfinite(frame->origin.y) &&
       isfinite(frame->size.width) && isfinite(frame->size.height) &&
       frame->size.width>0 && frame->size.height>0) return true;
    *frame=CGRectZero;
    return false;
}
static inline NSData *hwm_encode_json(id object)
{
    if(!object || ![NSJSONSerialization isValidJSONObject:object]) return nil;
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
}
