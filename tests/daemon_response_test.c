#include <assert.h>
#include <fcntl.h>
#include "../vendor/yabai/src/daemon_response.h"

static int stream = -1;
static void reply(FILE *out, char *message)
{
    if (!strcmp(message, "large")) {
        char block[1024];
        for (unsigned i=0; i<512; ++i) {
            memset(block, 'A'+i%26, sizeof(block));
            assert(fwrite(block, 1, sizeof(block), out) == sizeof(block));
        }
    } else if (!strcmp(message, "strip")) {
        assert((stream = dup(fileno(out))) >= 0);
        fputs("hello\n", out);
        fflush(out);
        assert(write(stream, "layout\n", 7) == 7);
    } else if (!strcmp(message, "normal")) {
        fputs("ok\n", out);
    }
}

static void connection(int sockets[2])
{
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, sockets));
    int bytes = 4096, on = 1;
    assert(!setsockopt(sockets[0], SOL_SOCKET, SO_SNDBUF, &bytes, sizeof(bytes)));
    assert(!setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on)));
    assert(!fcntl(sockets[0], F_SETFL, fcntl(sockets[0], F_GETFL) | O_NONBLOCK));
}

static void check_reply(int fd, const char *expected)
{
    char buf[256];
    size_t at = 0;
    ssize_t n;
    while ((n = read(fd, buf + at, sizeof(buf) - at)) > 0) at += (size_t)n;
    assert(n == 0 && at == strlen(expected) && !memcmp(buf, expected, at));
    close(fd);
}

static void wait_empty(void)
{
    for (int i = 0; i < 500 && __atomic_load_n(&daemon_pending_replies, __ATOMIC_RELAXED); ++i)
        usleep(1000);
    assert(!__atomic_load_n(&daemon_pending_replies, __ATOMIC_RELAXED));
}

int main(void)
{
    alarm(10);
    int paused[2], normal[2];
    connection(paused);
    // The reader cannot start until the model returns. Blocking writes would
    // deadlock this test. A second client should already get a full response.
    uint64_t begin = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    daemon_respond(paused[0], "large", reply);
    double returned = (clock_gettime_nsec_np(CLOCK_MONOTONIC) - begin) / 1e6;
    assert(__atomic_load_n(&daemon_pending_replies, __ATOMIC_RELAXED) == 1);
    connection(normal);
    daemon_respond(normal[0], "normal", reply);
    check_reply(normal[1], "ok\n");
    connection(normal);
    daemon_respond(normal[0], "empty", reply);
    check_reply(normal[1], "");
    size_t seen = 0;
    char block[1024];
    ssize_t n;
    while ((n = read(paused[1], block, sizeof(block))) > 0)
        for (ssize_t i=0; i<n; ++i, ++seen) assert(block[i] == 'A'+(int)((seen/1024)%26));
    assert(!n && seen == 512*1024);
    close(paused[1]);
    wait_empty();
    connection(normal);
    daemon_respond(normal[0], "strip\0subscribe\0", reply);
    assert(stream >= 0 && write(stream, "later\n", 6)==6);
    close(stream);
    check_reply(normal[1], "hello\nlayout\nlater\n");
    // A disconnected reader cannot keep the background reply alive.
    connection(paused);
    daemon_respond(paused[0], "large", reply);
    close(paused[1]);
    wait_empty();
    // Saturation returns a complete error instead of truncated JSON.
    int backlogged[DAEMON_MAX_PENDING_REPLIES][2];
    for (int i=0; i<DAEMON_MAX_PENDING_REPLIES; ++i) {
        connection(backlogged[i]);
        daemon_respond(backlogged[i][0], "large", reply);
    }
    connection(normal);
    daemon_respond(normal[0], "large", reply);
    check_reply(normal[1], FAILURE_MESSAGE "too many pending replies, retry this query\n");
    connection(normal);
    daemon_respond(normal[0], "normal", reply);
    check_reply(normal[1], "ok\n");
    for (int i=0; i<DAEMON_MAX_PENDING_REPLIES; ++i) close(backlogged[i][1]);
    wait_empty();
    printf("daemon responses passed, 512 KiB producer returned in %.3f ms\n", returned);
    return 0;
}
