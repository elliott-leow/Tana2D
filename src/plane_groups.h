#ifndef HWM_PLANE_GROUPS_H
#define HWM_PLANE_GROUPS_H
static NSArray *hwm_group_export(void);
static void hwm_group_restore(NSArray *entries);
static void hwm_group_forget(uint32_t id);
static bool hwm_group_action(struct view *view,const char *name);
static bool hwm_group_toggle_window(struct view *view,uint32_t id);
static bool hwm_group_tile_selected(void);
static bool hwm_group_any_marked(void);
static bool hwm_group_is_marked(uint32_t id);
static bool hwm_group_drag_active(void);
static void hwm_group_drag_finish(struct view *view,struct window *window,bool cancelled);
static void hwm_group_resize_begin(struct view *view,struct window *window,unsigned edge);
static CGRect hwm_group_resize_limit(CGRect target);
static void hwm_group_resize_finish(struct view *view,struct window *window);
static void hwm_group_drag_begin(struct view *view,struct window *window);
static void hwm_group_drag_move(struct view *view,struct window *window,CGPoint world);
#endif
