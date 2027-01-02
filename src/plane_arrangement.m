/* ---- Saved arrangements ------------------------------------------------ */

#include "plane_arrangement.h"
#include "plane_camera_destination.h"
static NSDictionary *hwm_arrangement_pending;
static NSIndexSet *hwm_arrangement_missing;
static uint64_t hwm_arrangement_sid;
static uint32_t hwm_arrangement_display;
static struct view *hwm_arrangement_view;
static bool hwm_arrangement_undo_needed;
static HWMPlaneCamera hwm_arrangement_start;
static uint64_t hwm_arrangement_input;
static double hwm_arrangement_until;
static NSString *hwm_state_path(void);
static NSString *hwm_bundle(struct window *w);

static NSString *hwm_arrangement_directory(void)
{
    return [[hwm_state_path() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"layouts"];
}
static bool hwm_arrangement_name_ok(NSString *name)
{
    static NSCharacterSet *unsafe;
    if(!unsafe) unsafe=[[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_"] invertedSet] retain];
    return name.length && name.length<=40 && [name rangeOfCharacterFromSet:unsafe].location==NSNotFound && ![name hasPrefix:@" "] && ![name hasSuffix:@" "];
}
static NSArray *hwm_arrangement_names(void)
{
    NSMutableArray *names=[NSMutableArray array];
    for(NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:hwm_arrangement_directory() error:NULL])
        if([file.pathExtension isEqual:@"json"] && hwm_arrangement_name_ok(file.stringByDeletingPathExtension)) [names addObject:file.stringByDeletingPathExtension];
    return [names sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
}
/* Which applications sit where, and how wide: no window ids and no titles, so
 * an arrangement outlives the windows it was taken from. */
static bool hwm_arrangement_save(NSString *name)
{
    struct view *view=hwm_view();
    if(!view || !hwm_arrangement_name_ok(name)) return false;
    double viewport=hwm_bounds(view).size.width;
    NSMutableArray *strips=[NSMutableArray array];
    for(int shelf=0;shelf<=hwm_shelf_last(view);shelf++) {
        NSMutableArray *columns=[NSMutableArray array]; uint64_t last=0; NSMutableArray *rows=nil;
        for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
            struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
            NSString *bundle=w && !w->strip_close_ghost && hwm_shelf_of(w)==shelf ? hwm_bundle(w) : nil;
            if(!bundle.length) continue;
            uint64_t column=hwm_column_of(w);
            if(!rows || column!=last) {
                rows=[NSMutableArray array]; last=column;
                [columns addObject:@{@"width":@(w->strip_full_width ? 1 : fmax(.05,fmin(1,w->strip_width/viewport))),
                                     @"tabbed":hwm_workflow_tab(hwm_workflow_column(w)) ? @YES : @NO,@"windows":rows}];
            }
            [rows addObject:@{@"app":bundle,@"weight":@(w->strip_weight>0 ? w->strip_weight : 1),
                              @"x":@(w->strip_world_x),@"y":@(w->strip_world_y),
                              @"width":@(w->strip_width),@"height":@(w->strip_height)}];
        }
        [strips addObject:@{@"columns":columns}];
    }
    HWMPlaneCamera camera=hwm_camera_destination(view);
    NSDictionary *spec=@{@"version":@2,@"strips":strips,
                         @"camera":@{@"x":@(camera.x),@"y":@(camera.y),@"scale":@(camera.scale)}};
    if(!hwm_arrangement_valid(spec)) return false;
    NSData *data=[NSJSONSerialization dataWithJSONObject:spec options:NSJSONWritingPrettyPrinted error:NULL];
    NSString *directory=hwm_arrangement_directory(), *path=[[directory stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"json"];
    return data && tana_atomic_replace(path,data,NULL);
}
/* Put the windows that are open into the saved places, by application. What
 * the arrangement does not mention keeps its order after what it does. Returns
 * the applications that had no window to give. */
static NSArray *hwm_arrangement_apply(NSDictionary *spec,struct window *arrival)
{
    bool retry=arrival!=NULL;
    struct view *view=hwm_view();
    NSArray *strips=[spec[@"strips"] isKindOfClass:[NSArray class]] ? spec[@"strips"] : nil;
    if(!view || !strips) return nil;
    size_t capacity=0, count=0, placed=0;
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) capacity+=n->window_count;
    struct window **tiles=calloc(capacity ? capacity : 1,sizeof(*tiles)); uint32_t *order=calloc(capacity ? capacity : 1,sizeof(*order));
    bool *used=calloc(capacity ? capacity : 1,sizeof(*used));
    NSMutableArray *bundles=[NSMutableArray array], *missing=[NSMutableArray array];
    NSMutableIndexSet *remaining=[NSMutableIndexSet indexSet]; NSUInteger row_index=0;
    bool plane=[spec[@"version"] intValue]==2;
    bool first_match=hwm_arrangement_undo_needed;
    if(!tiles || !order || !used) { free(tiles); free(order); free(used); return nil; }
    for(struct window_node *n=window_node_find_first_leaf(view->root);n;n=window_node_find_next_leaf(n)) for(int i=0;i<n->window_count;i++) {
        struct window *w=window_manager_find_window(&g_window_manager,n->window_list[i]);
        if(!w || w->strip_close_ghost || (retry && w!=arrival)) continue;
        tiles[count++]=w; [bundles addObject:hwm_bundle(w) ?: @""];
    }
    double viewport=hwm_bounds(view).size.width, now=hwm_now();
    for(NSUInteger shelf=0;shelf<strips.count && shelf<HWM_SHELVES;shelf++) {
        NSArray *columns=[strips[shelf] isKindOfClass:[NSDictionary class]] ? strips[shelf][@"columns"] : nil;
        if(![columns isKindOfClass:[NSArray class]]) continue;
        for(NSDictionary *column in columns) {
            if(![column isKindOfClass:[NSDictionary class]] || ![column[@"windows"] isKindOfClass:[NSArray class]]) continue;
            double fraction=[column[@"width"] isKindOfClass:[NSNumber class]] ? [column[@"width"] doubleValue] : .5;
            struct window *first=NULL; bool protected_tab=false;
            for(NSDictionary *row in column[@"windows"]) {
                NSString *app=row[@"app"];
                NSUInteger index=row_index++;
                if(retry && ![hwm_arrangement_missing containsIndex:index]) continue;
                // A window already on that strip is preferred to one fetched from another.
                size_t pick=count;
                for(int pass=0;pass<2 && pick==count;pass++) for(size_t i=0;i<count;i++)
                    if(!used[i] && [bundles[i] isEqual:app] && (pass || hwm_shelf_of(tiles[i])==(int)shelf)) { pick=i; break; }
                if(pick==count) { [missing addObject:app]; [remaining addIndex:index]; continue; }
                struct window *w=tiles[pick]; used[pick]=true; order[placed++]=w->id;
                if(hwm_arrangement_undo_needed) { hwm_undo_capture(); hwm_arrangement_undo_needed=false; }
                bool in_tab=hwm_workflow_tab(hwm_workflow_column(w))!=NULL;
                if(!first) { first=w; protected_tab=in_tab; }
                hwm_reconnect_forget(w->id);
                hwm_shelf_assign(view,w,(int)shelf,now);
                /* Do not detach or expand an existing tab: it may contain an
                 * unmatched window whose visible state must be preserved. */
                if(!in_tab && !protected_tab) w->strip_column=first->id;
                if(in_tab) protected_tab=true;
                w->strip_full_width=false;
                w->strip_width=fmax(160,fmin(1,fmax(.05,isfinite(fraction) ? fraction : .5))*viewport);
                double weight=[row[@"weight"] isKindOfClass:[NSNumber class]] ? [row[@"weight"] doubleValue] : 1;
                w->strip_weight=isfinite(weight) && weight>0 ? weight : 1;
                if(plane) {
                    w->strip_placed=true;
                    w->strip_world_x=[row[@"x"] doubleValue]; w->strip_world_y=[row[@"y"] doubleValue];
                    w->strip_width=[row[@"width"] doubleValue]; w->strip_height=[row[@"height"] doubleValue];
                }
            }
            if(first && !protected_tab && [column[@"tabbed"] isKindOfClass:[NSNumber class]] && [column[@"tabbed"] boolValue]) hwm_workflow_set_tab(first->id,hwm_workflow_identity(first));
        }
    }
    size_t matched=placed;
    for(size_t i=0;i<count;i++) if(!used[i]) order[placed++]=tiles[i]->id;
    [hwm_arrangement_missing release]; hwm_arrangement_missing=[remaining copy];
    struct window_node *slot=window_node_find_first_leaf(view->root);
    for(size_t i=0;matched && !plane && !retry && i<placed && slot;i++) {
        struct window_node *found=view_find_window_node(view,order[i]);
        if(!found) continue;
        if(found!=slot) window_node_swap_window_list(found,slot);
        slot=window_node_find_next_leaf(slot);
    }
    free(tiles); free(order); free(used);
    if(!matched) return missing;
    // With no initial matches the first app might open far outside the
    // current viewport. Reveal the requested layout once, unless a newer
    // keyboard, mouse or camera action has taken ownership in the meantime.
    HWMPlaneCamera current=hwm_camera_destination(view);
    bool reveal=plane && first_match && !hwm_plane_pointer_owned() &&
                hwm_arrangement_input==atomic_load(&hwm_close_input) &&
                current.x==hwm_arrangement_start.x && current.y==hwm_arrangement_start.y &&
                current.scale==hwm_arrangement_start.scale;
    hwm_layout(view,true);
    if(!retry || reveal) {
        if(plane) { NSDictionary *camera=spec[@"camera"];
            hwm_plane_transition_to(view,[camera[@"x"] doubleValue],[camera[@"y"] doubleValue],[camera[@"scale"] doubleValue],true);
        } else {
            hwm_scroll(view,0,true);
            for(int shelf=0;shelf<HWM_SHELVES;shelf++) if(shelf!=hwm_shelf) hwm_shelf_offsets[shelf]=0;
        }
    }
    hwm_state_pending=true;
    return missing;
}
static bool hwm_arrangement_load(NSString *name)
{
    if(!hwm_arrangement_name_ok(name)) return false;
    NSData *data=[NSData dataWithContentsOfFile:[[hwm_arrangement_directory() stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"json"]];
    id spec=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    struct view *view=hwm_view();
    if(!view || !hwm_arrangement_valid(spec)) return false;
    if(hwm_plane_pointer_owned()) return false;
    hwm_arrangement_undo_needed=true;
    hwm_arrangement_input=atomic_load(&hwm_close_input);
    hwm_arrangement_start=hwm_camera_destination(view);
    NSArray *missing=hwm_arrangement_apply(spec,NULL);
    if(!missing) return false;
    [hwm_arrangement_pending release]; hwm_arrangement_pending=nil;
    NSMutableSet *started=[NSMutableSet set];
    for(NSString *app in missing) {
        // One launch per application; a second window of it is the application's to open.
        if([started containsObject:app] || !hwm_bundle_safe(app)) continue;
        [started addObject:app];
        if(![NSRunningApplication runningApplicationsWithBundleIdentifier:app].count) hwm_spawn([NSString stringWithFormat:@"open -b '%@'",app]);
    }
    if(missing.count) { hwm_arrangement_pending=[spec retain]; hwm_arrangement_until=hwm_now()+30;
        hwm_arrangement_view=view; hwm_arrangement_sid=view->sid; hwm_arrangement_display=atomic_load(&hwm_live_display); }
    hwm_hud(missing.count ? [NSString stringWithFormat:@"Layout “%@” — waiting for %lu window%@",name,(unsigned long)missing.count,missing.count==1 ? @"" : @"s"]
                          : [NSString stringWithFormat:@"Layout “%@”",name]);
    return true;
}
/* A later Undo or Redo leaves its restored layout in charge, including
 * windows which have not arrived yet. Do not cancel another plane's load. */
static void hwm_arrangement_cancel(struct view *view)
{
    if(!hwm_arrangement_pending || !view || view!=hwm_arrangement_view || view->sid!=hwm_arrangement_sid) return;
    [hwm_arrangement_pending release]; hwm_arrangement_pending=nil;
    [hwm_arrangement_missing release]; hwm_arrangement_missing=nil;
}

/* A window opened while an arrangement still has empty places. */
static void hwm_arrangement_window_opened(struct view *home,struct window *arrival)
{
    if(!hwm_arrangement_pending) return;
    struct view *view=hwm_view();
    if(hwm_now()>hwm_arrangement_until || view!=hwm_arrangement_view || !view || view->sid!=hwm_arrangement_sid || atomic_load(&hwm_live_display)!=hwm_arrangement_display) {
        [hwm_arrangement_pending release]; hwm_arrangement_pending=nil; return;
    }
    if(!arrival || home!=view) return;
    NSArray *missing=hwm_arrangement_apply(hwm_arrangement_pending,arrival);
    if(missing && !missing.count) hwm_arrangement_cancel(view);
}
