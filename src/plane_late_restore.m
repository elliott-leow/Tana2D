/* Some applications enumerate their existing windows seconds after startup.
 * Keep their verified, same-boot tiles out of normal new-window placement.
 * All access is serialized on the model thread. */
static NSMutableDictionary *hwm_late_tiles;
static double hwm_late_deadline;

static void hwm_late_reset(double now)
{
    [hwm_late_tiles release];
    hwm_late_tiles=[NSMutableDictionary new];
    hwm_late_deadline=now+60;
}

static void hwm_late_remember(NSDictionary *entry,pid_t owner)
{
    if(owner<=0 || ![entry[@"pid"] isEqual:@(owner)] || ![entry[@"id"] isKindOfClass:NSNumber.class] ||
       ![entry[@"floating"] isEqual:@NO]) return;
    for(NSString *field in @[@"x",@"y",@"width",@"height"])
        if(![entry[field] isKindOfClass:NSNumber.class] || !isfinite([entry[field] doubleValue])) return;
    double width=[entry[@"width"] doubleValue],height=[entry[@"height"] doubleValue];
    if(width<160 || width>20000 || height<100 || height>20000) return;
    hwm_late_tiles[entry[@"id"]]=entry;
}

static NSDictionary *hwm_late_take(uint32_t wid,pid_t owner,double now)
{
    NSDictionary *entry=hwm_late_tiles[@(wid)];
    if(!entry) return nil;
    [[entry retain] autorelease];
    [hwm_late_tiles removeObjectForKey:@(wid)];
    return now<=hwm_late_deadline && [entry[@"pid"] isEqual:@(owner)] ? entry : nil;
}
