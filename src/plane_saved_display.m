/* A disconnected plane still owns its saved camera. Keep the window's
 * original place only while its temporary placement remains untouched.
 * The state file already requires a matching boot, window ID and PID. */
static struct hwm_reconnect_display *hwm_saved_display(NSString *name)
{
    if(![name isKindOfClass:NSString.class] || !name.length || name.length>=sizeof(hwm_reconnect[0].uuid)) return NULL;
    const char *uuid=name.UTF8String;
    if(!uuid || !*uuid || strlen(uuid)>=sizeof(hwm_reconnect[0].uuid) ||
       strlen(uuid)!=[name lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return NULL;
    struct hwm_reconnect_display *empty=NULL;
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        struct hwm_reconnect_display *s=&hwm_reconnect[i];
        if(!strcasecmp(s->uuid,uuid)) return s;
        if(!s->uuid[0] && !empty) empty=s;
    }
    if(empty) {
        strlcpy(empty->uuid,uuid,sizeof(empty->uuid));
        empty->camera_restored=true; // A connected display already has its own camera.
    }
    return empty;
}

static void hwm_saved_camera(NSString *name,uint64_t space,HWMPlaneCamera camera)
{
    struct hwm_reconnect_display *s=hwm_saved_display(name);
    if(!s) return;
    s->camera_restored=false;
    s->plane=(HWMDisplayPlane){.space=space,.kept=true,.camera=camera,.fit=camera.scale<1,.workspace=camera.scale<1};
}

static void hwm_saved_cameras_append(NSMutableArray *planes)
{
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        struct hwm_reconnect_display *s=&hwm_reconnect[i];
        if(!s->uuid[0] || !s->plane.kept) continue;
        NSString *uuid=[NSString stringWithUTF8String:s->uuid];
        if(!uuid || hwm_planes_for_display_uuid(uuid)>=0) continue;
        HWMPlaneCamera c=s->plane.camera;
        [planes addObject:@{@"display":uuid,@"space":@(s->plane.space),@"x":@(c.x),@"y":@(c.y),@"scale":@(c.scale)}];
    }
}

static NSDictionary *hwm_saved_window_home(struct window *w,struct view *v,NSDictionary *entry)
{
    if(!v || !w || !w->application || !v->sid) return entry;
    for(int i=0;i<HWM_DISPLAY_PLANES;i++) {
        struct hwm_reconnect_display *s=&hwm_reconnect[i];
        for(int j=0;j<s->count;j++) {
            struct hwm_reconnect_window *r=&s->windows[j];
            if(!r->armed || r->id!=w->id || !hwm_display_reconnect_window_unchanged(
                (HWMReconnectWindowState){(uintptr_t)r->identity,r->pid,r->fallback_space,r->fallback_x,r->fallback_y,r->fallback_width,r->fallback_height},
                (HWMReconnectWindowState){(uintptr_t)w,w->application->pid,v->sid,w->strip_world_x,w->strip_world_y,w->strip_width,w->strip_height})) continue;
            NSMutableDictionary *original=[[entry mutableCopy] autorelease];
            original[@"display"]=[NSString stringWithUTF8String:s->uuid];
            original[@"x"]=@(r->x); original[@"y"]=@(r->y);
            original[@"width"]=@(r->width); original[@"height"]=@(r->height);
            return original;
        }
    }
    return entry;
}

/* Joining a managed tree can itself run the placement callback. Do not
 * untile a leaf during that traversal. The idle reconnect path performs
 * the transfer, checking identity and intervening user edits again. */
static void hwm_saved_transfer(struct window *w,struct view *v,NSString *name,
                               HWMPlaneRect original,bool connected)
{
    if(!w || !w->application || !v || !v->sid || !hwm_plane_rect_valid(original)) return;
    struct hwm_reconnect_display *s=hwm_saved_display(name);
    if(!s) return;
    int at=0;
    while(at<s->count && s->windows[at].id && s->windows[at].id!=w->id) ++at;
    if(at==HWM_RECONNECT_WINDOWS) return;
    if(at==s->count) ++s->count;
    s->windows[at]=(struct hwm_reconnect_window){
        .id=w->id,.identity=w,.pid=w->application->pid,.armed=true,
        .x=original.x,.y=original.y,.width=original.width,.height=original.height,
        .column=w->strip_column,.shelf=w->strip_shelf,.full_width=w->strip_full_width,
        .fallback_space=v->sid,.fallback_x=w->strip_world_x,.fallback_y=w->strip_world_y,
        .fallback_width=w->strip_width,.fallback_height=w->strip_height };
    if(connected) hwm_reconnect_retry_due=hwm_now();
}

/* Coordinates for a missing display are meaningless on the temporary
 * plane. Preserve a visible native origin, otherwise center at the current
 * camera. A window wider than the screen keeps its title bar accessible. */
static HWMPlanePoint hwm_saved_fallback(HWMPlaneCamera camera,CGRect bounds,CGRect frame,double width,double height)
{
    double scale=camera.scale>0 ? camera.scale : 1;
    double dx=fmax(0,bounds.size.width/scale-width),dy=fmax(0,bounds.size.height/scale-height);
    bool visible=!CGRectIsNull(frame) && CGRectIntersectsRect(frame,bounds);
    double x=visible ? (frame.origin.x-bounds.origin.x)/scale : dx*.5;
    double y=visible ? (frame.origin.y-bounds.origin.y)/scale : dy*.5;
    return (HWMPlanePoint){camera.x+fmax(0,fmin(dx,x)),camera.y+fmax(0,fmin(dy,y))};
}
