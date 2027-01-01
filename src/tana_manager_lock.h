#pragma once
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>

/* POSIX record locks are process-wide. Closing ANY descriptor for the same
 * file releases our lock. Serialize startup with in-flight setup probes, and
 * after acquisition never open a second descriptor from this process. The
 * message loop owns the original fd and any replacement after /tmp cleanup. */
static pthread_mutex_t tana_manager_mutex=PTHREAD_MUTEX_INITIALIZER;
static pid_t tana_manager_pid;

static inline pid_t tana_manager_owner(const char *path)
{
    pid_t owner=0;
    pthread_mutex_lock(&tana_manager_mutex);
    if(tana_manager_pid!=getpid()) {
        int fd=open(path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
        if(fd>=0) {
            struct flock lock={.l_type=F_WRLCK,.l_whence=SEEK_SET};
            if(fcntl(fd,F_GETLK,&lock)==0 && lock.l_type!=F_UNLCK) owner=lock.l_pid;
            close(fd);
        }
    }
    pthread_mutex_unlock(&tana_manager_mutex);
    return owner;
}

static inline int tana_manager_acquire(const char *path)
{
    pthread_mutex_lock(&tana_manager_mutex);
    int fd=-1,problem=EALREADY;
    if(tana_manager_pid!=getpid()) {
        fd=open(path,O_CREAT|O_WRONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK,0600);
        if(fd>=0) {
            struct stat info;
            struct flock lock={.l_type=F_WRLCK,.l_whence=SEEK_SET};
            if(fstat(fd,&info)!=0) problem=errno;
            else if(!S_ISREG(info.st_mode) || info.st_uid!=getuid()) problem=EINVAL;
            else if(fcntl(fd,F_SETLK,&lock)<0) problem=errno;
            else { tana_manager_pid=getpid(); problem=0; }
            if(problem) { close(fd); fd=-1; }
        } else problem=errno;
    }
    pthread_mutex_unlock(&tana_manager_mutex);
    if(problem) errno=problem;
    return fd;
}
