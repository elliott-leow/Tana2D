#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <stdatomic.h>
#include "../src/tana_config.m"

static NSString *path;
static NSString *hwm_state_path(void) { return path; }
static int writes,warnings;
static dispatch_semaphore_t entered,resume;
static BOOL test_replace(NSString *file,NSData *data,NSError **error)
{
    assert(!NSThread.isMainThread);
    if(++writes==1) {
        dispatch_semaphore_signal(entered);
        assert(!dispatch_semaphore_wait(resume,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)));
    }
    return tana_atomic_replace(file,data,error);
}
#define tana_atomic_replace test_replace
#define warn(...) (++warnings)
#include "../src/plane_state_writer.m"
#undef warn
#undef tana_atomic_replace

static int saved_revision(void)
{
    NSData *data=[NSData dataWithContentsOfFile:path];
    return [[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL][@"revision"] intValue];
}
int main(void) { @autoreleasepool {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    path=[dir stringByAppendingPathComponent:@"layout.json"];
    entered=dispatch_semaphore_create(0);
    resume=dispatch_semaphore_create(0);
    hwm_save_submit(@{@"revision":@1},false);
    assert(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)));
    // A slow write cannot block the model or build an unbounded backlog.
    for(int i=2;i<=1000;i++) @autoreleasepool {
        hwm_save_submit(@{@"revision":@(i)},false);
    }
    dispatch_semaphore_signal(resume);
    hwm_save_submit(nil,true);
    assert(saved_revision()==1000 && writes==2 && !warnings && !atomic_load(&hwm_save_failed));
    struct stat st;
    assert(!stat(path.fileSystemRepresentation,&st) && (st.st_mode&0777)==0600);

    // Reject invalid JSON without replacing the last good layout. A burst of
    // failures is reported once, and a successful quit flush clears the error.
    hwm_save_submit(@{@"revision":@(NAN)},true);
    hwm_save_submit(@{@"revision":@(INFINITY)},true);
    assert(saved_revision()==1000 && writes==2 && warnings==1 && atomic_load(&hwm_save_failed));
    hwm_save_submit(@{@"revision":@1001},true);
    assert(saved_revision()==1001 && writes==3 && !atomic_load(&hwm_save_failed));
    NSString *goodPath=path;
    path=[path stringByAppendingPathComponent:@"unwritable.json"];
    hwm_save_submit(@{@"revision":@1002},true);
    assert(warnings==2 && atomic_load(&hwm_save_failed));
    path=goodPath;
    assert(saved_revision()==1001);
    // Layout files are generated. Renaming over a link must leave its target alone.
    NSString *other=[dir stringByAppendingPathComponent:@"other.json"];
    assert(!rename(path.fileSystemRepresentation,other.fileSystemRepresentation));
    assert(!symlink(other.fileSystemRepresentation,path.fileSystemRepresentation));
    hwm_save_submit(@{@"revision":@1003},true);
    assert(saved_revision()==1003 && !atomic_load(&hwm_save_failed));
    path=other;
    assert(saved_revision()==1001);
    assert([NSFileManager.defaultManager removeItemAtPath:dir error:NULL]);
    dispatch_release(entered); dispatch_release(resume);
    puts("Layout writer stall, coalescing, flush and failure recovery passed");
}}
