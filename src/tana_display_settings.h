#pragma once
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "tana_config.h"

/* Use the same persistent UUID as layout.json. Display numbers, the main
 * screen and the desktop Space can all change on a reconnect. */
static NSString *tana_screen_uuid(NSScreen *screen)
{
    CGDirectDisplayID did=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(did);
    if(!uuid) return nil;
    NSString *text=[(NSString *)CFUUIDCreateString(NULL,uuid) autorelease];
    CFRelease(uuid);
    return text;
}

static NSArray *tana_screens(void)
{
    NSMutableArray *out=[NSMutableArray array];
    for(NSScreen *s in NSScreen.screens) {
        NSString *uuid=tana_screen_uuid(s);
        if(!uuid) continue;
        CGDirectDisplayID did=[s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        CGRect frame=CGDisplayBounds(did);
        [out addObject:@{@"uuid":uuid,@"name":s.localizedName,@"main":@(CGDisplayIsMain(did)!=0),
                         @"x":@(frame.origin.x),@"y":@(frame.origin.y),
                         @"width":@(frame.size.width),@"height":@(frame.size.height)}];
    }
    return out;
}

static NSDictionary *tana_display_ranges(void)
{
    return @{@"swipeGain":@[@.4,@3],@"wheelGain":@[@.4,@3],@"pinchGain":@[@.4,@3],
             @"edgePanSensitivity":@[@.25,@3],@"edgePanDelay":@[@0,@.8]};
}

/* UUID text is case-insensitive. Preserve an existing spelling so editing a
 * hand-written lowercase UUID never creates a second entry for the display. */
static NSString *tana_display_key(NSDictionary *displays, NSString *uuid)
{
    if (![displays isKindOfClass:NSDictionary.class] || !uuid.length) return uuid;
    if (displays[uuid]) return uuid;
    for (id key in displays) if ([key isKindOfClass:NSString.class] && [key caseInsensitiveCompare:uuid]==NSOrderedSame) return key;
    return uuid;
}

/* A patch only owns one property of one screen at a time. Keep settings for
 * disconnected monitors, and remove overrides when choosing global speeds. */
static BOOL tana_set_display_option(NSMutableDictionary *settings,NSString *path,id value)
{
    NSArray *parts=[path componentsSeparatedByString:@"."];
    if(parts.count!=3 || ![parts[0] isEqual:@"displays"] || ![[[NSUUID alloc] initWithUUIDString:parts[1]] autorelease]) return NO;
    NSString *uuid=parts[1],*key=parts[2];
    NSArray *range=tana_display_ranges()[key];
    BOOL indicator=[key isEqual:@"pointerHighlight"];
    if(!range && !indicator) return NO;
    if(value!=NSNull.null) {
        if(indicator) {
            if(![@[@"off",@"entry",@"moving"] containsObject:value]) return NO;
        } else if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
        if(range && (!isfinite([value doubleValue]) || [value doubleValue]<[range[0] doubleValue] || [value doubleValue]>[range[1] doubleValue])) return NO;
    }
    NSDictionary *existing=settings[@"displays"];
    if(existing && ![existing isKindOfClass:NSDictionary.class]) return NO;
    uuid=tana_display_key(existing,uuid);
    if(existing[uuid] && ![existing[uuid] isKindOfClass:NSDictionary.class]) return NO;
    NSMutableDictionary *all=[[existing mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *options=[[all[uuid] mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
    if(value==NSNull.null) [options removeObjectForKey:key]; else options[key]=value;
    if(options.count) all[uuid]=options; else [all removeObjectForKey:uuid];
    if(all.count) settings[@"displays"]=all; else [settings removeObjectForKey:@"displays"];
    return YES;
}

static double tana_display_number(TanaConfigSnapshot *snapshot,NSString *uuid,NSString *key,double fallback)
{
    NSArray *limits=tana_display_ranges()[key];
    double low=[limits[0] doubleValue], high=[limits[1] doubleValue];
    double global=[snapshot numberAt:key fallback:fallback minimum:low maximum:high];
    if(!uuid.length) return global;
    NSString *actual=tana_display_key([snapshot valueAt:@"displays"],uuid);
    NSString *path=[NSString stringWithFormat:@"displays.%@.%@",actual,key];
    return [snapshot numberAt:path fallback:global minimum:low maximum:high];
}

typedef enum { TanaLocatorOff, TanaLocatorEntry, TanaLocatorMoving } TanaLocatorMode;
static TanaLocatorMode tana_display_indicator(TanaConfigSnapshot *snapshot,NSString *uuid)
{
    NSString *actual=tana_display_key([snapshot valueAt:@"displays"],uuid);
    NSString *name=[snapshot stringAt:[NSString stringWithFormat:@"displays.%@.pointerHighlight",actual ?: @""] fallback:@"entry"];
    return [name isEqual:@"off"] ? TanaLocatorOff : [name isEqual:@"moving"] ? TanaLocatorMoving : TanaLocatorEntry;
}

/* The event tap runs on the main run loop. Highlight the physical crossing
 * even when a gesture or drag has locked the camera to a different screen.
 * A pointer sample never queries WindowServer or activates a window. */
typedef struct { CGDirectDisplayID display; CGRect frame; TanaLocatorMode mode; } TanaLocatorScreen;
static TanaLocatorScreen tana_locator_screens[16];
static NSUInteger tana_locator_count;
static CGDirectDisplayID tana_locator_current;
static _Atomic uint32_t tana_locator_wid;
static double tana_locator_until;
static BOOL tana_locator_running;
static void tana_locator_configure(TanaConfigSnapshot *snapshot)
{
    tana_locator_count=0;
    NSPoint cursor=NSEvent.mouseLocation;
    for(NSScreen *s in NSScreen.screens) {
        if(tana_locator_count>=sizeof(tana_locator_screens)/sizeof(tana_locator_screens[0])) break;
        CGDirectDisplayID did=[s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        if(NSPointInRect(cursor,s.frame)) tana_locator_current=did;
        tana_locator_screens[tana_locator_count++]=(TanaLocatorScreen){did,CGDisplayBounds(did),tana_display_indicator(snapshot,tana_screen_uuid(s))};
    }
}
static BOOL tana_locator_trigger(TanaLocatorScreen screen,CGDirectDisplayID previous)
{
    return screen.mode==TanaLocatorMoving || (screen.mode==TanaLocatorEntry && previous && previous!=screen.display);
}

/* Main-thread-only locator. It follows the real arrow briefly, never takes
 * focus, and never changes pointer position except for a user's explicit
 * "Move pointer here" command in Settings. */
@interface TanaPointerRing : NSView
@end
@implementation TanaPointerRing
- (void)drawRect:(NSRect)rect
{
    (void)rect;
    NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds,5,5)];
    [[NSColor colorWithWhite:0 alpha:.65] setStroke]; ring.lineWidth=6; [ring stroke];
    [[NSColor colorWithSRGBRed:.55 green:.88 blue:1 alpha:1] setStroke]; ring.lineWidth=3; [ring stroke];
}
@end

static NSPanel *tana_indicator(NSRect frame)
{
    NSPanel *panel=[[[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO] autorelease];
    panel.opaque=NO; panel.backgroundColor=NSColor.clearColor; panel.hasShadow=NO;
    panel.ignoresMouseEvents=YES; panel.hidesOnDeactivate=NO; panel.animationBehavior=NSWindowAnimationBehaviorNone;
    panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorIgnoresCycle|NSWindowCollectionBehaviorTransient;
    panel.level=NSStatusWindowLevel; panel.accessibilityElement=NO;
    return panel;
}

static void tana_locate_pointer(CGDirectDisplayID display)
{
    static NSPanel *panel;
    static NSTimer *timer;
    NSPoint p=NSEvent.mouseLocation;
    NSScreen *target=nil;
    for(NSScreen *s in NSScreen.screens)
        if([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue]==display) target=s;
    if(!target || !NSPointInRect(p,target.frame)) return;
    if(!panel) {
        panel=[tana_indicator(NSMakeRect(0,0,54,54)) retain];
        panel.contentView=[[[TanaPointerRing alloc] initWithFrame:panel.contentView.bounds] autorelease];
    }
    [timer invalidate];
    [panel setFrameOrigin:NSMakePoint(round(p.x)-27,round(p.y)-27)];
    panel.alphaValue=1; [panel orderFrontRegardless];
    tana_locator_wid=(uint32_t)panel.windowNumber;
    tana_locator_current=display;
    tana_locator_running=YES;
    tana_locator_until=CACurrentMediaTime()+1.15;
    timer=[NSTimer timerWithTimeInterval:1.0/60 repeats:YES block:^(NSTimer *tick) {
        double remaining=tana_locator_until-CACurrentMediaTime();
        NSPoint mouse=NSEvent.mouseLocation;
        if(remaining<=0 || !NSPointInRect(mouse,target.frame)) {
            [tick invalidate]; timer=nil; tana_locator_running=NO; [panel orderOut:nil]; return;
        }
        NSPoint origin=NSMakePoint(round(mouse.x)-27,round(mouse.y)-27);
        if(!NSEqualPoints(panel.frame.origin,origin)) [panel setFrameOrigin:origin];
        if(remaining<.25 || panel.alphaValue<1) panel.alphaValue=MIN(1,remaining*4);
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

static void tana_locator_sample(CGPoint point)
{
    for(NSUInteger i=0;i<tana_locator_count;i++) {
        TanaLocatorScreen zone=tana_locator_screens[i];
        if(!CGRectContainsPoint(zone.frame,point)) continue;
        CGDirectDisplayID from=tana_locator_current;
        tana_locator_current=zone.display;
        if(!tana_locator_trigger(zone,from)) return;
        if(tana_locator_running && from==zone.display) { tana_locator_until=CACurrentMediaTime()+1.15; return; }
        if(!tana_locator_running || from!=zone.display) {
            tana_locator_running=YES;
            dispatch_async(dispatch_get_main_queue(),^{
                if(tana_locator_current==zone.display) {
                    tana_locator_running=NO;
                    tana_locate_pointer(zone.display);
                } else tana_locator_running=NO;
            });
        }
        return;
    }
}

static void tana_identify_screens(void)
{
    NSUInteger number=0;
    for(NSScreen *s in NSScreen.screens) {
        if(!tana_screen_uuid(s)) continue;
        NSRect frame=NSMakeRect(NSMidX(s.frame)-50,NSMidY(s.frame)-50,100,100);
        NSPanel *panel=tana_indicator(frame);
        NSView *view=panel.contentView;
        view.wantsLayer=YES; view.layer.cornerRadius=22;
        view.layer.backgroundColor=[NSColor colorWithWhite:.08 alpha:.92].CGColor;
        NSTextField *label=[NSTextField labelWithString:[NSString stringWithFormat:@"%lu",(unsigned long)++number]];
        label.font=[NSFont systemFontOfSize:54 weight:NSFontWeightSemibold];
        label.textColor=NSColor.whiteColor; label.alignment=NSTextAlignmentCenter;
        label.frame=NSMakeRect(0,17,100,68); [view addSubview:label];
        [panel orderFrontRegardless];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{ [panel orderOut:nil]; });
    }
}
