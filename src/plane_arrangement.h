#pragma once
#include "plane_values.h"

/* Reject malformed and foreign layouts as a whole before changing the plane. */
static bool hwm_arrangement_valid(id spec)
{
    if(![spec isKindOfClass:NSDictionary.class]) return false;
    double version=hwm_saved_number(spec[@"version"]);
    if(version!=1 && version!=2) return false;
    NSArray *strips=spec[@"strips"];
    if(![strips isKindOfClass:NSArray.class] || !strips.count || strips.count>HWM_SHELVES) return false;
    if(version==2 && !hwm_saved_camera_valid(spec[@"camera"])) return false;
    NSUInteger count=0;
    for(id strip in strips) {
        if(![strip isKindOfClass:NSDictionary.class] || ![strip[@"columns"] isKindOfClass:NSArray.class]) return false;
        for(id column in strip[@"columns"]) {
            if(![column isKindOfClass:NSDictionary.class] || ![column[@"windows"] isKindOfClass:NSArray.class] || ![column[@"windows"] count]) return false;
            double width=hwm_saved_number(column[@"width"]);
            if(column[@"width"] && !(width>0 && width<=1)) return false;
            if(version==2 && !column[@"width"]) return false;
            if(column[@"tabbed"] && ![column[@"tabbed"] isEqual:@YES] && ![column[@"tabbed"] isEqual:@NO]) return false;
            for(id row in column[@"windows"]) {
                if(![row isKindOfClass:NSDictionary.class] || ![row[@"app"] isKindOfClass:NSString.class] || ![row[@"app"] length] || [row[@"app"] length]>512) return false;
                double weight=hwm_saved_number(row[@"weight"]);
                if(row[@"weight"] && !(weight>0)) return false;
                if(version==2 && !row[@"weight"]) return false;
                if(version==2) {
                    double w=hwm_saved_number(row[@"width"]), h=hwm_saved_number(row[@"height"]);
                    if(!hwm_saved_geometry(row) || !(w>=160 && w<=20000) || !(h>=100 && h<=20000)) return false;
                }
                if(++count>4096) return false;
            }
        }
    }
    return count>0;
}
