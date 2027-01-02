/* Transient HUD and the command palette. AppKit is confined to the main queue. */
static bool hwm_hud_enabled=true;

static BOOL hwm_accessibility_high_contrast(void)
{
    return [[NSWorkspace sharedWorkspace] accessibilityDisplayShouldIncreaseContrast];
}
static BOOL hwm_accessibility_reduce_transparency(void)
{
    return [[NSWorkspace sharedWorkspace] accessibilityDisplayShouldReduceTransparency];
}

@interface TanaKeyPanel : NSPanel
@end
@implementation TanaKeyPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static NSScreen *hwm_pointer_screen(void)
{
    NSPoint p=[NSEvent mouseLocation];
    for(NSScreen *screen in [NSScreen screens]) if(NSPointInRect(p,screen.frame)) return screen;
    return [NSScreen mainScreen] ?: [[NSScreen screens] firstObject];
}

static const CGFloat TanaPanelRadius=14, TanaPanelPadding=16, TanaBodySize=14;
static NSVisualEffectView *hwm_glass(NSRect frame,CGFloat radius)
{
    NSVisualEffectView *glass=[[[NSVisualEffectView alloc] initWithFrame:frame] autorelease];
    BOOL opaque=hwm_accessibility_reduce_transparency();
    glass.appearance=[NSAppearance appearanceNamed:hwm_accessibility_high_contrast() ? NSAppearanceNameAccessibilityHighContrastDarkAqua : NSAppearanceNameDarkAqua];

    glass.material=opaque ? NSVisualEffectMaterialWindowBackground : NSVisualEffectMaterialHUDWindow;
    glass.blendingMode=opaque ? NSVisualEffectBlendingModeWithinWindow : NSVisualEffectBlendingModeBehindWindow;
    glass.state=NSVisualEffectStateActive; glass.wantsLayer=YES;
    glass.layer.cornerCurve=kCACornerCurveContinuous; glass.layer.cornerRadius=radius; glass.layer.masksToBounds=YES;
    if(opaque) glass.layer.backgroundColor=[NSColor colorWithCalibratedWhite:.12 alpha:1].CGColor;
    glass.layer.borderWidth=hwm_accessibility_high_contrast() ? 2 : 1;
    glass.layer.borderColor=[NSColor colorWithCalibratedWhite:1 alpha:hwm_accessibility_high_contrast() ? .72 : .14].CGColor;
    glass.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    return glass;
}

/* One short line near the bottom of the screen: width presets, pause state,
 * configuration results. It never takes focus or mouse input. */
@interface TanaHUD : NSObject
@property(nonatomic,retain) NSPanel *panel;
@property(nonatomic,retain) NSTextField *label;
@property(nonatomic) uint64_t generation;
+ (instancetype)shared;
- (void)show:(NSString *)text;
@end
static const CGFloat TanaHUDMargin=18, TanaHUDHeight=40;
@implementation TanaHUD
+ (instancetype)shared { static TanaHUD *instance; if(!instance) instance=[TanaHUD new]; return instance; }
- (void)show:(NSString *)text
{
    if(!text.length) return;
    if(!self.panel) {
        // AppKit resizes a new content view to the panel immediately. Include
        // the shadow margin from the start so resizing preserves all four insets.
        NSRect bounds=NSMakeRect(0,0,200+2*TanaHUDMargin,TanaHUDHeight+2*TanaHUDMargin);
        self.panel=[[[NSPanel alloc] initWithContentRect:bounds styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO] autorelease];
        /* The shadow belongs to a layer that fades and rises with the pill;
         * a window-server shadow would sit still at full strength. */
        self.panel.opaque=NO; self.panel.backgroundColor=NSColor.clearColor; self.panel.hasShadow=NO;
        self.panel.ignoresMouseEvents=YES; self.panel.level=NSStatusWindowLevel;
        self.panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorStationary|NSWindowCollectionBehaviorIgnoresCycle;
        NSView *container=[[[NSView alloc] initWithFrame:bounds] autorelease];
        container.wantsLayer=YES;
        container.layer.shadowColor=NSColor.blackColor.CGColor; container.layer.shadowOpacity=.32;
        container.layer.shadowRadius=10; container.layer.shadowOffset=CGSizeMake(0,-3);
        self.panel.contentView=container;
        NSVisualEffectView *glass=hwm_glass(NSInsetRect(bounds,TanaHUDMargin,TanaHUDMargin),TanaPanelRadius);
        [container addSubview:glass];
        self.label=[NSTextField labelWithString:@""];
        self.label.font=[NSFont systemFontOfSize:TanaBodySize weight:NSFontWeightMedium]; self.label.textColor=NSColor.whiteColor;
        self.label.alignment=NSTextAlignmentCenter; self.label.lineBreakMode=NSLineBreakByTruncatingMiddle;
        [glass addSubview:self.label];
    }
    NSScreen *screen=hwm_pointer_screen(); NSRect visible=screen.visibleFrame;
    BOOL replacing=self.panel.visible && self.panel.alphaValue>.05 && ![self.label.stringValue isEqualToString:text];
    self.label.stringValue=text;
    /* A message that replaces one on screen crossfades instead of swapping. */
    if(replacing && self.label.layer && ![NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion) {
        CATransition *fade=[CATransition animation];
        fade.type=kCATransitionFade; fade.duration=.12;
        [self.label.layer addAnimation:fade forKey:@"text"];
    }
    CGFloat width=fmax(1,fmin(visible.size.width-2*TanaHUDMargin,ceil([self.label.attributedStringValue size].width)+44));
    NSRect frame=NSInsetRect(NSMakeRect(round(NSMidX(visible)-width/2),NSMinY(visible)+56,width,TanaHUDHeight),-TanaHUDMargin,-TanaHUDMargin);
    BOOL reduce=[NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion;
    CALayer *layer=self.panel.contentView.layer;
    BOOL visibleNow=self.panel.visible && layer.presentationLayer.opacity>.05;
    /* The panel itself never animates its frame: that would be paced by the
     * main thread. Its layer rises and fades in the render server instead,
     * so the HUD stays smooth whatever AppKit is doing. */
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if(!NSEqualRects(self.panel.frame,frame)) {
        [self.panel setFrame:frame display:NO];
        CGPathRef shadow=CGPathCreateWithRoundedRect(self.label.superview.frame,TanaPanelRadius,TanaPanelRadius,NULL);
        layer.shadowPath=shadow; CGPathRelease(shadow);
    }
    self.label.frame=NSInsetRect(self.label.superview.bounds,TanaPanelPadding,10);
    self.panel.alphaValue=1;
    CGFloat from=visibleNow ? layer.presentationLayer.opacity : 0;
    [layer removeAnimationForKey:@"hide"];
    layer.opacity=1; layer.transform=CATransform3DIdentity;
    [CATransaction commit];
    [self.panel orderFrontRegardless];
    if(!reduce && !visibleNow) {
        CAMediaTimingFunction *curve=[CAMediaTimingFunction functionWithControlPoints:.22 :1 :.36 :1];
        CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue=@(from); fade.toValue=@1; fade.duration=.18; fade.timingFunction=curve;
        CABasicAnimation *rise=[CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue=@(-10); rise.toValue=@0; rise.duration=.18; rise.timingFunction=curve;
        [layer addAnimation:fade forKey:@"fade"]; [layer addAnimation:rise forKey:@"rise"];
    }
    // VoiceOver users hear status the panel can never be navigated to.
    NSAccessibilityPostNotificationWithUserInfo(NSApp,NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey:text,NSAccessibilityPriorityKey:@(NSAccessibilityPriorityHigh)});
    uint64_t generation=++self.generation;
    double hold=fmin(4,1.3+text.length*.03);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(hold*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(self.generation!=generation) return;
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{ if(self.generation==generation) [self.panel orderOut:nil]; }];
        if(!reduce) {
            CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue=@1; fade.toValue=@0; fade.duration=.22;
            fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
            [layer addAnimation:fade forKey:@"hide"];
        }
        [CATransaction setDisableActions:YES]; layer.opacity=0;
        [CATransaction commit];
    });
}
@end

static void hwm_hud(NSString *text)
{
    if(!hwm_hud_enabled || !text.length) return;
    NSString *copy=[text copy];
    dispatch_async(dispatch_get_main_queue(),^{ [[TanaHUD shared] show:copy]; [copy release]; });
}

/* Subsequence match. Higher is better; negative means no match. Consecutive
 * letters and word starts are rewarded so "mvl" finds "Move left". */
static NSInteger hwm_fuzzy_match(NSString *query,NSString *candidate,NSMutableIndexSet *matched)
{
    NSString *q=query.lowercaseString,*c=candidate.lowercaseString;
    if(!q.length) return 0;
    NSInteger score=0; NSUInteger at=0; NSInteger last=-2;
    for(NSUInteger i=0;i<q.length;i++) {
        unichar wanted=[q characterAtIndex:i]; if(wanted==' ') continue;
        BOOL found=NO;
        for(;at<c.length;at++) if([c characterAtIndex:at]==wanted) {
            score+=10;
            if((NSInteger)at==last+1) score+=8;
            if(at==0 || [c characterAtIndex:at-1]==' ' || [c characterAtIndex:at-1]=='/') score+=6;
            [matched addIndex:at];
            last=(NSInteger)at; at++; found=YES; break;
        }
        if(!found) { [matched removeAllIndexes]; return -1; }
    }
    /* Negative is reserved for a failed match, even for very long titles. */
    return MAX(0,score-(NSInteger)c.length/4);
}
static NSInteger hwm_fuzzy_score(NSString *query,NSString *candidate) { return hwm_fuzzy_match(query,candidate,nil); }

@class TanaPalette;
@class TanaPaletteList;
@interface TanaPaletteRowAccessibilityElement : NSAccessibilityElement
@property(nonatomic,assign) TanaPaletteList *list;
@property(nonatomic) NSInteger row;
@end
@interface TanaPaletteList : NSView
@property(nonatomic,retain) NSArray *rows; /* @[name,title,hint] */
@property(nonatomic,retain) NSArray *axElements;
@property(nonatomic,copy) NSString *query;
@property(nonatomic) NSInteger selected;
@property(nonatomic,assign) TanaPalette *owner;
@property(nonatomic) CGFloat scrollCarry;
@property(nonatomic) NSInteger pressedRow;
@property(nonatomic) BOOL pressValid;
@property(nonatomic) NSPoint pressPoint;
- (NSInteger)first;
- (NSInteger)visibleRowCount;
- (NSRect)rectForRow:(NSInteger)row;
@end

@interface TanaPalette : NSObject <NSTextFieldDelegate>
@property(nonatomic,retain) TanaKeyPanel *panel;
@property(nonatomic,retain) NSTextField *field;
@property(nonatomic,retain) TanaPaletteList *list;
@property(nonatomic,retain) NSView *highlight;
@property(nonatomic,retain) NSMutableArray *recent; /* command names, most recent first */
@property(nonatomic,retain) NSArray *commands; /* @[name,title,hint] */
@property(nonatomic,copy) void (^run)(NSString *name);
/* YES while it lists windows to go to (hwm_find_window_open) rather than
 * commands: rows keep the order given (most recently used first) until a
 * query is typed, and what is chosen is not a command to remember. */
@property(nonatomic) BOOL windows;
@property(nonatomic,copy) void (^matches)(NSArray *rows,NSInteger selected);
- (void)publishMatches;
+ (instancetype)shared;
- (void)toggleWithCommands:(NSArray *)commands run:(void (^)(NSString *name))run;
- (void)toggleWithCommands:(NSArray *)commands windows:(BOOL)windows run:(void (^)(NSString *name))run;
- (void)retitle:(NSString *)name title:(NSString *)title;
- (void)activate:(NSInteger)row;
- (void)moveHighlightAnimated:(BOOL)animated;
- (void)close;
@end

static const CGFloat TanaPaletteRow=34, TanaPaletteWidth=560, TanaPaletteHeader=56;
static const NSInteger TanaPaletteVisible=9;

@implementation TanaPaletteRowAccessibilityElement
- (BOOL)isAccessibilityElement { return YES; }
- (id)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel
{
    if(self.row<0 || self.row>=(NSInteger)self.list.rows.count) return @"";
    NSArray *entry=self.list.rows[self.row];
    NSString *title=entry.count>1 ? entry[1] : @"Command";
    NSString *hint=entry.count>2 ? entry[2] : @"";
    return hint.length ? [NSString stringWithFormat:@"%@, %@",title,hint] : title;
}
- (NSString *)accessibilityHelp { return self.list.owner.windows ? @"Shows this window" : @"Runs this Tana2D command"; }
- (id)accessibilityParent { return self.list; }
- (NSRect)accessibilityFrame
{
    NSInteger first=[self.list first];
    if(self.row<first || self.row>=first+[self.list visibleRowCount]) return NSZeroRect;
    NSRect local=NSMakeRect(8,(self.row-first)*TanaPaletteRow,MAX(1,self.list.bounds.size.width-16),TanaPaletteRow-2);
    return [self.list.window convertRectToScreen:[self.list convertRect:local toView:nil]];
}
- (BOOL)accessibilitySelected { return self.row==self.list.selected; }
- (BOOL)accessibilityPerformPress
{
    if(self.row<0 || self.row>=(NSInteger)self.list.rows.count) return NO;
    [self.list.owner activate:self.row]; return YES;
}
@end

@implementation TanaPaletteList
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return YES; }
- (id)accessibilityRole { return NSAccessibilityListRole; }
- (NSString *)accessibilityLabel { return self.owner.windows ? @"Windows" : @"Tana2D commands"; }
- (NSArray *)accessibilityChildren
{
    if(!self.axElements || self.axElements.count!=self.rows.count) {
        NSMutableArray *children=[NSMutableArray arrayWithCapacity:self.rows.count];
        for(NSInteger row=0;row<(NSInteger)self.rows.count;row++) {
            TanaPaletteRowAccessibilityElement *element=[[[TanaPaletteRowAccessibilityElement alloc] init] autorelease];
            element.list=self; element.row=row; [children addObject:element];
        }
        self.axElements=children;
    }
    return self.axElements;
}
- (NSArray *)accessibilitySelectedChildren
{
    if(self.selected<0 || self.selected>=(NSInteger)self.rows.count) return @[];
    for(TanaPaletteRowAccessibilityElement *element in self.accessibilityChildren)
        if(element.row==self.selected) return @[element];
    return @[];
}
- (void)invalidateAccessibilityRows
{
    for(TanaPaletteRowAccessibilityElement *element in _axElements) element.list=nil;
    self.axElements=nil;
}
- (void)dealloc
{
    [self invalidateAccessibilityRows];
    [_rows release]; [_query release];
    [super dealloc];
}
- (void)setRows:(NSArray *)rows
{
    self.pressValid=NO; self.scrollCarry=0;
    [rows retain]; [_rows release]; _rows=rows;
    [self invalidateAccessibilityRows];
    [self setNeedsDisplay:YES]; NSAccessibilityPostNotification(self,NSAccessibilityLayoutChangedNotification);
}
- (void)setSelected:(NSInteger)selected
{
    if(_selected==selected) return;
    _selected=selected; [self setNeedsDisplay:YES];
    [self.owner moveHighlightAnimated:YES];
    [self.owner publishMatches];
    NSAccessibilityPostNotification(self,NSAccessibilitySelectedChildrenChangedNotification);
    NSAccessibilityPostNotification(self,NSAccessibilityLayoutChangedNotification);
}
- (NSInteger)visibleRowCount { return MAX(1,MIN(TanaPaletteVisible,(NSInteger)floor(NSHeight(self.bounds)/TanaPaletteRow))); }
- (NSInteger)first { NSInteger visible=[self visibleRowCount]; return MAX(0,MIN(self.selected-visible/2,(NSInteger)self.rows.count-visible)); }
- (NSRect)rectForRow:(NSInteger)row { return NSMakeRect(8,(row-[self first])*TanaPaletteRow,MAX(1,self.bounds.size.width-16),TanaPaletteRow-2); }
- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    BOOL contrast=hwm_accessibility_high_contrast();
    /* The selection itself is a separate layer-backed view behind this one,
     * so moving it animates without redrawing any text. */
    NSColor *dim=[NSColor colorWithCalibratedWhite:1 alpha:contrast ? .92 : .78];
    NSDictionary *title=@{NSFontAttributeName:[NSFont systemFontOfSize:TanaBodySize],NSForegroundColorAttributeName:dim};
    NSDictionary *strong=@{NSFontAttributeName:[NSFont systemFontOfSize:TanaBodySize weight:NSFontWeightSemibold],NSForegroundColorAttributeName:NSColor.whiteColor};
    NSDictionary *hint=@{NSFontAttributeName:[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular],NSForegroundColorAttributeName:[NSColor colorWithCalibratedWhite:1 alpha:contrast ? .9 : .55]};
    NSInteger first=[self first];
    for(NSInteger i=first;i<(NSInteger)self.rows.count && i<first+[self visibleRowCount];i++) {
        NSRect row=[self rectForRow:i];
        NSArray *entry=self.rows[i];
        NSString *name=entry[1];
        NSMutableAttributedString *text=[[[NSMutableAttributedString alloc] initWithString:name attributes:title] autorelease];
        if(i==self.selected) [text addAttribute:NSForegroundColorAttributeName value:NSColor.whiteColor range:NSMakeRange(0,name.length)];
        /* Embolden what the query matched, so a result explains itself. */
        NSMutableIndexSet *matched=[NSMutableIndexSet indexSet];
        if(self.query.length && hwm_fuzzy_match(self.query,name,matched)>=0)
            [matched enumerateRangesUsingBlock:^(NSRange range,BOOL *stop) {
                (void)stop; if(NSMaxRange(range)<=name.length) [text addAttributes:strong range:range];
            }];
        NSSize size=[entry[2] sizeWithAttributes:hint];
        CGFloat room=fmax(1,row.size.width-36-size.width);
        [text drawWithRect:NSMakeRect(NSMinX(row)+12,NSMinY(row)+7,room,20)
                   options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingTruncatesLastVisibleLine];
        [entry[2] drawAtPoint:NSMakePoint(NSMaxX(row)-12-size.width,NSMinY(row)+9) withAttributes:hint];
    }
    if(!self.rows.count) [(self.owner.windows ? @"No matching window" : @"No matching command") drawAtPoint:NSMakePoint(20,8) withAttributes:hint];
}
- (NSInteger)rowAtEvent:(NSEvent *)event
{
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    if(p.x<0 || p.x>self.bounds.size.width || p.y<0 || p.y>=self.bounds.size.height) return -1;
    NSInteger slot=(NSInteger)floor(p.y/TanaPaletteRow), row=[self first]+slot;
    return slot<[self visibleRowCount] && row>=0 && row<(NSInteger)self.rows.count ? row : -1;
}
- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    for(NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved|NSTrackingActiveAlways|NSTrackingInVisibleRect owner:self userInfo:nil] autorelease]];
}
/* Only real pointer movement selects, so a resting pointer never steals the
 * row the keyboard chose. The visible window is not scrolled from here. */
- (void)mouseMoved:(NSEvent *)event
{
    NSInteger row=[self rowAtEvent:event];
    if(row>=0) self.selected=row;
}
- (void)mouseDown:(NSEvent *)event
{
    self.pressedRow=[self rowAtEvent:event]; self.pressValid=self.pressedRow>=0;
    self.pressPoint=[self convertPoint:event.locationInWindow fromView:nil];
}
- (void)mouseDragged:(NSEvent *)event
{
    NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
    if(hypot(point.x-self.pressPoint.x,point.y-self.pressPoint.y)>=5) self.pressValid=NO;
}
- (void)mouseUp:(NSEvent *)event
{
    BOOL activate=self.pressValid && [self rowAtEvent:event]==self.pressedRow;
    self.pressValid=NO;
    if(activate) [self.owner activate:self.pressedRow];
}
- (void)scrollWheel:(NSEvent *)event
{
    self.pressValid=NO;
    if(event.phase==NSEventPhaseBegan || event.phase==NSEventPhaseCancelled) self.scrollCarry=0;
    if(event.phase==NSEventPhaseCancelled) return;
    NSInteger count=(NSInteger)self.rows.count;
    if(!count) return;
    CGFloat delta=event.hasPreciseScrollingDeltas ? event.scrollingDeltaY/TanaPaletteRow : event.scrollingDeltaY;
    self.scrollCarry+=delta;
    NSInteger steps=(NSInteger)trunc(self.scrollCarry);
    if(!steps) return;
    self.scrollCarry-=steps;
    self.selected=MAX(0,MIN(count-1,self.selected-steps));
}
@end

@implementation TanaPalette
+ (instancetype)shared { static TanaPalette *instance; if(!instance) instance=[TanaPalette new]; return instance; }
- (void)build
{
    self.panel=[[[TanaKeyPanel alloc] initWithContentRect:NSMakeRect(0,0,TanaPaletteWidth,TanaPaletteHeader) styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO] autorelease];
    self.panel.opaque=NO; self.panel.backgroundColor=NSColor.clearColor; self.panel.hasShadow=YES;
    self.panel.level=NSStatusWindowLevel+2; self.panel.floatingPanel=YES; self.panel.hidesOnDeactivate=NO;
    self.panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
    NSVisualEffectView *glass=hwm_glass(NSMakeRect(0,0,TanaPaletteWidth,TanaPaletteHeader),TanaPanelRadius);
    self.panel.contentView=glass;
    self.field=[[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    self.field.bordered=NO; self.field.drawsBackground=NO; self.field.focusRingType=NSFocusRingTypeNone;
    self.field.font=[NSFont systemFontOfSize:20 weight:NSFontWeightRegular]; self.field.textColor=NSColor.whiteColor;
    self.field.placeholderString=@"Run a Tana2D command…"; self.field.delegate=self;
    self.field.accessibilityLabel=@"Search Tana2D commands";
    self.field.accessibilityHelp=@"Type to filter commands. Use Up and Down Arrow to choose a command, then Return to run it.";
    self.field.autoresizingMask=NSViewMinYMargin|NSViewWidthSizable;
    [glass addSubview:self.field];
    self.highlight=[[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
    self.highlight.wantsLayer=YES; self.highlight.layer.cornerRadius=8; self.highlight.hidden=YES;
    // Rows hang from the list's top edge, so the highlight keeps its distance from the top too.
    self.highlight.autoresizingMask=NSViewMinYMargin|NSViewWidthSizable;
    [glass addSubview:self.highlight];
    self.list=[[[TanaPaletteList alloc] initWithFrame:NSZeroRect] autorelease];
    self.list.owner=self; self.list.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    [glass addSubview:self.list positioned:NSWindowAbove relativeTo:self.highlight];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidResignKeyNotification object:self.panel queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { (void)n; [self close]; }];
}
- (void)layoutAnimated:(BOOL)animated
{
    NSInteger rows=MIN(TanaPaletteVisible,MAX(1,(NSInteger)self.list.rows.count));
    CGFloat height=TanaPaletteHeader+rows*TanaPaletteRow+8;
    NSRect visible=hwm_pointer_screen().visibleFrame;
    CGFloat width=fmax(1,fmin(TanaPaletteWidth,fmax(1,visible.size.width-24)));
    height=fmin(height,fmax(TanaPaletteHeader,visible.size.height-24));
    CGFloat top=MIN(NSMaxY(visible)-12,NSMaxY(visible)-visible.size.height*.22);
    NSRect frame=NSMakeRect(NSMidX(visible)-width/2,MAX(NSMinY(visible)+12,top-height),width,height);
    if(animated && ![NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration=.14; context.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.22 :1 :.36 :1];
            [[self.panel animator] setFrame:frame display:YES];
        } completionHandler:nil];
    } else [self.panel setFrame:frame display:YES];
    // The window animator changes the content bounds over time. Lay out in
    // the current bounds and let the autoresizing masks follow each step.
    // Using the destination here would apply the size change twice.
    NSRect bounds=self.panel.contentView.bounds;
    self.field.frame=NSMakeRect(20,NSHeight(bounds)-TanaPaletteHeader+14,MAX(1,NSWidth(bounds)-40),28);
    self.list.frame=NSMakeRect(0,4,NSWidth(bounds),MAX(1,NSHeight(bounds)-TanaPaletteHeader-8));
    [self moveHighlightAnimated:NO];
}
/* The selection glides between rows instead of jumping, which keeps the eye on
 * it while the arrow keys, pointer or scroll wheel move it. */
- (void)moveHighlightAnimated:(BOOL)animated
{
    if(!self.highlight || !self.list) return;
    NSInteger row=self.list.selected;
    if(row<0 || row>=(NSInteger)self.list.rows.count) { self.highlight.hidden=YES; return; }
    BOOL contrast=hwm_accessibility_high_contrast();
    self.highlight.layer.backgroundColor=[NSColor colorWithCalibratedRed:.36 green:.66 blue:1 alpha:contrast ? .62 : .32].CGColor;
    NSRect frame=[self.list convertRect:[self.list rectForRow:row] toView:self.highlight.superview];
    BOOL reduce=[NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion;
    if(!animated || reduce || self.highlight.hidden || !self.panel.visible) {
        self.highlight.frame=frame; self.highlight.hidden=NO; return;
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration=.12; context.allowsImplicitAnimation=YES;
        context.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.22 :1 :.36 :1];
        [[self.highlight animator] setFrame:frame];
    } completionHandler:nil];
}
- (void)publishMatches
{
    if(self.matches) self.matches(self.list.query.length ? self.list.rows : @[],self.list.selected);
}
- (void)filter
{
    NSString *query=self.field.stringValue;
    NSMutableArray *scored=[NSMutableArray array];
    for(NSArray *command in self.commands) {
        if([command[0] isEqualToString:@"save-place:"]) {
            [scored addObject:@[@1,@[command[0],query.length ? query : command[1],command[2]]]];
            continue;
        }
        NSInteger titleScore=hwm_fuzzy_score(query,command[1]);
        NSInteger nameScore=hwm_fuzzy_score(query,command[0]);
        if(nameScore>=0) nameScore=MAX(0,nameScore-2);
        NSInteger score=MAX(titleScore,nameScore);
        if(score>=0) [scored addObject:@[@(score),command]];
    }
    if(query.length) [scored sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a,NSArray *b) { return [b[0] compare:a[0]]; }];
    else if(self.recent.count && !self.windows) {
        /* With nothing typed, what was run last is one Return away. */
        NSArray *recent=self.recent;
        [scored sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a,NSArray *b) {
            NSUInteger x=[recent indexOfObject:a[1][0]],y=[recent indexOfObject:b[1][0]];
            return x<y ? NSOrderedAscending : x>y ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    /* Do not use NSArray KVC as a map here.  Asking the outer array for
     * `lastObject` sends that key to each scored entry, and NSArray then
     * recursively forwards it to the command strings.  NSString has no such
     * key, so opening the palette aborts with an NSUndefinedKeyException. */
    NSMutableArray *rows=[NSMutableArray arrayWithCapacity:scored.count];
    for(NSArray *scoredCommand in scored) [rows addObject:scoredCommand[1]];
    self.list.query=query; self.list.rows=rows;
    if(self.list.selected) self.list.selected=0;
    else [self publishMatches];
    NSString *noun=self.windows ? @"windows" : @"commands";
    NSString *announcement=self.list.rows.count ? [NSString stringWithFormat:@"%ld %@ available",(long)self.list.rows.count,noun] : [NSString stringWithFormat:@"No matching %@",noun];
    NSAccessibilityPostNotificationWithUserInfo(self.field,NSAccessibilityAnnouncementRequestedNotification,@{NSAccessibilityAnnouncementKey:announcement,NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
    [self layoutAnimated:self.panel.visible];
}
- (void)toggleWithCommands:(NSArray *)commands run:(void (^)(NSString *))run
{
    [self toggleWithCommands:commands windows:NO run:run];
}
- (void)toggleWithCommands:(NSArray *)commands windows:(BOOL)windows run:(void (^)(NSString *))run
{
    if(self.panel.visible && self.windows==windows) { [self close]; return; }
    if(!self.panel) [self build];
    BOOL switching=self.panel.visible;
    if(self.matches) { self.matches(@[],0); self.matches=nil; }
    self.windows=windows;
    self.field.placeholderString=windows ? @"Find a window…    ⌥ Return to summon" : @"Run a Tana2D command…";
    self.field.accessibilityLabel=windows ? @"Search windows" : @"Search Tana2D commands";
    self.field.accessibilityHelp=windows ? @"Type part of an application name or window title. Use Up and Down Arrow to choose a window, then Return to show it or Option Return to summon it." :
                                           @"Type to filter commands. Use Up and Down Arrow to choose a command, then Return to run it.";
    self.commands=commands; self.run=run; self.field.stringValue=@"";
    [self filter];
    // Already open with the other list: it changes in place.
    if(switching) { self.panel.accessibilityLabel=windows ? @"Tana2D window finder" : @"Tana2D command palette"; return; }
    BOOL reduce=[NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion;
    NSRect frame=self.panel.frame;
    if(!reduce) { [self.panel setFrame:NSOffsetRect(frame,0,12) display:YES]; self.panel.alphaValue=0; }
    [self.panel makeKeyAndOrderFront:nil]; [self.panel makeFirstResponder:self.field];
    [self moveHighlightAnimated:NO];
    self.panel.accessibilityLabel=windows ? @"Tana2D window finder" : @"Tana2D command palette";
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration=reduce ? 0 : .16; context.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.22 :1 :.36 :1];
        [[self.panel animator] setFrame:frame display:YES]; [[self.panel animator] setAlphaValue:1];
    } completionHandler:nil];
}
- (void)close
{
    /* Close at once: keyboard focus must return to the user's window before
     * the command runs, so no fade may keep this panel key. */
    self.list.pressValid=NO;
    if(!self.panel.visible) return;
    if(self.matches) { self.matches(@[],0); self.matches=nil; }
    [self.panel orderOut:nil]; self.run=nil;
}
- (void)activate:(NSInteger)row
{
    if(row<0 || row>=(NSInteger)self.list.rows.count) return;
    NSString *name=[[self.list.rows[row][0] retain] autorelease];
    BOOL alternate=(NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption)!=0;
    if([name isEqualToString:@"save-place:"]) name=[name stringByAppendingString:self.field.stringValue];
    else if(alternate && [name hasPrefix:@"goto:"]) name=[@"summon:" stringByAppendingString:[name substringFromIndex:5]];
    else if(alternate && [name hasPrefix:@"visit-place:"]) name=[@"remove-place:" stringByAppendingString:[name substringFromIndex:12]];
    if(!self.recent) self.recent=[NSMutableArray array];
    // A window is not a command: the window list keeps its own recency.
    if(!self.windows && ![name containsString:@"-place:"]) {
        [self.recent removeObject:name]; [self.recent insertObject:name atIndex:0];
        while(self.recent.count>5) [self.recent removeLastObject];
    }
    void (^run)(NSString *)=[[self.run copy] autorelease];
    [self close];
    if(run) run(name);
}
/* A window's title arrived after the list was shown (titles are fetched off
 * the frame thread): the row says it now, and the selection stays put. */
- (void)retitle:(NSString *)name title:(NSString *)title
{
    if(!name || !title.length || !self.panel.visible) return;
    NSMutableArray *commands=[[self.commands mutableCopy] autorelease];
    BOOL changed=NO;
    for(NSUInteger i=0;i<commands.count;i++) {
        NSArray *entry=commands[i];
        if(![entry[0] isEqual:name] || [entry[1] isEqual:title]) continue;
        commands[i]=@[entry[0],title,entry.count>2 ? entry[2] : @""]; changed=YES;
    }
    if(!changed) return;
    self.commands=commands;
    NSString *selected=self.list.selected>=0 && self.list.selected<(NSInteger)self.list.rows.count ? [[self.list.rows[self.list.selected][0] retain] autorelease] : nil;
    [self filter];
    for(NSInteger i=0;selected && i<(NSInteger)self.list.rows.count;i++) if([self.list.rows[i][0] isEqual:selected]) { self.list.selected=i; break; }
}
- (void)controlTextDidChange:(NSNotification *)note { (void)note; [self filter]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    (void)control; (void)textView;
    NSInteger count=(NSInteger)self.list.rows.count;
    if(command==@selector(moveDown:) || command==@selector(insertTab:)) { if(count) self.list.selected=(self.list.selected+1)%count; return YES; }
    if(command==@selector(moveUp:) || command==@selector(insertBacktab:)) { if(count) self.list.selected=(self.list.selected+count-1)%count; return YES; }
    if(command==@selector(insertNewline:) || command==@selector(insertNewlineIgnoringFieldEditor:) || command==@selector(insertLineBreak:)) { [self activate:self.list.selected]; return YES; }
    if(command==@selector(cancelOperation:)) { [self close]; return YES; }
    return NO;
}
@end
