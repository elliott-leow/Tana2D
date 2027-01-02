#ifndef TANA_DAEMON_RESPONSE_H
#define TANA_DAEMON_RESPONSE_H

#include <dispatch/dispatch.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include "misc/macros.h"

/* Serialize on the model thread, where the windows are owned. Usually a
 * single nonblocking send completes the reply. Only a reader that falls
 * behind needs a worker, which owns just the bytes and the descriptor. */
enum { DAEMON_MAX_PENDING_REPLIES = 8 };
static unsigned daemon_pending_replies;

static void daemon_response_send(int fd, char *bytes, size_t length)
{
    // Do not start a large reply we cannot finish. A short error remains
    // readable even when every slow-client slot is in use.
    if (length > 1024 && __atomic_load_n(&daemon_pending_replies, __ATOMIC_RELAXED) >= DAEMON_MAX_PENDING_REPLIES) {
        static const char busy[] = FAILURE_MESSAGE "too many pending replies, retry this query\n";
        (void)send(fd, busy, sizeof(busy)-1, MSG_DONTWAIT);
        close(fd);
        free(bytes);
        return;
    }
    ssize_t sent = length ? send(fd, bytes, length, MSG_DONTWAIT) : 0;
    if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) sent = 0;
    if (sent >= 0 && (size_t)sent < length &&
        __atomic_load_n(&daemon_pending_replies, __ATOMIC_RELAXED) < DAEMON_MAX_PENDING_REPLIES) {
        // The single model thread is the only producer. Slow readers cannot
        // retain an unbounded number of sockets or occupy the worker pool.
        __atomic_fetch_add(&daemon_pending_replies, 1, __ATOMIC_RELAXED);
        uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 2000000000ull;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            struct pollfd descriptor = { fd, POLLOUT, 0 };
            size_t at = (size_t)sent;
            while (at < length) {
                uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
                if (now >= deadline) break;
                int ms = (int)((deadline - now + 999999) / 1000000);
                int ready = poll(&descriptor, 1, ms);
                if (ready < 0 && errno == EINTR) continue;
                if (ready <= 0 || !(descriptor.revents & POLLOUT)) break;
                ssize_t n = send(fd, bytes + at, length - at, MSG_DONTWAIT);
                if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
                if (n <= 0) break;
                at += (size_t)n;
            }
            close(fd);
            free(bytes);
            __atomic_fetch_sub(&daemon_pending_replies, 1, __ATOMIC_RELAXED);
        });
        return;
    }
    close(fd);
    free(bytes);
}

/* A subscription duplicates its descriptor and flushes a greeting before
 * publishing any events. All other commands have a single finite reply. */
static void daemon_respond(int fd, char *message, void (*handle)(FILE *, char *))
{
    if (!strcmp(message, "strip") && !strcmp(message + sizeof("strip"), "subscribe")) {
        FILE *stream = fdopen(fd, "w");
        if (stream) { handle(stream, message); fclose(stream); }
        else close(fd);
        return;
    }
    char *bytes = NULL;
    size_t length = 0;
    FILE *buffer = open_memstream(&bytes, &length);
    if (!buffer) { close(fd); return; }
    handle(buffer, message);
    int failed = ferror(buffer);
    if (fclose(buffer) || failed) { free(bytes); close(fd); return; }
    daemon_response_send(fd, bytes, length);
}
#endif
