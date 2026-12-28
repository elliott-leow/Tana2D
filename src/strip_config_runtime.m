#include "plane_shortcuts.h"
static NSArray *hwm_width_presets(void)
{
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    NSArray *widths=[[snapshot.stripWidths retain] autorelease]; [snapshot release]; return widths;
}
static void hwm_config_color(TanaConfigSnapshot *snapshot,NSString *path,double out[4],NSMutableArray *problems)
{
    NSString *text=[snapshot stringAt:path fallback:nil];
    if(text && !TanaParseColor(text,out)) [problems addObject:[NSString stringWithFormat:@"settings.%@ is not a colour such as \"#66b8ff\"",path]];
    else if(!text && [snapshot hasValueAt:path]) [problems addObject:[NSString stringWithFormat:@"settings.%@ must be a colour string",path]];
}
static double hwm_config_file_mtime(void)
{
    struct stat info;
    return stat(hwm_config.path.fileSystemRepresentation,&info)==0 ? (double)info.st_mtimespec.tv_sec+info.st_mtimespec.tv_nsec*1e-9 : 0;
}
static void hwm_set_mouse_mode(bool enabled)
{
    if(atomic_load(&hwm_mouse_mode)==enabled) return;
    if(!enabled) hwm_middle_cancel();
    if(!enabled && hwm_mouse_browsing()) hwm_browse_return(hwm_view());
    atomic_store(&hwm_mouse_mode,enabled);
    hwm_menu_status();
}
/* Returns false, leaving every setting as it was, when the file cannot be read. */
static bool hwm_config_reload(bool announce)
{
    NSError *error=nil;
    hwm_config_mtime=hwm_config_file_mtime();
    if(![hwm_config reload:&error]) {
        warn("Tana2D: config retained: %s\n",error.localizedDescription.UTF8String);
        hwm_hud([NSString stringWithFormat:@"Config not loaded — previous settings kept: %@",error.localizedDescription]);
        return false;
    }
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    NSMutableArray *problems=[NSMutableArray arrayWithArray:snapshot.diagnostics];
    bool pointer=snapshot.autofocusMode==TanaAutofocusPointerMovement;
    if(pointer!=hwm_pointer_focus || (snapshot.autofocusMode==TanaAutofocusOff)!=(g_window_manager.ffm_mode==FFM_DISABLED)) {
        hwm_hover_reset();
        hwm_focus_after_scroll=false;
    }
    hwm_pointer_focus=pointer;
    window_manager_set_focus_follows_mouse(&g_window_manager,snapshot.autofocusMode==TanaAutofocusOff ? FFM_DISABLED : FFM_AUTOFOCUS);
    window_manager_set_menubar_opacity(&g_window_manager,[snapshot boolAt:@"showMenuBar" fallback:YES] ? 1.0f : 0.0f);
    hwm_motion_scale=[NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion?0:snapshot.motionStrength;
    hwm_duration=fmax(.001,[snapshot numberAt:@"animations.windows.duration" fallback:.36 minimum:.05 maximum:1.5]*hwm_motion_scale);
    hwm_window_zeta=1-[snapshot numberAt:@"animations.windows.bounce" fallback:0 minimum:0 maximum:.6];
    hwm_scroll_omega=[snapshot numberAt:@"animations.scroll.speed" fallback:22 minimum:8 maximum:60];
    hwm_overview_duration=fmax(.001,[snapshot numberAt:@"animations.overview.duration" fallback:.34 minimum:.05 maximum:1.5]*hwm_motion_scale);
    // "open" and "close" are a style, or true/false for the default style and none.
    NSString *opening=[[snapshot stringAt:@"animations.open" fallback:nil] lowercaseString], *closing=[[snapshot stringAt:@"animations.close" fallback:nil] lowercaseString];
    if(opening && ![@[@"popin",@"slide",@"fade",@"none"] containsObject:opening]) [problems addObject:@"settings.animations.open must be popin, slide, fade, none, true or false"];
    hwm_close_style=[closing isEqual:@"slide"] ? 1 : 0;
    if(closing && ![@[@"shrink",@"slide",@"fade",@"none"] containsObject:closing]) [problems addObject:@"settings.animations.close must be shrink, slide, fade, none, true or false"];
    hwm_close_fade=![closing isEqual:@"none"];
    NSString *snap=[[snapshot stringAt:@"snap" fallback:@"center"] lowercaseString];
    hwm_snap=0; // The plane never snaps the camera to strip columns.
    if(![@[@"center",@"column",@"none"] containsObject:snap]) [problems addObject:@"settings.snap must be center, column or none"];
    hwm_snap_threshold=[snapshot numberAt:@"snapThreshold" fallback:.15 minimum:.02 maximum:.6];
    hwm_magnetic_centering=[snapshot boolAt:@"magneticCentering" fallback:NO];
    hwm_auto_center=[snapshot boolAt:@"autoCenter" fallback:YES];
    hwm_pan_momentum=[snapshot boolAt:@"panMomentum" fallback:YES];
    id direction=[snapshot valueAt:@"wheelZoomDirection"] ?: @"device";
    if(![@[@"device",@"follow",@"reverse"] containsObject:direction])
        [problems addObject:@"settings.wheelZoomDirection must be device, follow or reverse"];
    hwm_wheel_direction=[direction isEqual:@"reverse"] ? HWM_WHEEL_REVERSE :
                        [direction isEqual:@"follow"] ? HWM_WHEEL_FOLLOW : HWM_WHEEL_DEVICE;
    hwm_display_preferences();
    dispatch_async(dispatch_get_main_queue(),^{ tana_locator_configure(snapshot); });
    hwm_set_mouse_mode([snapshot boolAt:@"mouseMode" fallback:NO]);
    NSString *gestureActivation=[[snapshot stringAt:@"gestureActivation" fallback:@"unmodified"] lowercaseString];
    atomic_store(&hwm_gesture_requires_fn,![gestureActivation isEqual:@"unmodified"]);
    if(![@[@"fn",@"unmodified"] containsObject:gestureActivation])
        [problems addObject:@"settings.gestureActivation must be fn or unmodified"];

    hwm_auto_center_radius=[snapshot numberAt:@"autoCenterDistance" fallback:200 minimum:20 maximum:400];
    hwm_zoom_click_threshold=[snapshot numberAt:@"zoomClickThreshold" fallback:.5 minimum:0 maximum:1];
    hwm_label_zoom=[snapshot numberAt:@"windowLabels" fallback:.6 minimum:0 maximum:1];
    id mouseApps=[snapshot valueAt:@"mouseApps"];
    if(mouseApps && ![mouseApps isKindOfClass:[NSArray class]]) { [problems addObject:@"settings.mouseApps must be a list of bundle identifiers"]; mouseApps=nil; }
    hwm_gesture_apps_set(&hwm_mouse_apps,mouseApps);
    id pinchApps=[snapshot valueAt:@"pinchApps"];
    if(pinchApps && ![pinchApps isKindOfClass:[NSArray class]]) { [problems addObject:@"settings.pinchApps must be a list of bundle identifiers"]; pinchApps=nil; }
    hwm_pinch_apps_set(pinchApps ?: hwm_pinch_default_apps());
    NSString *placement=[[snapshot stringAt:@"newWindowPlacement" fallback:@"center-gap"] lowercaseString];
    if(![@[@"center-gap",@"beside-focused",@"end"] containsObject:placement]) [problems addObject:@"settings.newWindowPlacement must be center-gap, beside-focused or end"];
    NSString *follow=[[snapshot stringAt:@"focusAfterScroll" fallback:@"none"] lowercaseString];
    hwm_focus_follow=[follow isEqual:@"none"] ? 0 : [follow isEqual:@"center"] ? 1 : 2;
    if(![@[@"center",@"pointer",@"none"] containsObject:follow]) [problems addObject:@"settings.focusAfterScroll must be center, pointer or none"];
    hwm_hud_enabled=[snapshot boolAt:@"hud" fallback:YES];
    hwm_haptics=[snapshot boolAt:@"haptics" fallback:YES];
    hwm_auto_pip=[snapshot boolAt:@"autoPip" fallback:YES];
    [hwm_shelf_names release]; hwm_shelf_names=[@[] copy];
    NSString *attention=[[snapshot stringAt:@"attention" fallback:@"badge"] lowercaseString];
    hwm_attention_mode=[attention isEqual:@"off"] ? 0 : [attention isEqual:@"title"] ? 2 : [attention isEqual:@"both"] ? 3 : 1;
    if(![@[@"off",@"badge",@"title",@"both"] containsObject:attention]) [problems addObject:@"settings.attention must be badge, title, both or off"];
    hwm_helper_auto=[snapshot boolAt:@"helper.autoReload" fallback:YES];
    NSString *loader=[snapshot stringAt:@"helper.command" fallback:nil];
    // Migrate the former built-in loader without requiring a config edit.
    if([loader isEqual:@"sudo -n /opt/homebrew/bin/yabai --load-sa"]) loader=nil;
    [hwm_helper_command release]; hwm_helper_command=[loader copy];
    hwm_dim_strength=[snapshot numberAt:@"dimInactive" fallback:0 minimum:0 maximum:.7];
    hwm_border_travel=[snapshot boolAt:@"border.travel" fallback:YES];
    hwm_border_spin=[snapshot numberAt:@"border.spin" fallback:0 minimum:0 maximum:120];
    hwm_parallax=[snapshot numberAt:@"wallpaper.parallax" fallback:0 minimum:0 maximum:.3];
    hwm_hot_reload=[snapshot boolAt:@"hotReload" fallback:YES];
    NSString *terminal=[snapshot stringAt:@"commands.terminal" fallback:nil],*browser=[snapshot stringAt:@"commands.browser" fallback:nil];
    [hwm_terminal_command release]; hwm_terminal_command=[terminal copy];
    [hwm_browser_command release]; hwm_browser_command=[browser copy];

    // "auto" yields to an external border tool rather than drawing a second outline.
    id border=[snapshot hasValueAt:@"border.enabled"] ? @([snapshot boolAt:@"border.enabled" fallback:YES]) : nil;
    hwm_border_mode=border ? ([border boolValue] ? 1 : 0) : 2;
    hwm_border_width=[snapshot numberAt:@"border.width" fallback:2 minimum:.5 maximum:12];
    hwm_border_radius=[snapshot numberAt:@"border.radius" fallback:12 minimum:0 maximum:40];
    double active[4]={.40,.72,1,1}, active2[4]={.71,.55,1,1}, inactive[4]={1,1,1,.14};
    hwm_config_color(snapshot,@"border.active",active,problems);
    memcpy(active2,active,sizeof(active)); if(![snapshot hasValueAt:@"border.active"]) { active2[0]=.71; active2[1]=.55; active2[2]=1; }
    hwm_config_color(snapshot,@"border.activeEnd",active2,problems);
    hwm_config_color(snapshot,@"border.inactive",inactive,problems);
    double wanted[4]={1,.71,.33,1};
    hwm_config_color(snapshot,@"border.attention",wanted,problems);
    memcpy(hwm_border_attention,wanted,sizeof(wanted));
    memcpy(hwm_border_active,active,sizeof(active)); memcpy(hwm_border_active_end,active2,sizeof(active2)); memcpy(hwm_border_inactive,inactive,sizeof(inactive));
    hwm_border_generation++;
    hwm_overview_dim=[snapshot numberAt:@"overview.dim" fallback:.38 minimum:0 maximum:.85];

    float dim=(float)[snapshot numberAt:@"inactiveOpacity" fallback:1 minimum:.3 maximum:1];
    if(dim!=hwm_inactive_alpha) { hwm_inactive_alpha=dim; hwm_alpha_sync(false); }

    // Gap setters reflow the strip; the layout animates to the new spacing.
    int gap=(int)[snapshot numberAt:@"gaps.inner" fallback:12 minimum:0 maximum:200];
    int top=(int)[snapshot numberAt:@"gaps.top" fallback:14 minimum:0 maximum:400],bottom=(int)[snapshot numberAt:@"gaps.bottom" fallback:12 minimum:0 maximum:400];
    int left=(int)[snapshot numberAt:@"gaps.left" fallback:12 minimum:0 maximum:400],right=(int)[snapshot numberAt:@"gaps.right" fallback:12 minimum:0 maximum:400];
    if(gap!=g_space_manager.window_gap) space_manager_set_window_gap_for_all_spaces(&g_space_manager,gap);
    if(top!=g_space_manager.top_padding) space_manager_set_top_padding_for_all_spaces(&g_space_manager,top);
    if(bottom!=g_space_manager.bottom_padding) space_manager_set_bottom_padding_for_all_spaces(&g_space_manager,bottom);
    if(left!=g_space_manager.left_padding) space_manager_set_left_padding_for_all_spaces(&g_space_manager,left);
    if(right!=g_space_manager.right_padding) space_manager_set_right_padding_for_all_spaces(&g_space_manager,right);

    for(NSString *problem in problems) warn("Tana2D: config: %s\n",problem.UTF8String);
    if(problems.count) hwm_hud([NSString stringWithFormat:@"Config: %@%@",problems[0],problems.count>1 ? [NSString stringWithFormat:@" (+%lu more, see config-status)",(unsigned long)problems.count-1] : @""]);
    else if(announce) hwm_hud(@"Config reloaded");
    [hwm_config_problems release]; hwm_config_problems=[problems copy];
    [snapshot release];
    hwm_wake();
    return true;
}
/* Tana2D saved the file itself, and the snapshot already holds what it wrote.
 * Unless the file had an edit not yet loaded when the save began, there is
 * nothing to reload: the poll's reload would only replace the HUD that
 * confirms the change with "Config reloaded". */
static void hwm_config_saved(double before)
{
    if(before==hwm_config_mtime) hwm_config_mtime=hwm_config_file_mtime();
}
/* Saving the file is enough: no reload command is needed. */
static void hwm_config_poll(void)
{
    static double last_check;
    double now=hwm_now();
    if(!hwm_hot_reload || !hwm_config || now-last_check<.5) return;
    last_check=now;
    double modified=hwm_config_file_mtime();
    if(modified && modified!=hwm_config_mtime) hwm_config_reload(true);
}
static void hwm_config_begin(void)
{
    NSString *path=[TanaConfig defaultPath];
    hwm_config=[[TanaConfig alloc] initWithPath:path defaultShortcuts:hwm_default_shortcuts()];
    if(![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        NSString *directory=path.stringByDeletingLastPathComponent;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL];
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"settings":@{@"motionStrength":@1,@"autofocus":@"pointer-movement",@"showStripMap":@NO,@"stripWidths":@[@(1.0/3),@.5,@(2.0/3),@1]},@"shortcuts":@{},@"appRules":@{}} options:NSJSONWritingPrettyPrinted error:NULL];
        int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL,0600);
        if(fd>=0) { write(fd,data.bytes,data.length); close(fd); }
    }
    hwm_config_reload(false);
    dispatch_async(dispatch_get_main_queue(),^{
        [[[NSWorkspace sharedWorkspace] notificationCenter] addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            (void)n; event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup("reload-config"),HWM_NAMED_ACTION);
        }];
    });
}
static NSString *hwm_bundle(struct window *w)
{
    return [[NSRunningApplication runningApplicationWithProcessIdentifier:w->application->pid] bundleIdentifier];
}
/* A browser's detached video: floated, pinned to every strip, tucked into a corner. */
static bool hwm_title_is_pip(NSString *title)
{
    static NSRegularExpression *pattern;
    if(!pattern) pattern=[[NSRegularExpression regularExpressionWithPattern:@"^Picture[- ]in[- ]Picture$" options:NSRegularExpressionCaseInsensitive error:NULL] retain];
    return title.length && [pattern firstMatchInString:title options:0 range:NSMakeRange(0,title.length)];
}
/* What the rules say about a window. The title is only asked for when a rule
 * could turn on it: that question is a round trip to the application. */
static NSDictionary *hwm_rule_for(struct window *w,TanaConfigSnapshot *snapshot)
{
    NSString *title=nil;
    if(snapshot.hasTitleRules || hwm_auto_pip) {
        // A title fetched off this thread when it changed; read here only when none is known.
        bool stale=false; NSString *fetched=hwm_ax_title_peek(w->id,&stale);
        if(fetched && !stale) title=fetched;
        else { char *raw=window_title_ts(w); title=raw ? @(raw) : nil; }
    }
    NSDictionary *rule=[snapshot propertiesForBundleIdentifier:hwm_bundle(w) title:title];
    if(hwm_auto_pip && !rule[@"titleMatched"] && hwm_title_is_pip(title)) {
        NSMutableDictionary *pip=[NSMutableDictionary dictionaryWithDictionary:rule ?: @{}];
        [pip addEntriesFromDictionary:@{@"floating":@YES,@"sticky":@YES,@"corner":@"bottom-right",@"titleMatched":@YES}];
        rule=pip;
    }
    return rule;
}
/* hwm_plane_place_free and hwm_plane_find_free live in plane_split.m. */
static void hwm_plane_arrange_grid(struct view *view)
{
    if(!view || hwm_paused || hwm_suspended) return;
    size_t count=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) count+=n->window_count;
    if(!count) return;
    struct window **windows=calloc(count,sizeof(*windows)); if(!windows) return;
    size_t used=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=hwm_tile(n->window_list[i]); if(w && !w->strip_close_ghost) windows[used++]=w;
    }
    size_t columns=(size_t)ceil(sqrt((double)used)),rows=columns?(used+columns-1)/columns:0;
    double *widths=calloc(columns?columns:1,sizeof(double)),*heights=calloc(rows?rows:1,sizeof(double));
    if(!widths || !heights) { free(windows); free(widths); free(heights); return; }
    hwm_undo_capture();
    for(size_t i=0;i<used;i++) { widths[i%columns]=fmax(widths[i%columns],windows[i]->strip_width); heights[i/columns]=fmax(heights[i/columns],windows[i]->strip_height); }
    double y=0;
    for(size_t row=0;row<rows;row++) {
        double x=0;
        for(size_t col=0;col<columns;col++) {
            size_t i=row*columns+col; if(i>=used) break;
            windows[i]->strip_world_x=x; windows[i]->strip_world_y=y;
            x+=widths[col]+view->window_gap;
        }
        y+=heights[row]+view->window_gap;
    }
    free(windows); free(widths); free(heights);
    hwm_layout(view,true); hwm_plane_fit_all(view);
}
/* Give a tile that has just joined the strip its place: beside the window it
 * was opened from, or in the gap between columns nearest the middle of the
 * screen. It is never left at the far end unless the configuration asks. */
static void hwm_place_new(struct view *view,struct window *w,NSDictionary *rule)
{
    (void)rule;
    CGRect bounds=hwm_bounds(view);
    /* New plane windows appear in the current camera, beside the opener when
     * available. This changes only the new point; existing windows never make
     * room or get reordered. */
    w->strip_placed=true; w->strip_shelf=0; w->strip_column=w->id;
    CGRect native=CGRectNull;
    bool measured=SLSGetWindowBounds(g_connection,w->id,&native)==kCGErrorSuccess &&
                  isfinite(native.size.width) && isfinite(native.size.height) &&
                  native.size.width>=160 && native.size.height>=100;
    double width=measured?native.size.width:(w->frame.size.width>0?w->frame.size.width:fmax(160,w->strip_width));
    double height=measured?native.size.height:(w->frame.size.height>0?w->frame.size.height:fmax(100,w->strip_height));
    NSDictionary *saved=hwm_late_take(w->id,w->application->pid,hwm_now());
    if(saved) {
        NSString *display=[saved[@"display"] isKindOfClass:NSString.class] ? saved[@"display"] : nil;
        int index=display.length ? hwm_planes_for_display_uuid(display) : -1;
        bool local=!display.length || (index>=0 && hwm_planes.plane[index].space==view->sid);
        HWMPlaneRect original={[saved[@"x"] doubleValue],[saved[@"y"] doubleValue],
            window_can_resize(w) ? [saved[@"width"] doubleValue] : width,
            window_can_resize(w) ? [saved[@"height"] doubleValue] : height};
        HWMPlanePoint point=local ? (HWMPlanePoint){original.x,original.y} :
            hwm_saved_fallback(hwm_view_camera(view,hwm_now()),bounds,measured?native:w->frame,width,height);
        w->strip_world_x=point.x; w->strip_world_y=point.y;
        w->strip_width=local?original.width:width; w->strip_height=local?original.height:height;
        if(local) {
            if(!hwm_zoom_restore_sizes) hwm_zoom_restore_sizes=[NSMutableSet new];
            [hwm_zoom_restore_sizes addObject:@(w->id)];
        }
        hwm_layout(view,false);
        if(!local) hwm_saved_transfer(w,view,display,original,index>=0);
        return;
    }
    /* A window the engine missed when it opened (hwm_adopt_missed_windows)
     * has been in sight, pinned to the screen, for a while already. It joins
     * the plane where it is shown, at the nearest free place, and the camera
     * stays put unless that place is out of view: flying it off beside the
     * focused window and taking the camera after it read as the window
     * snapping away long after it had appeared. */
    double now=hwm_now();
    if(measured && hwm_adopt_was_late(w->id,now) && CGRectIntersectsRect(native,bounds)) {
        double scale=hwm_plane_scale>0 ? hwm_plane_scale : 1;
        double x=hwm_offset(view,now)+(CGRectGetMidX(native)-bounds.origin.x)/scale-width*.5;
        double y=hwm_plane_camera_y(now)+(CGRectGetMidY(native)-bounds.origin.y)/scale-height*.5;
        hwm_plane_free_near(view,w,&x,&y,width,height);
        w->strip_world_x=x; w->strip_world_y=y; w->strip_width=width; w->strip_height=height;
        ++hwm_adopt_late_placed;
        hwm_layout(view,true);
        CGRect seen=CGRectMake(bounds.origin.x+(x-hwm_offset(view,now))*scale,bounds.origin.y+(y-hwm_plane_camera_y(now))*scale,width*scale,height*scale);
        if(!CGRectContainsRect(CGRectInset(bounds,-1,-1),seen))
            hwm_plane_set_camera(view,x-(bounds.size.width/scale-width)*.5,y-fmax(0,(bounds.size.height/scale-height)*.5),true);
        return;
    }
    struct window *anchor=w->strip_rule_anchor!=w->id ? hwm_tile(w->strip_rule_anchor) : NULL;
    if(!anchor) anchor=window_manager_find_window(&g_window_manager,g_window_manager.focused_window_id);
    if(anchor && anchor!=w && view_find_window_node(view,anchor->id)) {
        w->strip_world_x=anchor->strip_world_x+anchor->strip_width+view->window_gap;
        w->strip_world_y=anchor->strip_world_y;
    } else {
        w->strip_world_x=view->strip_target_offset+(bounds.size.width/hwm_plane_scale-width)*.5;
        w->strip_world_y=hwm_plane_y_target+(bounds.size.height/hwm_plane_scale-height)*.5;
    }
    /* The free place nearest that spot, as for windows a new split group
     * covers: it fills holes near the window in use instead of stepping out
     * past the edge of the arrangement, which spread windows out over time. */
    hwm_plane_free_near(view,w,&w->strip_world_x,&w->strip_world_y,width,height);
    w->strip_width=width; w->strip_height=height;
    hwm_layout(view,true); hwm_plane_set_camera(view,w->strip_world_x-(bounds.size.width/hwm_plane_scale-width)*.5,w->strip_world_y-(bounds.size.height/hwm_plane_scale-height)*.5,true);
}
/* `full` is false while the engine is in the middle of tiling the window:
 * everything but floating it can be done there, and the rest follows at once. */
static void hwm_apply_rule(struct window *w,bool full,bool late)
{
    if(!w) return;
    struct view *view=window_manager_find_managed_window(&g_window_manager,w);
    if(!view || view->layout!=VIEW_STRIP) view=hwm_view();
    if(!view) return;
    /* AppKit can attach a window to its parent after it was first seen. A
     * dialog, panel or child window takes no app rule (a width or a floating
     * frame is meant for main windows); it keeps its place by its owner. */
    if(!late) hwm_satellite_refresh_parent(w,window_parent(w->id));
    if(window_manager_is_secondary_window(w)) { hwm_satellite_adopt(w); return; }
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    NSDictionary *rule=hwm_rule_for(w,snapshot);
    bool by_title=snapshot.hasTitleRules || hwm_auto_pip;
    [snapshot release];
    // A title that arrived late only matters if a rule was waiting for it.
    if(late && (w->strip_ruled || !rule[@"titleMatched"])) return;
    CGRect bounds=hwm_bounds(view);
    bool wants_float=rule[@"floating"] && [rule[@"floating"] boolValue];
    if(!full && wants_float) return;
    bool first=!w->strip_ruled || late, changed=false;
    if(rule && first) {
        if(rule[@"titleMatched"] || full) w->strip_ruled=true;
        if([rule[@"autoWidth"] boolValue]) w->strip_width=fmax(240,fmin(bounds.size.width,w->frame.size.width));
        else if(rule[@"width"]) { double width=[rule[@"width"] doubleValue]; w->strip_width=fmax(160,width<=1 ? width*bounds.size.width : width); }
        if(rule[@"opacity"]) { w->strip_rule_alpha=[rule[@"opacity"] floatValue]; scripting_addition_set_opacity(w->id,w->strip_rule_alpha,.16f); w->strip_alpha=w->strip_rule_alpha; }
        w->strip_no_border=[rule[@"noBorder"] boolValue];
        w->strip_sticky=[rule[@"sticky"] boolValue];
        int shelf=rule[@"strip"] ? hwm_shelf_named(rule[@"strip"]) : -1;
        if(shelf>=0 && !w->strip_placed) w->strip_shelf=shelf;
        changed=true;
        /* "floating": false only takes back a window that floats. A new
         * window that does not is still waiting to settle (WINDOW_ADMIT),
         * and tiling it here would skip that: late-raised, late-attached
         * and late-modal windows of every app with a saved rule tiled. */
        if(full && rule[@"floating"] && (wants_float || window_check_flag(w,WINDOW_FLOAT))) {
            /* A tile leaving the plane gives up its plane transform first, as
             * Float does; kept, it drew the floating window wherever the plane
             * last put it, often off screen. The sweep retries a failed reset. */
            if(wants_float) (void)hwm_plane_reset_transform(w);
            window_manager_make_window_floating(&g_space_manager,&g_window_manager,w,wants_float,true);
            if(wants_float) {
                CGRect current=w->frame; SLSGetWindowBounds(g_connection,w->id,&current);
                double width=fmin(bounds.size.width,rule[@"width"] || rule[@"autoWidth"] ? w->strip_width : fmax(240,current.size.width));
                double height=fmin(bounds.size.height,rule[@"corner"] ? fmax(160,current.size.height) : fmin(650,bounds.size.height-120));
                CGRect target=CGRectMake(bounds.origin.x+(bounds.size.width-width)/2,bounds.origin.y+60,width,height);
                NSString *corner=rule[@"corner"];
                if(corner) {
                    target.origin.x=[corner hasSuffix:@"left"] ? bounds.origin.x+16 : CGRectGetMaxX(bounds)-width-16;
                    target.origin.y=[corner hasPrefix:@"top"] ? bounds.origin.y+16 : CGRectGetMaxY(bounds)-height-16;
                }
                hwm_float_to(w,target);
                scripting_addition_set_layer(w->id,LAYER_ABOVE);
                w->strip_placed=true;
            }
        }
    }
    if(full && !rule) w->strip_ruled=!by_title;
    bool tiled=view_find_window_node(view,w->id)!=NULL;
    if(tiled && !w->strip_placed) { hwm_place_new(view,w,rule); hwm_arrangement_window_opened(); }
    else if(changed && full) hwm_layout(view,true);
}
static void hwm_apply_app_rule_now(struct window *w) { hwm_apply_rule(w,true,false); }
/* Tiles of the view that were opened since Tana2D started and have no place yet. */
static void hwm_place_unplaced(struct view *view)
{
    static bool placing;
    if(placing || !hwm_ready || hwm_paused) return;
    placing=true;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(w && !w->strip_placed && w->strip_added>0) { hwm_apply_rule(w,false,false); break; }
    }
    placing=false;
}
static void horizontal_title_changed(struct window *w)
{
    if(!hwm_ready || !w || !w->is_root) return;
    hwm_plane_labels_title_changed(w);
    /* A rule that turns on the title may have had no title to go on when the
     * window opened. The new title is fetched off this thread: read here, a
     * busy application held up every frame on each change in a new window's
     * first seconds, which is when it retitles most. */
    if(!w->strip_ruled && w->strip_added>0 && hwm_now()-w->strip_added<4)
        (void)hwm_ax_title(w->id,w->ref,nil,hwm_now(),^(uint32_t id,NSString *title) { (void)title;
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(uintptr_t)id,HWM_APPLY_RULE_LATE); });
    if(!(hwm_attention_mode&2) || w->id==g_window_manager.focused_window_id || w->strip_attention || hwm_now()-w->strip_added<4) return;
    // Only a window that cannot be seen needs pointing out.
    struct view *view=hwm_view();
    bool tile=view && view_find_window_node(view,w->id);
    if(!tile || w->strip_close_ghost) return;
    bool visible=hwm_shelf_of(w)==hwm_shelf && !hwm_workflow_tab_hidden(w) && !CGRectIsNull(w->strip_last_frame) && CGRectIntersectsRect(w->strip_last_frame,hwm_screen(view));
    if(!visible) hwm_attention_set(w,true);
}
static void hwm_apply_app_rule(struct window *w)
{
    w->strip_rule_anchor=g_window_manager.focused_window_id;
    event_loop_post(&g_event_loop,HORIZONTAL_INPUT,(void *)(uintptr_t)w->id,HWM_APPLY_RULE);
}
static void hwm_toggle_mouse_mode(void)
{
    BOOL enabled=!atomic_load(&hwm_mouse_mode);
    double before=hwm_config_file_mtime();
    NSError *error=nil;
    if(![hwm_config setSetting:@(enabled) forKey:@"mouseMode" error:&error]) {
        warn("Tana2D: cannot save mouse mode: %s\n",error.localizedDescription.UTF8String);
        hwm_hud(@"Could not save Mouse Mode"); return;
    }
    hwm_config_saved(before);
    hwm_set_mouse_mode(enabled);
    hwm_hud(enabled ? @"Mouse Mode on   ·   ⌘ Wheel to zoom   ·   Middle-drag to pan" : @"Mouse Mode off");
}
/* Give the focused application the two-finger pinch over its content, or
 * take it back for the plane; saved in settings.pinchApps. */
static void hwm_pinch_app_toggle(void)
{
    struct window *w=hwm_action_window();
    NSString *bundle=w?hwm_bundle(w):nil;
    if(!bundle.length) { hwm_hud(@"No application to set the pinch for"); return; }
    NSMutableArray *apps=[[hwm_pinch_apps_list() mutableCopy] autorelease];
    BOOL takes=![apps containsObject:bundle];
    if(takes) [apps addObject:bundle]; else [apps removeObject:bundle];
    NSError *error=nil;
    double before=hwm_config_file_mtime();
    if(![hwm_config setSetting:apps forKey:@"pinchApps" error:&error]) {
        warn("Tana2D: cannot save pinch preference: %s\n",error.localizedDescription.UTF8String);
        hwm_hud(@"Could not save the pinch preference"); return;
    }
    hwm_config_saved(before);
    hwm_pinch_apps_set(apps);
    const char *name=w->application && w->application->name ? w->application->name : "This app";
    hwm_hud(takes ? [NSString stringWithFormat:@"Two-finger pinch over %s is now its own. Three fingers zoom the workspace",name]
                  : [NSString stringWithFormat:@"Two-finger pinch over %s now zooms the workspace",name]);
}
static void hwm_remember_app(const char *action)
{
    struct window *w=hwm_action_window();
    NSString *bundle=w?hwm_bundle(w):nil; if(!bundle.length) return;
    TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
    TanaAppRule *rule=[snapshot ruleForBundleIdentifier:bundle];
    double width=rule?rule.width:0;
    BOOL floating=rule?rule.floating:window_check_flag(w,WINDOW_FLOAT),beside=rule?rule.openBesideCurrent:YES;
    if(strcmp(action,"remember-width")==0) width=w->strip_width>0?w->strip_width:w->frame.size.width;
    if(strcmp(action,"remember-floating")==0) floating=!floating;
    if(strcmp(action,"remember-beside")==0) beside=!beside;
    NSError *error=nil;
    double before=hwm_config_file_mtime();
    if(![hwm_config rememberRuleForBundleIdentifier:bundle width:width floating:floating openBesideCurrent:beside error:&error]) warn("Tana2D: cannot save app preference: %s\n",error.localizedDescription.UTF8String);
    else hwm_config_saved(before);
    [snapshot release];
}
static NSArray *hwm_palette_commands(void);
/* Spatial navigation is independent of the engine's historical leaf order. */
static bool hwm_plane_direction_action(const char *name)
{
    bool moving=!strncmp(name,"move-",5);
    const char *direction=moving?name+5:name;
    int dx=!strcmp(direction,"right")?1:!strcmp(direction,"left")?-1:0;
    int dy=!strcmp(direction,"down")?1:!strcmp(direction,"up")?-1:0;
    if(!dx && !dy) return false;
    if(hwm_plane_pointer_owned()) return true;
    struct view *view=hwm_view(); struct window *window=hwm_action_window();
    if(hwm_paused || hwm_suspended || !view || !window || !view_find_window_node(view,window->id)) return true;
    if(moving) {
        hwm_reconnect_forget(window->id);
        hwm_undo_capture();
        hwm_group_drag_begin(view,window);
        double was_x=window->strip_world_x,was_y=window->strip_world_y;
        window->strip_world_x+=dx*(window->strip_width+view->window_gap);
        window->strip_world_y+=dy*(window->strip_height+view->window_gap);
        if(hwm_group_drag_active()) {
            // Translate the group rigidly. A lone window retains its swap behavior.
            for(size_t i=0;i<hwm_group_drag_count;i++) {
                struct window *peer=hwm_tile(hwm_group_drag[i].id);
                if(peer) {
                    peer->strip_world_x+=window->strip_world_x-was_x;
                    peer->strip_world_y+=window->strip_world_y-was_y;
                }
            }
            hwm_group_drag_count=0;
        } else {
            /* A window moved onto its neighbour trades places with it, as in a
             * row or grid; it used to land exactly on top of it. One it only
             * grazes moves aside to the nearest free place instead. */
            struct window *under=NULL; double most=0;
            for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
                struct window *other=hwm_tile(n->window_list[i]);
                if(!other || other==window || other->strip_close_ghost || hwm_workflow_tab_hidden(other)) continue;
                double ow=fmin(window->strip_world_x+window->strip_width,other->strip_world_x+other->strip_width)-fmax(window->strip_world_x,other->strip_world_x);
                double oh=fmin(window->strip_world_y+window->strip_height,other->strip_world_y+other->strip_height)-fmax(window->strip_world_y,other->strip_world_y);
                if(ow>0 && oh>0 && ow*oh>most) { most=ow*oh; under=other; }
            }
            if(under && most>.5*fmin(window->strip_width*window->strip_height,under->strip_width*under->strip_height)) {
                under->strip_world_x=was_x; under->strip_world_y=was_y;
            } else if(under) {
                double x=window->strip_world_x,y=window->strip_world_y;
                hwm_plane_find_free(view,window,&x,&y,window->strip_width,window->strip_height);
                window->strip_world_x=x; window->strip_world_y=y;
            }
        }
        hwm_layout(view,true);
        CGRect bounds=hwm_bounds(view);
        hwm_plane_set_camera(view,window->strip_world_x+(window->strip_width-bounds.size.width/hwm_plane_scale)*.5,
                                  window->strip_world_y+(window->strip_height-bounds.size.height/hwm_plane_scale)*.5,true);
        return true;
    }
    struct window *best=NULL; double score=INFINITY;
    double cx=window->strip_world_x+window->strip_width*.5,cy=window->strip_world_y+window->strip_height*.5;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *candidate=hwm_tile(n->window_list[i]);
        if(!candidate || candidate==window || candidate->strip_close_ghost || hwm_workflow_tab_hidden(candidate)) continue;
        double x=candidate->strip_world_x+candidate->strip_width*.5-cx;
        double y=candidate->strip_world_y+candidate->strip_height*.5-cy;
        double forward=x*dx+y*dy,side=fabs(dx?y:x);
        if(forward<=.5) continue;
        double distance=hypot(forward,side)+side*2;
        if(distance<score) { score=distance; best=candidate; }
    }
    // hwm_nav_to frames the window's split group as a whole (hwm_plane_frame_rect).
    if(best) hwm_nav_to(view,best);
    return true;
}
#include "plane_actions.m"

/* `hwm_named_action` is also the daemon's fall-through parser. Keep this
 * recognition side-effect free so status and unknown tokens cannot commit a
 * pending navigation cursor merely by being inspected. Commands handled above
 * this helper intentionally preserve their existing no-flush behavior. */
static bool hwm_named_action_requires_navigation_flush(const char *name)
{
    if(!name) return false;
    if(hwm_navigation_command(name)) return true;
    if(!strcmp(name,"reload-config") || !strcmp(name,"arrange-grid") || !strcmp(name,"tile-screen") || !strcmp(name,"maximize") ||
       !strcmp(name,"select-window") || !strcmp(name,"select-window-alt") || !strcmp(name,"fit-all") ||
       !strcmp(name,"fit-focused") || !strcmp(name,"actual-size") || !strcmp(name,"quit") ||
       !strcmp(name,"commands") || !strcmp(name,"palette") || !strcmp(name,"remember-width") || !strcmp(name,"pinch-app") ||
       !strcmp(name,"remember-floating") || !strcmp(name,"remember-beside") || !strcmp(name,"float") ||
       !strcmp(name,"full") || !strcmp(name,"center") || !strcmp(name,"home") || !strcmp(name,"pause") ||
       !strcmp(name,"reflow") || !strcmp(name,"close") || !strcmp(name,"terminal") || !strcmp(name,"browser") ||
       !strcmp(name,"swap-left") || !strcmp(name,"swap-right") || !strcmp(name,"float-alt") || !strcmp(name,"full-alt") || !strcmp(name,"terminal-keypad") ||
       !strcmp(name,"full-keypad") || !strcmp(name,"undo") || !strcmp(name,"redo") || !strcmp(name,"preset-width") ||
       !strcmp(name,"previous") || !strcmp(name,"utility-mark") || !strcmp(name,"utility") ||
       !strcmp(name,"mark") || !strcmp(name,"jump-mark") || !strcmp(name,"find-window") || !strcmp(name,"tidy")) return true;
    return !strncmp(name,"exec:",5) || !strncmp(name,"jump:",5) || !strncmp(name,"goto:",5) ||
           !strncmp(name,"layout-load:",12) || !strncmp(name,"layout-save:",12);
}

static bool hwm_named_action(const char *name)
{
    if(!name) return false;
#ifdef HWM_NATIVE_ZOOM
    if(!strcmp(name,"hover-settle")) { hwm_hover_settle(); return true; }
#endif
    if(!strcmp(name,"drag-overview") || !strcmp(name,"drag-overview-end")) {
        if(!hwm_paused && !hwm_suspended) hwm_drag_overview(hwm_view(),!strcmp(name,"drag-overview"));
        return true;
    }
    if(!strcmp(name,"mouse-mode")) { hwm_toggle_mouse_mode(); return true; }
    if(hwm_plane_direction_action(name)) return true;
    // Old strip and repacking commands have no meaning on the plane.
    if(!strncmp(name,"strip-",6) || !strncmp(name,"send-strip-",11) ||
       [@[@"consume",@"expel",@"tabs",@"move-first",@"move-last",@"fit-two",@"fit-visible",@"equalize",@"sticky"] containsObject:@(name)]) return true;
    if(!strcmp(name,"overview")) { hwm_plane_fit_all(hwm_view()); return true; }
    if(!strcmp(name,"overview-close")) return true;
    if(strcmp(name,"setup")==0) {
        dispatch_async(dispatch_get_main_queue(),^{ [[TanaSetup shared] showForStartup:NO preview:NO]; }); return true;
    }
    // Native fullscreen belongs to the focused window, wherever the plane is:
    // it must work from inside a fullscreen Space and mid-gesture alike.
    if(strcmp(name,"fullscreen")==0) { if(!hwm_paused) hwm_fullscreen_toggle(); return true; }
    // Every recognized command below acts on the window the cursor reached.
    // Do not flush while probing an unknown or read-only daemon token.
    if(!hwm_named_action_requires_navigation_flush(name)) return false;
    if(hwm_plane_pointer_owned() && strcmp(name,"pause") && strcmp(name,"quit") && strcmp(name,"close")) return true;
    hwm_nav_flush();
    if(hwm_navigation_command(name)) { hwm_navigation_action(hwm_view(),name); return true; }
    if(strcmp(name,"reload-config")==0) { hwm_config_reload(true); return true; }
    if(strcmp(name,"arrange-grid")==0) { hwm_plane_arrange_grid(hwm_view()); return true; }
    if(strcmp(name,"tile-screen")==0) { hwm_plane_tile_screen(hwm_view()); return true; }
    if(strcmp(name,"tidy")==0) { if(!hwm_paused && !hwm_suspended) hwm_plane_tidy_windows(hwm_view()); return true; }
    if(strcmp(name,"find-window")==0) { if(!hwm_paused && !hwm_suspended) hwm_find_window_open(); return true; }
    if(strncmp(name,"goto:",5)==0) {
        char *end=NULL; unsigned long wid=strtoul(name+5,&end,10);
        if(!hwm_paused && !hwm_suspended && end && end!=name+5 && !*end && wid && wid<=UINT32_MAX) hwm_go_to_window((uint32_t)wid);
        return true;
    }
    if(strcmp(name,"pinch-app")==0) { hwm_pinch_app_toggle(); return true; }
    if(strcmp(name,"maximize")==0) {
        struct window *w=hwm_action_window();
        if(w && hwm_undo_maximized()==w->id && hwm_undo_restore()) {
            hwm_hud(@"Restored previous layout"); return true;
        }
        if(w && !hwm_paused && !hwm_suspended) {
            hwm_plane_maximize(hwm_view());
            hwm_undo_mark_maximized(w->id);
        }
        return true;
    }
    if((strcmp(name,"select-window")==0 || strcmp(name,"select-window-alt")==0)) {
        if(hwm_paused || hwm_suspended) return true;
        hwm_plane_pointer_finish(false);
        // Toggle: zoom out to the whole workspace, or back to the focused window at 100%.
        if(atomic_load(&hwm_workspace_browsing)) { hwm_browse_return(hwm_view()); return true; }
        hwm_planes_follow_cursor(true);
        if(atomic_load(&hwm_plane_hidden) || mission_control_is_active()) return true;
        hwm_hold_focus(); hwm_plane_fit_all(hwm_view()); return true;
    }
    if(strcmp(name,"fit-all")==0) { hwm_plane_pointer_finish(false); hwm_plane_fit_all(hwm_view()); return true; }
    if(strcmp(name,"fit-focused")==0) { hwm_plane_fit_focused(hwm_view()); return true; }
    if(strcmp(name,"actual-size")==0) { hwm_plane_actual_size(hwm_view()); return true; }
    if(strncmp(name,"exec:",5)==0) { hwm_spawn(@(name+5)); return true; }
    if(hwm_extras_action(name)) { hwm_wake(); return true; }
    // Shutdown runs from the tick, after this command has returned.
    if(strcmp(name,"quit")==0) { hwm_stop_requested=1; hwm_wake(); return true; }
    if(strcmp(name,"commands")==0 || strcmp(name,"palette")==0) {
        dispatch_async(dispatch_get_main_queue(),^{
            [[TanaPalette shared] toggleWithCommands:hwm_palette_commands() run:^(NSString *chosen) {
                event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(chosen.UTF8String),HWM_NAMED_ACTION);
            }];
        }); return true;
    }
    if(strcmp(name,"remember-width")==0 || strcmp(name,"remember-floating")==0 || strcmp(name,"remember-beside")==0) { hwm_remember_app(name); hwm_hud(@"App preference saved"); return true; }
    const char *names[]={"left","right","move-left","move-right","swap-left","swap-right","move-first","move-last","float","full","center","home","pause","reflow","close","terminal","browser","overview","float-alt","full-alt","terminal-keypad","full-keypad","overview-close"};
    int actions[]={HWM_LEFT,HWM_RIGHT,HWM_MOVE_LEFT,HWM_MOVE_RIGHT,HWM_MOVE_LEFT,HWM_MOVE_RIGHT,HWM_MOVE_FIRST,HWM_MOVE_LAST,HWM_FLOAT,HWM_FULL,HWM_CENTER,HWM_HOME,HWM_PAUSE,HWM_REFLOW,HWM_CLOSE,HWM_TERMINAL,HWM_BROWSER,HWM_OVERVIEW,HWM_FLOAT,HWM_FULL,HWM_TERMINAL,HWM_FULL,HWM_OVERVIEW_CANCEL};
    _Static_assert(sizeof(names)/sizeof(*names)==sizeof(actions)/sizeof(*actions),"Named commands must match their actions");
    for(size_t i=0;i<sizeof(actions)/sizeof(*actions);i++) if(strcmp(name,names[i])==0) {
        if(actions[i]==HWM_FLOAT || actions[i]==HWM_FULL) hwm_undo_capture();
        hwm_action(actions[i]); return true;
    }
    if(hwm_paused || hwm_overview_active || hwm_suspended) return false;
    if(strcmp(name,"previous")==0) { hwm_preserve_focus_window=hwm_workflow_previous.id; hwm_preserve_focus_until=hwm_now()+.6; }
    bool handled=hwm_workflow_action(name);
    if(handled) { hwm_state_pending=true; hwm_wake(); }
    if(handled && strcmp(name,"preset-width")==0) {
        struct view *view=hwm_view(); struct window *w=hwm_action_window();
        if(view && w) hwm_hud([NSString stringWithFormat:@"Width %.0f%%",100*w->strip_width/hwm_bounds(view).size.width]);
    }
    if(handled && strcmp(name,"redo")==0) hwm_hud(@"Arrangement redone");
    if(handled && strcmp(name,"undo")==0) hwm_hud(@"Arrangement restored");
    if(handled && strcmp(name,"tabs")==0) hwm_hud(@"Stack / tabs toggled");
    return handled;
}
