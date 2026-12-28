#ifndef HWM_NAVIGATION_LOAN_TEST
/* Runs on the model queue. The palette passes names and ids, never mutable
 * windows, across to this queue. A view is a camera location, not a layout. */
static HWMViewHistory *hwm_history_for(struct view *view)
{
    static HWMHistorySlot history[HWM_DISPLAY_PLANES];
    static uint64_t used;
    return hwm_history_space(history,HWM_DISPLAY_PLANES,&used,view->sid);
}
static HWMPlaneCamera hwm_place_now(struct view *view)
{
    double now=hwm_clock();
    double x=hwm_offset(view,now),y=hwm_plane_camera_y(now);
    return (HWMPlaneCamera){x,y,hwm_plane_scale};
}
static void hwm_record_place(struct view *view)
{
    if(!view || !hwm_view_live(view) || hwm_mouse_browsing() || hwm_camera_animating || view->strip_scrolling ||
       hwm_plane_y_scrolling || hwm_plane_pointer_owned() || hwm_plane_gesture.active ||
       __atomic_load_n(&__pending_gesture,__ATOMIC_RELAXED)) return;
    hwm_history_visit(hwm_history_for(view),hwm_place_now(view));
}
static void hwm_visit_place(struct view *view,HWMPlaneCamera point)
{
    hwm_hold_focus();
    hwm_plane_selecting=false; atomic_store(&hwm_workspace_browsing,false);
    hwm_menu_status();
    hwm_plane_transition_to(view,point.x,point.y,point.scale,true);
}
static NSString *hwm_bookmark_key(struct view *view)
{
    uint32_t display=hwm_planes_display_of(view->sid);
    if(!display) display=CGMainDisplayID();
    CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(display);
    NSString *name=uuid ? [(NSString *)CFUUIDCreateString(NULL,uuid) autorelease] : @"main";
    if(uuid) CFRelease(uuid);
    return [@"Tana2D.ViewBookmarks." stringByAppendingString:name];
}
static void hwm_view_palette(struct view *view,bool saving)
{
    NSDictionary *views=[[NSUserDefaults standardUserDefaults] dictionaryForKey:hwm_bookmark_key(view)];
    NSMutableArray *rows=[NSMutableArray array];
    if(saving) [rows addObject:@[@"save-place:",@"Type a name and press Return",@"Save view"]];
    else {
        for(NSString *key in [views.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
            HWMPlaneCamera camera;
            if(!hwm_bookmark_camera(views[key],&camera)) continue;
            [rows addObject:@[[@"visit-place:" stringByAppendingString:key],key,[NSString stringWithFormat:@"%.0f%%",100*camera.scale]]];
        }
        if(!rows.count) { hwm_hud(@"Save a view first"); return; }
    }
    dispatch_async(dispatch_get_main_queue(),^{
        TanaPalette *palette=[TanaPalette shared];
        [palette toggleWithCommands:rows run:^(NSString *chosen){
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(chosen.UTF8String),HWM_NAMED_ACTION);
        }];
        palette.field.placeholderString=saving ? @"Name this view…" : @"Find a view…    ⌥ Return to remove";
        palette.field.accessibilityLabel=saving ? @"Save view" : @"Recall view";
    });
}
static void hwm_bookmark_action(struct view *view,NSString *command)
{
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSString *key=hwm_bookmark_key(view);
    NSMutableDictionary *views=[NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:key] ?: @{}];
    NSString *name=[[command substringFromIndex:[command rangeOfString:@":"].location+1]
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(!name.length || name.length>80) { hwm_hud(@"Use a view name of 1 to 80 characters"); return; }
    if([command hasPrefix:@"visit-place:"]) {
        HWMPlaneCamera camera;
        if(!hwm_bookmark_camera(views[name],&camera)) { hwm_hud(@"View not found or invalid on this display"); return; }
        hwm_visit_place(view,camera);
        return;
    }
    if([command hasPrefix:@"save-place:"]) {
        HWMPlaneCamera p=hwm_place_now(view);
        if(!hwm_history_camera_valid(p)) { hwm_hud(@"Cannot save this view"); return; }
        views[name]=@[@(p.x),@(p.y),@(p.scale)];
        hwm_hud([@"Saved view “" stringByAppendingFormat:@"%@”",name]);
    } else {
        [views removeObjectForKey:name]; hwm_hud(@"View removed");
    }
    [defaults setObject:views forKey:key];
}

#endif /* !HWM_NAVIGATION_LOAN_TEST */
/* A loan only owns the two affected rectangles. It must never roll back an
 * unrelated window that the user moved while consulting a reference. */
typedef struct { HWMWorkflowIdentity identity; HWMPlaneRect rect; } HWMLoanSlot;
static struct { uint64_t sid; HWMLoanSlot slots[2]; HWMPlaneCamera camera; } hwm_loan;
static HWMLoanSlot hwm_loan_slot(struct window *w)
{
    return (HWMLoanSlot){hwm_workflow_identity(w),{w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height}};
}
static void hwm_loan_set(struct window *w,HWMPlaneRect r)
{
    w->strip_world_x=r.x; w->strip_world_y=r.y; w->strip_width=r.width; w->strip_height=r.height;
}
/* A close or move can leave a loan with nothing left on its original
 * plane. Do not let that stale record block future summons indefinitely. */
static void hwm_loan_discard_if_empty(void)
{
    if(!hwm_loan.sid) return;
    for(int i=0;i<2;i++) {
        struct window *w=hwm_workflow_live(hwm_loan.slots[i].identity);
        struct view *home=w ? window_manager_find_managed_window(&g_window_manager,w) : NULL;
        if(home && home->sid==hwm_loan.sid && view_find_window_node(home,w->id)) return;
    }
    hwm_loan.sid=0;
}
static void hwm_return_loan(struct view *view)
{
    hwm_loan_discard_if_empty();
    if(!hwm_loan.sid) { hwm_hud(@"No summoned window"); return; }
    if(hwm_loan.sid!=view->sid) { hwm_hud(@"Return the window on its original display"); return; }
    struct window *original=hwm_workflow_live(hwm_loan.slots[0].identity);
    for(int i=0;i<2;i++) {
        struct window *w=hwm_workflow_live(hwm_loan.slots[i].identity);
        if(w && view_find_window_node(view,w->id)) hwm_loan_set(w,hwm_loan.slots[i].rect);
    }
    hwm_loan.sid=0;
    hwm_layout(view,true);
    hwm_visit_place(view,hwm_loan.camera);
    if(original && view_find_window_node(view,original->id)) {
        hwm_preserve_focus_window=original->id; hwm_preserve_focus_until=hwm_now()+1;
        hwm_focus_queue_enqueue(&hwm_nav_window,&hwm_nav_pending,&hwm_nav_automatic,original->id,false);
        hwm_nav_time=hwm_now();
    }
}
static void hwm_summon(struct view *view,uint32_t wid)
{
    hwm_loan_discard_if_empty();
    if(hwm_loan.sid) { hwm_hud(@"Return the summoned window first"); return; }
    struct window *w=window_manager_find_window(&g_window_manager,wid);
    struct window *anchor=hwm_action_window();
    if(!anchor || !w || anchor==w || !view_find_window_node(view,anchor->id) || !view_find_window_node(view,wid) ||
       !hwm_plane_split_shown(w) || !hwm_plane_split_shown(anchor) ||
       !window_check_flag(w,WINDOW_RESIZABLE) || !window_check_flag(anchor,WINDOW_RESIZABLE)) {
        hwm_hud(@"Choose another resizable window on this display"); return;
    }
    CGRect b=hwm_bounds(view);
    double gap=fmax(0,view->window_gap), width=floor((b.size.width-gap)/2);
    if(width<160 || b.size.height<100) return;
    hwm_undo_capture();
    hwm_loan.sid=view->sid; hwm_loan.camera=hwm_place_now(view);
    hwm_loan.slots[0]=hwm_loan_slot(anchor); hwm_loan.slots[1]=hwm_loan_slot(w);
    double x=round(hwm_loan.camera.x),y=round(hwm_loan.camera.y);
    hwm_loan_set(anchor,(HWMPlaneRect){x,y,width,b.size.height});
    hwm_loan_set(w,(HWMPlaneRect){x+width+gap,y,b.size.width-width-gap,b.size.height});
    hwm_layout(view,true); hwm_visit_place(view,(HWMPlaneCamera){x,y,1});
    hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=hwm_now()+1;
    hwm_focus_queue_enqueue(&hwm_nav_window,&hwm_nav_pending,&hwm_nav_automatic,w->id,false); hwm_nav_time=hwm_now();
    hwm_hud(@"Summoned · use Return summoned window to put it back");
}
#ifndef HWM_NAVIGATION_LOAN_TEST
static bool hwm_navigation_command(const char *name)
{
    return !strcmp(name,"view-back") || !strcmp(name,"view-forward") || !strcmp(name,"save-view") ||
        !strcmp(name,"recall-view") || !strncmp(name,"save-place:",11) || !strncmp(name,"visit-place:",12) ||
        !strncmp(name,"remove-place:",13) || !strncmp(name,"summon:",7) || !strcmp(name,"return-window") ||
        !strcmp(name,"mark-window") || !strcmp(name,"clear-marks") || !strcmp(name,"group-windows") || !strcmp(name,"tile-marked");
}
static void hwm_navigation_action(struct view *view,const char *name)
{
    if(!view || hwm_suspended || hwm_paused || atomic_load(&hwm_plane_hidden)) return;
    hwm_record_place(view);
    if(!strcmp(name,"view-back") || !strcmp(name,"view-forward")) {
        bool forward=!strcmp(name,"view-forward");
        HWMPlaneCamera goal;
        if(hwm_history_step_from_target(hwm_history_for(view),forward,
                                        hwm_camera_animating && hwm_view_live(view),hwm_camera_target,&goal))
            hwm_visit_place(view,goal);
        else hwm_hud(forward ? @"No later view" : @"No earlier view");
    } else if(!strcmp(name,"save-view") || !strcmp(name,"recall-view")) hwm_view_palette(view,!strcmp(name,"save-view"));
    else if(!strncmp(name,"summon:",7)) {
        char *end=NULL; unsigned long wid=strtoul(name+7,&end,10);
        if(end && !*end && wid && wid<=UINT32_MAX) hwm_summon(view,(uint32_t)wid);
    } else if(!strcmp(name,"return-window")) hwm_return_loan(view);
    else if(strchr(name,':')) hwm_bookmark_action(view,@(name));
    else if(hwm_group_action(view,name)) { hwm_state_pending=true; hwm_wake(); }
}

/* Space during a title-bar drag fits the plane. Rebase the exact grab offset
 * when the scale changes, including during native AppKit tracking. */
static void hwm_drag_overview(struct view *view,bool enter)
{
    static HWMPlaneCamera saved;
    static uint64_t sid;
    if(!view || enter==hwm_drag_overview_active) return;
    struct window *w=window_manager_find_window(&g_window_manager,hwm_drag_window);
    bool dragging=w && !hwm_drag_native_finishing;
    HWMPlaneCamera goal=saved;
    if(enter) {
        if(!dragging || (hwm_drag_native && !hwm_drag_native_moved)) return;
        CGRect b=hwm_bounds(view); HWMPlaneRect world=hwm_plane_bounds(view,false);
        if(!hwm_plane_rect_valid(world)) return;
        saved=hwm_place_now(view); sid=view->sid;
        goal=hwm_plane_camera_fit(world,(HWMPlaneRect){0,0,b.size.width,b.size.height},36);
        if(goal.scale>=saved.scale) return;
    }
    hwm_drag_overview_active=enter;
    if(view->sid!=sid) return;
    if(!dragging) { hwm_visit_place(view,goal); return; }
    CGRect b=hwm_bounds(view);
    HWMPlaneCamera current=hwm_place_now(view);
    double dx=hwm_drag_point.x-b.origin.x,dy=hwm_drag_point.y-b.origin.y;
    double grabX=current.x+dx/current.scale-w->strip_world_x,grabY=current.y+dy/current.scale-w->strip_world_y;
    if(!enter) {
        goal.x=current.x+dx/current.scale-dx/goal.scale;
        goal.y=current.y+dy/current.scale-dy/goal.scale;
    }
    hwm_drag_camera_owned=true;
    hwm_plane_scale=hwm_drag_scale=goal.scale;
    hwm_plane_fit_active=hwm_zoom_workspace=goal.scale<1;
    hwm_plane_set_camera(view,goal.x,goal.y,false);
    hwm_drag_camera_owned=false;
    hwm_drag_camera_x=goal.x; hwm_drag_camera_y=goal.y;
    hwm_drag_edge_pan=(HWMPlaneEdgePan){0};
    hwm_drag_pointer_origin=hwm_drag_point;
    hwm_drag_world_origin=CGPointMake(goal.x+dx/goal.scale-grabX,goal.y+dy/goal.scale-grabY);
    if(hwm_drag_native) { hwm_drag_native_projected=true; hwm_drag_native_unscaled=false; }
    hwm_tile_reset(); hwm_drag_snap_reset(); hwm_snap_ease_reset();
    hwm_drag_move=hwm_drag_world_origin; hwm_drag_move_pending=false;
    hwm_drag_submit_plane(view,w,hwm_drag_move); hwm_wake();
}

/* The local CLI reports camera intersection, not occlusion by another app.
 * Window titles use the finder's nonblocking cache. */
static void hwm_agent_list(FILE *rsp)
{
    NSMutableArray *rows=[NSMutableArray array];
    struct view *view=hwm_view(); double now=hwm_now();
    size_t limit=g_window_manager.window.count,count=0;
    struct window **windows=calloc(limit ?: 1,sizeof(*windows));
    if(!windows) { daemon_fail(rsp,"could not collect windows\n"); return; }
    table_for(struct window *w,g_window_manager.window,{ if(count<limit && hwm_find_listed(w)) windows[count++]=w; })
    for(size_t i=0;i<count;i++) {
        struct window *w=windows[i]; double distance;
        NSString *where=view ? hwm_find_where(view,w,now,&distance) : @"";
        NSString *title=hwm_ax_title(w->id,w->ref,@"",now,nil);
        struct view *home=window_manager_find_managed_window(&g_window_manager,w);
        bool focused=w->id==g_window_manager.focused_window_id;
        bool accessible=w->ref && !w->application->firefox_ax_unavailable;
        // With no AX element, verify a visible hit on the actual surface
        // before telling a visual agent to continue. Never infer text focus.
        if(focused && !accessible) {
            CGRect r=w->strip_last_frame;
            focused=application_is_frontmost(w->application) && !CGRectIsEmpty(r) &&
                window_manager_find_window_at_point(&g_window_manager,CGPointMake(CGRectGetMidX(r),CGRectGetMidY(r)))==w;
        }
        [rows addObject:@{@"id":@(w->id),@"pid":@(w->application->pid),@"app":w->application->name ? @(w->application->name) : @"",
            @"title":title,@"accessibility":@(accessible),@"location":where,@"on_screen":@([where isEqualToString:@"On screen"]),
            @"display":@(home ? hwm_planes_display_of(home->sid) : 0),@"focused":@(focused),
            @"selected":@(hwm_group_is_marked(w->id)),@"native":@(!w->strip_plane_scaled && !w->strip_offscreen && !w->strip_native_move_pending)}];
    }
    free(windows);
    NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"windows":rows,@"zoom":@(hwm_plane_scale),
       @"moving":@(hwm_camera_animating || (view && view->strip_scrolling) || hwm_plane_y_scrolling || hwm_zoom_landing),
       @"paused":@(hwm_paused),@"ready":@(hwm_ready && hwm_backend_ok && !hwm_suspended)} options:0 error:NULL];
    if(!json) { daemon_fail(rsp,"could not serialize windows\n"); return; }
    fwrite(json.bytes,1,json.length,rsp); fputc('\n',rsp);
}

#endif /* !HWM_NAVIGATION_LOAN_TEST */
