/* Finding windows on the plane, and tidying it.
 *
 * After long use windows end up spread far apart, so the one wanted is often
 * out of sight with no hint of where it went. Two things help:
 *
 * - The window finder (find-window, also part of the command palette) lists
 *   every window by application and title, most recently used first, each
 *   with where it is from the current view ("On screen", "→ 2 screens",
 *   "Minimized"). Typing filters; Return shows the window at 100%, framing
 *   its split group, wherever it is.
 * - Tidy up (tidy) closes up the empty stretches between windows and moves
 *   any window mostly hidden behind another to the nearest free place. Every
 *   window keeps its place relative to the others (one above another stays
 *   above it), and the focused window does not move (plane_tidy.h). Undo
 *   puts everything back. */
#include "plane_tidy.h"

/* The free place nearest (x, y) for a width x height window, clear of every
 * other tile of the view by one window gap (hwm_plane_nearest_free). */
static void hwm_plane_free_near(struct view *view,struct window *w,double *x,double *y,double width,double height)
{
    if(!view || !x || !y || !isfinite(*x) || !isfinite(*y)) return;
    size_t total=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) total+=(size_t)n->window_count;
    HWMPlaneRect *obstacles=calloc(total ? total : 1,sizeof(*obstacles));
    if(!obstacles) return;
    size_t count=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count && count<total;i++) {
        struct window *other=hwm_tile(n->window_list[i]);
        // Windows on their way out hold no place; one placed moments ago does.
        if(!other || other==w || other->strip_close_ghost || other->strip_close_pending ||
           (!other->strip_initialized && !other->strip_placed)) continue;
        obstacles[count++]=(HWMPlaneRect){other->strip_world_x,other->strip_world_y,other->strip_width,other->strip_height};
    }
    HWMPlanePoint to;
    if(hwm_plane_nearest_free((HWMPlaneRect){*x,*y,width,height},obstacles,count,fmax(0,view->window_gap),&to)) { *x=to.x; *y=to.y; }
    free(obstacles);
}

/* Windows in the order they were last focused, most recent first. */
enum { HWM_FOCUS_HISTORY=64 };
static uint32_t hwm_focus_history[HWM_FOCUS_HISTORY];
static int hwm_focus_history_count;
static void hwm_focus_history_note(uint32_t wid)
{
    if(!wid) return;
    int at=hwm_focus_history_count<HWM_FOCUS_HISTORY ? hwm_focus_history_count : HWM_FOCUS_HISTORY-1;
    for(int i=0;i<hwm_focus_history_count;i++) if(hwm_focus_history[i]==wid) { at=i; break; }
    if(at>=hwm_focus_history_count) hwm_focus_history_count++;
    memmove(&hwm_focus_history[1],&hwm_focus_history[0],(size_t)at*sizeof(uint32_t));
    hwm_focus_history[0]=wid;
}
static int hwm_focus_history_rank(uint32_t wid)
{
    for(int i=0;i<hwm_focus_history_count;i++) if(hwm_focus_history[i]==wid) return i;
    return HWM_FOCUS_HISTORY;
}

/* "App — Title", or the application alone when the title adds nothing. */
static NSString *hwm_find_label(NSString *app,NSString *title)
{
    if(!app.length) app=@"Window";
    title=[title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(!title.length || [title isEqualToString:app]) return app;
    return [NSString stringWithFormat:@"%@ — %@",app,title];
}

/* Where a window is, seen from the current view: on screen, or the way to
 * it and roughly how far, in screens at 100%. */
static NSString *hwm_find_where(struct view *view,struct window *w,double now,double *distance)
{
    *distance=INFINITY;
    if(window_check_flag(w,WINDOW_MINIMIZE)) return @"Minimized";
    if(w->application->is_hidden) return @"Hidden";
    struct view *home=window_manager_find_managed_window(&g_window_manager,w);
    if(!home || home->layout!=VIEW_STRIP) return @"";
    if(home!=view) return @"Other display";
    CGRect bounds=hwm_bounds(view);
    double scale=hwm_plane_scale>0 ? hwm_plane_scale : 1;
    CGRect seen=CGRectMake(hwm_offset(view,now),hwm_plane_camera_y(now),bounds.size.width/scale,bounds.size.height/scale);
    CGRect r=CGRectMake(w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height);
    CGRect shared=CGRectIntersection(seen,r);
    double dx=CGRectGetMidX(r)-CGRectGetMidX(seen),dy=CGRectGetMidY(r)-CGRectGetMidY(seen);
    double screens=hypot(dx/fmax(1,bounds.size.width),dy/fmax(1,bounds.size.height));
    *distance=screens;
    if(!CGRectIsNull(shared) && shared.size.width*shared.size.height>=.15*r.size.width*r.size.height) return @"On screen";
    // y grows downward on the plane, as on screen.
    static NSString *const arrows[]={@"→",@"↘",@"↓",@"↙",@"←",@"↖",@"↑",@"↗"};
    int sector=(int)lround(atan2(dy,dx)/(M_PI/4));
    sector=((sector%8)+8)%8;
    long count=MAX(1,lround(screens));
    return [NSString stringWithFormat:@"%@ %ld screen%s",arrows[sector],count,count==1 ? "" : "s"];
}

/* Main windows the finder offers: tiles of any plane, and those minimized or
 * hidden with their application. Dialogs and panels follow their window. */
static bool hwm_find_listed(struct window *w)
{
    if(!w || !w->is_root || !w->application || w->strip_close_ghost || w->strip_close_pending || hwm_workflow_tab_hidden(w)) return false;
    struct view *home=window_manager_find_managed_window(&g_window_manager,w);
    if(home && home->layout==VIEW_STRIP) return true;
    return (window_check_flag(w,WINDOW_MINIMIZE) || w->application->is_hidden) && w->strip_initialized;
}

/* @[name,label,where] rows, most recently used first, then the nearest; the
 * focused window last, since it is already in front of the user. Titles not
 * fetched yet arrive later through -retitle:title:. *apps maps each row's
 * name to its application's, for labels made later (hwm_find_window_open). */
static NSArray *hwm_find_rows(NSDictionary **apps)
{
    NSMutableDictionary *app_of=[NSMutableDictionary dictionary];
    if(apps) *apps=app_of;
    struct view *view=hwm_view();
    double now=hwm_now();
    uint32_t focused=g_window_manager.focused_window_id;
    // The window table first: the rows below have commas a macro argument cannot hold.
    size_t capacity=g_window_manager.window.count,listed=0;
    struct window **found=calloc(capacity ? capacity : 1,sizeof(*found));
    if(!found) return @[];
    table_for(struct window *w,g_window_manager.window, { if(listed<capacity && hwm_find_listed(w)) found[listed++]=w; })
    NSMutableArray *entries=[NSMutableArray array];
    for(size_t k=0;k<listed;k++) {
        struct window *w=found[k];
        NSString *app=w->application->name ? @(w->application->name) : @"";
        NSString *name=[NSString stringWithFormat:@"goto:%u",w->id];
        app_of[name]=app;
        NSString *title=hwm_ax_title(w->id,w->ref,@"",now,^(uint32_t wid,NSString *fresh) {
            (void)wid;
            NSString *label=hwm_find_label(app,fresh);
            dispatch_async(dispatch_get_main_queue(),^{ [[TanaPalette shared] retitle:name title:label]; });
        });
        double distance=INFINITY;
        NSString *where=view ? hwm_find_where(view,w,now,&distance) : @"";
        if(w->id==focused) where=@"Focused";
        int rank=w->id==focused ? 2*HWM_FOCUS_HISTORY : hwm_focus_history_rank(w->id);
        [entries addObject:@{@"row":@[name,hwm_find_label(app,title),where],@"rank":@(rank),@"distance":@(isfinite(distance) ? distance : 1e9),@"app":app}];
    }
    free(found);
    [entries sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        NSComparisonResult order=[a[@"rank"] compare:b[@"rank"]];
        if(order!=NSOrderedSame) return order;
        order=[a[@"distance"] compare:b[@"distance"]];
        return order!=NSOrderedSame ? order : [a[@"app"] localizedCaseInsensitiveCompare:b[@"app"]];
    }];
    NSMutableArray *rows=[NSMutableArray arrayWithCapacity:entries.count];
    for(NSDictionary *entry in entries) [rows addObject:entry[@"row"]];
    return rows;
}

static void hwm_find_window_open(void)
{
    NSDictionary *apps=nil;
    NSArray *rows=[hwm_find_rows(&apps) retain];
    [apps retain];
    dispatch_async(dispatch_get_main_queue(),^{
        /* A title fetched since the rows were made: its -retitle:title: ran
         * before the palette was open and was dropped (the first opening
         * showed bare application names, two windows of one app alike).
         * Titles land in the cache before anyone is told, so every one is
         * either here or arrives after the palette is open. */
        NSMutableArray *fresh=[NSMutableArray arrayWithCapacity:rows.count];
        for(NSArray *row in rows) {
            uint32_t wid=(uint32_t)strtoul([row[0] UTF8String]+5,NULL,10);
            NSString *title=hwm_ax_title_peek(wid,NULL);
            [fresh addObject:title.length ? @[row[0],hwm_find_label(apps[row[0]] ?: @"",title),row[2]] : row];
        }
        [[TanaPalette shared] toggleWithCommands:fresh windows:YES run:^(NSString *chosen) {
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,strdup(chosen.UTF8String),HWM_NAMED_ACTION);
        }];
        TanaPalette *palette=[TanaPalette shared];
        if(palette.panel.visible && palette.windows) palette.matches=^(NSArray *matches,NSInteger selected) {
            NSMutableArray *ids=[NSMutableArray arrayWithCapacity:matches.count];
            for(NSArray *row in matches) {
                NSString *name=row[0];
                if([name hasPrefix:@"goto:"]) [ids addObject:@(strtoul(name.UTF8String+5,NULL,10))];
            }
            if(selected>0 && selected<(NSInteger)ids.count) [ids exchangeObjectAtIndex:0 withObjectAtIndex:selected];
            event_loop_post(&g_event_loop,HORIZONTAL_INPUT,[ids copy],HWM_FIND_MATCHES);
        };
        [rows release]; [apps release];
    });
}

/* Show a window at 100% wherever it is on the plane, framing its split
 * group, and give it focus. A window that is minimized, hidden, on another
 * display's plane or floating is brought forward by macOS; the plane follows
 * that focus as it does Command-Tab. */
static void hwm_go_to_window(uint32_t wid)
{
    struct window *w=window_manager_find_window(&g_window_manager,wid);
    if(!w || !w->application) { hwm_hud(@"That window has closed"); return; }
    ++hwm_find_jumps;
    struct view *view=hwm_view();
    if(view && !hwm_plane_pointer_owned() && !g_mouse_state.window &&
       window_manager_find_managed_window(&g_window_manager,w)==view && view_find_window_node(view,w->id) &&
       !w->strip_close_ghost && !hwm_workflow_tab_hidden(w) && !window_check_flag(w,WINDOW_MINIMIZE) && !w->application->is_hidden) {
        hwm_zoom_cancel_native();
        hwm_plane_selecting=false; atomic_store(&hwm_workspace_browsing,false); hwm_menu_status(); hwm_hold_focus();
        double now=hwm_now();
        hwm_focus_queue_enqueue(&hwm_nav_window,&hwm_nav_pending,&hwm_nav_automatic,w->id,false); hwm_nav_time=now;
        hwm_last_input=now; hwm_preserve_focus_window=w->id; hwm_preserve_focus_until=now+1;
        hwm_feedback_focus(NULL,w);
        CGRect bounds=hwm_bounds(view);
        HWMPlaneRect r=hwm_plane_frame_rect(view,w); // A split group fills the screen together.
        hwm_plane_transition_to(view,r.x+(r.width-bounds.size.width)*.5,r.y-fmax(0,(bounds.size.height-r.height)*.5),1,true);
        return;
    }
    if(w->application->is_hidden) {
        pid_t pid=w->application->pid;
        dispatch_async(dispatch_get_main_queue(),^{ [[NSRunningApplication runningApplicationWithProcessIdentifier:pid] unhide]; });
    }
    hwm_focus_any(w);
}

/* Tidy the live plane (plane_tidy.h): close up the empty stretches between
 * windows and uncover the ones hidden behind others, nothing else. */
static void hwm_plane_tidy_windows(struct view *view)
{
    if(!view || hwm_plane_pointer_owned() || g_mouse_state.window) return;
    size_t count=hwm_plane_split_collect(view,NULL,(HWMPlaneRect){0,0,0,0});
    if(count<2) { hwm_hud(@"Nothing to tidy"); return; }
    struct window **windows=calloc(count,sizeof(*windows));
    HWMPlaneRect *rects=calloc(count,sizeof(*rects)),*blocks=calloc(count,sizeof(*blocks));
    HWMPlanePoint *to=calloc(count,sizeof(*to));
    size_t *block_of=calloc(count,sizeof(*block_of));
    if(!windows || !rects || !blocks || !to || !block_of) { free(windows); free(rects); free(blocks); free(to); free(block_of); return; }
    memcpy(windows,hwm_plane_split_windows,count*sizeof(*windows));
    memcpy(rects,hwm_plane_split_rects,count*sizeof(*rects));
    // A split group moves as one block, so it still fills a screen after.
    size_t block_count=0;
    for(size_t i=0;i<count;i++) block_of[i]=SIZE_MAX;
    for(size_t i=0;i<count;i++) {
        if(block_of[i]!=SIZE_MAX) continue;
        HWMPlaneSplit split;
        if(hwm_plane_split_find_collected(view,count,i,&split)) {
            for(size_t m=0;m<split.count;m++) if(split.members[m]<count && block_of[split.members[m]]==SIZE_MAX) block_of[split.members[m]]=block_count;
            if(block_of[i]==SIZE_MAX) block_of[i]=block_count;
            blocks[block_count++]=split.block;
        } else {
            block_of[i]=block_count;
            blocks[block_count++]=rects[i];
        }
    }
    struct window *focus=hwm_action_window();
    size_t anchor=block_count;
    for(size_t i=0;i<count && focus;i++) if(windows[i]==focus) anchor=block_of[i];
    bool moved=false;
    if(hwm_plane_tidy(blocks,block_count,fmax(0,view->window_gap),anchor,to))
        for(size_t b=0;b<block_count && !moved;b++) moved=fabs(to[b].x-blocks[b].x)>.5 || fabs(to[b].y-blocks[b].y)>.5;
    if(moved) {
        hwm_undo_capture();
        for(size_t i=0;i<count;i++) {
            size_t b=block_of[i];
            windows[i]->strip_world_x=rects[i].x+to[b].x-blocks[b].x;
            windows[i]->strip_world_y=rects[i].y+to[b].y-blocks[b].y;
            windows[i]->strip_transform_dirty=true;
        }
        ++hwm_tidy_runs;
        hwm_layout(view,true);
        TanaConfigSnapshot *snapshot=[hwm_config copySnapshot];
        NSString *undo=TanaBindingDescription(snapshot.shortcuts[@"undo"]);
        [snapshot release];
        hwm_hud(undo.length ? [NSString stringWithFormat:@"Windows tidied · %@ to undo",undo] : @"Windows tidied");
    } else hwm_hud(@"Already tidy");
    free(windows); free(rects); free(blocks); free(to); free(block_of);
}
