#import <Cocoa/Cocoa.h>
#include <assert.h>
static CGRect observed;
static CGError status;
enum { g_connection=5 };
static CGError SLSGetWindowBounds(int cid,uint32_t wid,CGRect *frame)
{
    assert(cid==5 && wid==7);
    if(status==kCGErrorSuccess)*frame=observed;
    return status;
}
static int test_name(pid_t pid,void *p,uint32_t cap)
{
    assert(pid>0 && cap>8); if(pid==8) return 0;
    return snprintf(p,cap,"Example");
}
#define proc_name test_name
static char *ts_string_escape(char *s) { return !strcmp(s,"a\nb") ? "a\\nb" : NULL; }
static char *ts_cfstring_copy(CFStringRef s) { return CFEqual(s,CFSTR("Valid")) ? "Valid" : NULL; }
#include "../vendor/yabai/src/window_readback.h"
int main(void)
{
    @autoreleasepool {
        CGRect cached=CGRectMake(-20,-180,1200,800);
        observed=CGRectMake(-25,14,680,650);
        assert(CGRectEqualToRect(window_query_frame(7,cached),observed));
        status=kCGErrorFailure;
        assert(CGRectEqualToRect(window_query_frame(7,cached),cached));
        assert(CGRectEqualToRect(window_query_frame(7,CGRectNull),CGRectZero));
        status=kCGErrorSuccess;
        CGRect invalid[]={CGRectNull, CGRectInfinite,CGRectMake(NAN,5,6,1),CGRectMake(-20,0,0,125),CGRectMake(5,10,40,INFINITY)};
        for(unsigned i=0;i<sizeof(invalid)/sizeof(*invalid);++i) {
            observed=invalid[i];
            assert(CGRectEqualToRect(window_query_frame(7,cached),cached));
            assert(CGRectEqualToRect(window_query_frame(7,observed),CGRectZero));
        }
        char name[32];
        assert(!strcmp(window_query_name(7,name,sizeof name),"Example"));
        assert(!*window_query_name(8,name,sizeof name));
        assert(!*window_query_name(0,name,sizeof name));
        assert(!*window_string_ts(NULL) && !*window_string_ts(kCFBooleanTrue));
        assert(!*window_string_ts(CFSTR("conversion failed")));
        assert(!strcmp("Valid",window_string_ts(CFSTR("Valid"))));
        assert(!strcmp("a\\nb",window_query_text("a\nb")));
        assert(!*window_query_text(NULL) && !strcmp("Unchanged",window_query_text("Unchanged")));
        puts("Window readback handles disappearing windows and invalid properties.");
    }
}
