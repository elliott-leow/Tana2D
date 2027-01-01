#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <string.h>
#include "../src/tana_manager_lock.h"

/* A separate process can see the parent's POSIX lock. Only use private
 * temporary files. Never touch the real manager's lock or its socket. */
static void *probe(void *context)
{
    for(int i=0;i<1000;i++) assert(!tana_manager_owner(context));
    return NULL;
}
static void verify_parent(const char *path)
{
    pid_t parent=getpid();
    pid_t pid=fork();
    assert(pid>=0);
    if(!pid) {
        if(tana_manager_owner(path)!=parent) _exit(4);
        if(tana_manager_acquire(path)>=0) _exit(5);
        int fd=open(path,O_RDONLY);
        if(fd<0) _exit(2);
        struct flock lock={.l_type=F_WRLCK,.l_whence=SEEK_SET,.l_start=0,.l_len=0};
        if(fcntl(fd,F_GETLK,&lock)) _exit(3);
        _exit(lock.l_type==F_WRLCK && lock.l_pid==parent ? 0 : 1);
    }
    int status;
    assert(waitpid(pid,&status,0)==pid && WIFEXITED(status));
    if(WEXITSTATUS(status)) fprintf(stderr,"Lost lock, child status %d. Fixture %s\n",WEXITSTATUS(status),path);
    assert(!WEXITSTATUS(status));
}
int main(void)
{
    char dir[]="/tmp/tana-lock.XXXXXX";
    assert(mkdtemp(dir));
    char path[256];
    snprintf(path,sizeof path,"%s/test.lock",dir);
    assert(!tana_manager_owner(path) && access(path,F_OK)!=0);
    assert(symlink("missing",path)==0 && tana_manager_acquire(path)<0);
    assert(unlink(path)==0);
    pthread_t readers[4];
    for(int i=0;i<4;i++) assert(!pthread_create(&readers[i],NULL,probe,path));
    int fd=tana_manager_acquire(path);
    for(int i=0;i<4;i++) assert(!pthread_join(readers[i],NULL));
    assert(fd>=0 && (fcntl(fd,F_GETFD)&FD_CLOEXEC));
    verify_parent(path);
    assert(tana_manager_acquire(path)<0 && errno==EALREADY);
    for(int i=0;i<5;i++) assert(!tana_manager_owner(path));
    verify_parent(path);
    close(fd); unlink(path); rmdir(dir);
    puts("The setup probe keeps the running manager's lock.");
}
