#ifndef DAEMON_REQUEST_H
#define DAEMON_REQUEST_H

#include <errno.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>

enum { DAEMON_MAX_REQUEST_SIZE = 65536 };

/* A single nonblocking, length-prefixed request. The caller owns fd and data. */
struct daemon_request {
    int fd;
    int length;
    size_t header_read;
    size_t body_read;
    char *data;
    unsigned long long deadline_ns;
};

/* With no clients the listener sleeps for the normal socket upkeep interval. */
static inline int daemon_request_timeout(const struct daemon_request *request, uint64_t now, int current_ms)
{
    if (request->fd == -1) return current_ms;
    if (request->deadline_ns <= now) return 0;
    uint64_t ms = (request->deadline_ns - now + 999999) / 1000000;
    return ms < (uint64_t)current_ms ? (int)ms : current_ms;
}

/* Return 1 when complete, 0 when more data is needed, -1 on failure. */
static int daemon_request_read(struct daemon_request *request)
{
    if (request->header_read < sizeof(request->length)) {
        ssize_t n = read(request->fd, (char *)&request->length + request->header_read,
                         sizeof(request->length) - request->header_read);
        if (n == 0) return -1;
        if (n < 0) return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? 0 : -1;
        request->header_read += (size_t)n;
        if (request->header_read < sizeof(request->length)) return 0;
        if (request->length < 2 || request->length > DAEMON_MAX_REQUEST_SIZE) return -1;
        request->data = malloc((size_t)request->length);
        if (!request->data) return -1;
    }
    ssize_t n = read(request->fd, request->data + request->body_read,
                     (size_t)request->length - request->body_read);
    if (n == 0) return -1;
    if (n < 0) return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? 0 : -1;
    request->body_read += (size_t)n;
    if (request->body_read < (size_t)request->length) return 0;
    return request->data[request->length-1] == 0 && request->data[request->length-2] == 0 ? 1 : -1;
}
#endif
