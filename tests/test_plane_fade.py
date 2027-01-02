#!/usr/bin/env python3
"""Compile and exercise the actual payload fade and transaction functions with fake SLS."""
import pathlib, subprocess, tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / 'vendor/yabai/src/osax/payload.m').read_text()
def function(name):
    start = source.index(name)
    start = source.rfind('static ', 0, start)
    brace = source.index('{', start)
    depth = 1
    for end in range(brace + 1, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if not depth:
            return source[start:end + 1]
    raise ValueError(name)
struct = source[source.index('struct window_fade_context'):source.index('static id dock_spaces')]
prelude = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <math.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include "plane_transform.h"
#define unpack(v) memcpy(&v,message,sizeof(v)); message+=sizeof(v)
#define lerp(a,t,b) (((1.0-(t))*(a))+((t)*(b)))
struct table { void *value; uint32_t key; };
static void *table_find(struct table *t, uint32_t *key) { return t->key==*key?t->value:NULL; }
static void table_add(struct table *t,uint32_t *key,void *v) { assert(!t->value); t->key=*key; t->value=v; }
static void table_remove(struct table *t,uint32_t *key) { assert(t->key==*key); t->value=NULL; t->key=0; }
typedef struct { uint32_t numer,denom; } mach_timebase_info_data_t;
static void mach_timebase_info(mach_timebase_info_data_t *t) { t->numer=t->denom=1; }
static _Atomic uint64_t ticks=1;
static uint64_t mach_absolute_time(void) { return atomic_fetch_add(&ticks,1); }
static pthread_mutex_t sync_lock=PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t sync_cond=PTHREAD_COND_INITIALIZER;
static bool sleeping, release_sleep, set_block, set_entered, release_set;
static void mach_wait_until(uint64_t t) { (void)t; pthread_mutex_lock(&sync_lock); sleeping=true; pthread_cond_broadcast(&sync_cond); while(!release_sleep) pthread_cond_wait(&sync_cond,&sync_lock); pthread_mutex_unlock(&sync_lock); }
static float actual=1, txn_alpha; static int writes, commits, txn_has_alpha; static bool fail_alpha, fail_get, fail_create;
static int fake_pthread_create(pthread_t *t,const pthread_attr_t *a,void *(*fn)(void *),void *arg) { return fail_create ? 1 : pthread_create(t,a,fn,arg); }
#define pthread_create fake_pthread_create
static int SLSMainConnectionID(void) { return 1; }
static CGError SLSGetWindowAlpha(int c,uint32_t w,float *a) { (void)c;(void)w;*a=actual;return fail_get ? kCGErrorFailure : 0; }
static CGError SLSSetWindowAlpha(int c,uint32_t w,float a) { (void)c;(void)w; pthread_mutex_lock(&sync_lock); if(set_block) { set_entered=true; pthread_cond_broadcast(&sync_cond); while(!release_set) pthread_cond_wait(&sync_cond,&sync_lock); } pthread_mutex_unlock(&sync_lock); actual=a; ++writes; return 0; }
static CFTypeRef SLSTransactionCreate(int c) { (void)c; txn_has_alpha=0; return CFRetain(CFSTR("txn")); }
static CGError SLSTransactionSetWindowAlpha(CFTypeRef t,uint32_t w,float a) { (void)t;(void)w; if(fail_alpha) return kCGErrorFailure; txn_has_alpha=1; txn_alpha=a; return 0; }
static void SLSTransactionCommit(CFTypeRef t,int s) { (void)t;(void)s; if(txn_has_alpha) actual=txn_alpha; ++commits; }
static void SLSTransactionSetWindowTags(CFTypeRef t,uint32_t w,uint32_t *tags,int n,bool c) {(void)t;(void)w;(void)tags;(void)n;(void)c;}
static void SLSTransactionMoveWindowWithGroup(CFTypeRef t,uint32_t w,CGPoint p) {(void)t;(void)w;(void)p;}
static void SLSTransactionClearWindowLockedBounds(CFTypeRef t,uint32_t w) {(void)t;(void)w;}
static void SLSTransactionSetWindowTransform(CFTypeRef t,uint32_t w,int a,int b,CGAffineTransform x) {(void)t;(void)w;(void)a;(void)b;(void)x;}
static void SLSTransactionSetWindowLockedBounds(CFTypeRef t,uint32_t w,CGRect r) {(void)t;(void)w;(void)r;}
static CFTypeRef SLSWindowQueryWindows(int c,CFArrayRef a,int n) {(void)c;(void)a;(void)n;return NULL;}
static CFTypeRef SLSWindowQueryResultCopyWindows(CFTypeRef q) {(void)q;return NULL;}
static bool SLSWindowIteratorAdvance(CFTypeRef i) {(void)i;return false;}
static uint32_t SLSWindowIteratorGetWindowID(CFTypeRef i) {(void)i;return 0;}
static CGRect SLSWindowIteratorGetBounds(CFTypeRef i) {(void)i;return CGRectNull;}
'''
tests = r'''
#undef pthread_create
static void fade(uint32_t id,float alpha,float duration) { char m[12]; memcpy(m,&id,4);memcpy(m+4,&alpha,4);memcpy(m+8,&duration,4); do_window_opacity_fade(m); }
static bool immediate(uint32_t id,double alpha) { HwmPlaneTransform items[2]={{id|HWM_PLANE_TRANSFORM_ALPHA,alpha,0,1,1},{id|HWM_PLANE_TRANSFORM_NATIVE,20,30,1,1}}; unsigned char bytes[256];size_t n=0;assert(hwm_plane_transform_packet_encode(bytes,sizeof bytes,items,2,&n));return do_window_plane_transform(bytes+1,n-1); }
static void wait_flag(bool *flag) { pthread_mutex_lock(&sync_lock);while(!*flag)pthread_cond_wait(&sync_cond,&sync_lock);pthread_mutex_unlock(&sync_lock); }
static void release_worker(void) { pthread_mutex_lock(&sync_lock);release_sleep=true;pthread_cond_broadcast(&sync_cond);pthread_mutex_unlock(&sync_lock); }
static void *commit_thread(void *unused) { (void)unused; assert(immediate(1,.8));return NULL; }
static void wait_removed(void) { for(int i=0;i<10000;i++) { pthread_mutex_lock(&window_fade_lock);bool done=!window_fade_table.value;pthread_mutex_unlock(&window_fade_lock);if(done)return;usleep(100); } assert(!"worker did not exit"); }
int main(void) {
    pthread_mutex_init(&window_fade_lock,NULL);
    fade(1,.1,10); wait_flag(&sleeping); int before=writes;
    assert(immediate(1,.7)); assert(txn_has_alpha && commits==1 && fabs(actual-.7)<.001);
    release_worker(); wait_removed(); assert(writes==before && fabs(actual-.7)<.001);
    /* A worker already inside its write completes before the transaction;
       no stale write can occur after that transaction commits. */
    sleeping=release_sleep=release_set=set_entered=false; set_block=true;
    fade(1,.2,10); wait_flag(&set_entered);
    pthread_t thread; assert(!pthread_create(&thread,NULL,commit_thread,NULL));
    pthread_mutex_lock(&sync_lock);release_set=true;pthread_cond_broadcast(&sync_cond);pthread_mutex_unlock(&sync_lock);
    wait_flag(&sleeping); assert(!pthread_join(thread,NULL)); before=writes;
    release_worker();wait_removed();assert(writes==before && fabs(actual-.8)<.001);
    /* A rejected transaction alpha leaves the running fade intact. */
    sleeping=release_sleep=false;set_block=false;fail_alpha=true;
    fade(1,.4,10);wait_flag(&sleeping);assert(!immediate(1,.9));
    pthread_mutex_lock(&window_fade_lock);assert(window_fade_table.value && !((struct window_fade_context *)window_fade_table.value)->cancelled);pthread_mutex_unlock(&window_fade_lock);
    fail_alpha=false;assert(immediate(1,.6));release_worker();wait_removed();assert(fabs(actual-.6)<.001);
    /* A newer fade after cancellation owns the eventual alpha. */
    sleeping=release_sleep=false;
    fade(1,.1,10);wait_flag(&sleeping);assert(immediate(1,.6));fade(1,.3,0);
    release_worker();wait_removed();assert(fabs(actual-.3)<.001);
    /* Failed worker creation applies the requested endpoint and leaves no
       table entry; a destroyed window on initial read also retires it. */
    fail_create=true;fade(1,.45,1);fail_create=false;
    assert(!window_fade_table.value && fabs(actual-.45)<.001);
    fail_get=true;fade(1,.2,1);wait_removed();fail_get=false;
    assert(!window_fade_table.value && fabs(actual-.45)<.001);
    puts("plane fade ordering tests passed");return 0;
}
'''
program = prelude + '\n' + struct + '\n' + '\n'.join(function(n) for n in ['do_window_plane_transform(', 'do_window_opacity(', 'window_fade_thread_proc(', 'do_window_opacity_fade(']) + '\n' + tests
with tempfile.TemporaryDirectory() as td:
    path = pathlib.Path(td) / 'fade.m'
    path.write_text(program)
    binary = pathlib.Path(td) / 'fade'
    subprocess.run(['xcrun','clang','-std=gnu11','-Werror','-Wno-unused-function','-fno-objc-arc','-I',str(root/'vendor/yabai/src/misc'),str(path),'-framework','Foundation','-framework','CoreGraphics','-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True,timeout=10)
