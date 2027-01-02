/* Passive feedback. Only immutable geometry crosses to AppKit. The ordinary
 * frame path queues no work and never enumerates windows for these panels. */
typedef struct { CGRect world; unsigned match; } HWMGuideTile;
typedef struct {
    CGRect camera, extent;
    int count;
    HWMGuideTile tile[];
} HWMGuideShot;
static NSPanel *hwm_guide_panel(NSRect rect,BOOL shadow)
{
    NSPanel *p=[[NSPanel alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    p.opaque=NO; p.backgroundColor=NSColor.clearColor; p.hasShadow=shadow;
    p.ignoresMouseEvents=YES; p.hidesOnDeactivate=NO; p.level=NSStatusWindowLevel-1;
    p.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorStationary|NSWindowCollectionBehaviorIgnoresCycle;
    [p setAccessibilityElement:NO];
    return p;
}
@interface TanaGuideView : NSView
@property(nonatomic,retain) NSData *shot;
@property(nonatomic) BOOL miniature;
@end
@implementation TanaGuideView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    const HWMGuideShot *s=self.shot.bytes;
    if(!s) return;
    CGRect area=self.miniature ? s->extent : s->camera;
    CGRect box=self.miniature ? CGRectInset(self.bounds,12,12) : self.bounds;
    double k=fmin(box.size.width/area.size.width,box.size.height/area.size.height);
    if(!(k>0) || !isfinite(k)) return;
    double x=CGRectGetMidX(box)-CGRectGetMidX(area)*k,y=CGRectGetMidY(box)-CGRectGetMidY(area)*k;
    for(int i=0;i<=s->count;i++) {
        BOOL camera=i==s->count;
        unsigned match=camera ? 0 : s->tile[i].match;
        if(!self.miniature && !match) continue;
        CGRect r=camera ? s->camera : s->tile[i].world;
        r=CGRectMake(x+r.origin.x*k,y+r.origin.y*k,fmax(2,r.size.width*k),fmax(2,r.size.height*k));
        if(!CGRectIntersectsRect(r,self.bounds)) continue;
        if(!self.miniature) r=CGRectInset(r,2,2);
        if(CGRectIsEmpty(r)) continue;
        double radius=fmin(self.miniature ? 3 : 12,fmin(r.size.width,r.size.height)*.14);
        NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
        NSColor *color=match==2 ? [NSColor colorWithRed:.49 green:1 blue:.84 alpha:1] :
                       match ? [NSColor colorWithRed:.45 green:.75 blue:1 alpha:1] : NSColor.whiteColor;
        [[color colorWithAlphaComponent:camera ? .08 : self.miniature ? (match ? .94 : .29) : match==2 ? .18 : .07] setFill];
        [path fill];
        if(camera || match) {
            [[color colorWithAlphaComponent:match==1 ? .75 : 1] setStroke];
            path.lineWidth=self.miniature ? 1.5 : match==2 ? 3 : 1.5;
            [path stroke];
        }
    }
}
@end

/* Each edge is a thin strip. The large transparent surface exists only for
 * search results, so dragging never repaints a display-sized bitmap. */
static NSPanel *hwm_guide_edges[2],*hwm_map_panel,*hwm_results_panel;
static TanaGuideView *hwm_map_view,*hwm_results_view;
static uint64_t hwm_map_serial;
static void hwm_guide_show(NSPanel *panel,NSRect frame)
{
    if(!NSEqualRects(panel.frame,frame)) [panel setFrame:frame display:NO];
    if(!panel.visible) [panel orderFrontRegardless];
}
static void hwm_guide_present(CGRect b,int side,double strength,NSData *data,bool search)
{
    NSRect screen=b;
    screen.origin.y=NSMaxY(NSScreen.screens.firstObject.frame)-CGRectGetMaxY(b);
    int sy=(int)lround(side/3.),sx=side-3*sy;
    for(int i=0;i<2;i++) {
        int dir=i ? sy : sx;
        if(!dir) { if(hwm_guide_edges[i].visible) [hwm_guide_edges[i] orderOut:nil]; continue; }
        NSRect strip=screen;
        if(i) { if(dir<0) strip.origin.y=NSMaxY(screen)-32; strip.size.height=32; }
        else { if(dir>0) strip.origin.x=NSMaxX(screen)-32; strip.size.width=32; }
        if(!hwm_guide_edges[i]) {
            hwm_guide_edges[i]=hwm_guide_panel(strip,NO);
            NSView *v=hwm_guide_edges[i].contentView;
            v.layer=[CAGradientLayer layer]; v.wantsLayer=YES;
        }
        CAGradientLayer *gradient=(CAGradientLayer *)hwm_guide_edges[i].contentView.layer;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        NSColor *accent=[NSColor colorWithRed:.40 green:.75 blue:1 alpha:strength];
        gradient.colors=@[(id)accent.CGColor,(id)[accent colorWithAlphaComponent:0].CGColor];
        gradient.startPoint=i ? CGPointMake(.5,dir<0) : CGPointMake(dir>0,.5);
        gradient.endPoint=CGPointMake(1-gradient.startPoint.x,1-gradient.startPoint.y);
        [CATransaction commit];
        hwm_guide_show(hwm_guide_edges[i],strip);
    }
    if(search && data) {
        if(!hwm_results_panel) {
            hwm_results_panel=hwm_guide_panel(screen,NO);
            hwm_results_view=[TanaGuideView new]; hwm_results_panel.contentView=hwm_results_view;
        }
        hwm_results_view.shot=data;
        hwm_guide_show(hwm_results_panel,screen); [hwm_results_view setNeedsDisplay:YES];
    } else if(hwm_results_panel.visible) { [hwm_results_panel orderOut:nil]; hwm_results_view.shot=nil; }
    uint64_t serial=++hwm_map_serial;
    if(!data) { if(hwm_map_panel.visible) [hwm_map_panel orderOut:nil]; hwm_map_view.shot=nil; return; }
    NSRect frame=NSMakeRect(NSMaxX(screen)-204,NSMinY(screen)+TanaPanelPadding,188,114);
    if(!hwm_map_panel) {
        hwm_map_panel=hwm_guide_panel(frame,YES);
        NSRect local=NSMakeRect(0,0,frame.size.width,frame.size.height);
        hwm_map_panel.contentView=hwm_glass(local,TanaPanelRadius);
        hwm_map_view=[[TanaGuideView alloc] initWithFrame:local]; hwm_map_view.miniature=YES;
        [hwm_map_panel.contentView addSubview:hwm_map_view];
    }
    hwm_map_view.shot=data; [hwm_map_view setNeedsDisplay:YES]; hwm_guide_show(hwm_map_panel,frame);
    if(!search) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,750*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(serial==hwm_map_serial) { [hwm_map_panel orderOut:nil]; hwm_map_view.shot=nil; }
    });
}

#ifndef HWM_GUIDE_UI_ONLY
static NSArray *hwm_guide_matches;
static bool hwm_guide_dirty,hwm_guide_shown;
static uint64_t hwm_guide_sid;
static void hwm_guides_hide(void)
{
    hwm_guide_sid=0;
    if(!hwm_guide_shown) return;
    hwm_guide_shown=false; hwm_guide_dirty=true;
    dispatch_async(dispatch_get_main_queue(),^{ hwm_guide_present(CGRectZero,0,0,nil,false); });
}
static void hwm_guide_tick(struct view *view,double now)
{
    static CGPoint prior;
    static double distance,moved,sent,last_strength;
    static int last_side;
    if(atomic_load(&hwm_plane_hidden)) { hwm_guides_hide(); return; }
    HWMPlaneEdgePan edge=hwm_item_drag.confirmed ? hwm_item_drag.edge : hwm_drag_window ? hwm_drag_edge_pan : (HWMPlaneEdgePan){0};
    CGRect b=hwm_bounds(view);
    CGRect camera=CGRectMake(hwm_rendered_offset,hwm_rendered_camera_y,b.size.width/hwm_plane_scale,b.size.height/hwm_plane_scale);
    CGPoint center=CGPointMake(CGRectGetMidX(camera),CGRectGetMidY(camera));
    if(view->sid!=hwm_guide_sid) {
        hwm_guides_hide(); hwm_guide_sid=view->sid;
        distance=moved=sent=0; last_side=0; prior=center;
    }
    double travel=hypot((center.x-prior.x)/camera.size.width,(center.y-prior.y)/camera.size.height);
    prior=center;
    if(now-moved>.3) distance=0;
    if(travel>.00025) { distance+=travel; moved=now; }
    bool search=hwm_guide_matches.count>0, map=distance>=.70 && now-moved<.12;
    double strength=edge.side ? .09+.26*fmin(1,fmax(0,now-edge.began)/fmax(.05,hwm_edge_pan_delay)) : 0;
    bool change=hwm_guide_dirty || edge.side!=last_side;
    if(!change && ((!search && !map && strength==last_strength) || now-sent<1./24)) return;
    hwm_guide_dirty=false; last_side=edge.side; last_strength=strength; sent=now;
    NSData *data=nil;
    if(search || map) {
        size_t capacity=(size_t)g_window_manager.window.count;
        size_t size=sizeof(HWMGuideShot)+capacity*sizeof(HWMGuideTile);
        HWMGuideShot *s=calloc(1,size);
        if(!s) return;
        s->camera=s->extent=camera;
        for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n))
            for(int i=0;i<n->window_count && (size_t)s->count<capacity;i++) {
                struct window *w=hwm_tile(n->window_list[i]);
                if(!w || w->strip_close_ghost || hwm_workflow_tab_hidden(w) || !w->strip_initialized) continue;
                CGRect r=CGRectMake(w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height);
                if(CGRectIsEmpty(r)) continue;
                NSUInteger rank=search ? [hwm_guide_matches indexOfObject:@(w->id)] : NSNotFound;
                s->tile[s->count++]=(HWMGuideTile){r,rank==NSNotFound ? 0u : rank ? 1u : 2u};
                s->extent=CGRectUnion(s->extent,r);
            }
        data=[[NSData alloc] initWithBytesNoCopy:s length:size freeWhenDone:YES];
    }
    hwm_guide_shown=!!data || edge.side;
    dispatch_async(dispatch_get_main_queue(),^{ hwm_guide_present(b,edge.side,strength,data,search); [data release]; });
}
#endif
