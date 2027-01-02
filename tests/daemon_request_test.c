#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include "../vendor/yabai/src/daemon_request.h"

static struct daemon_request make_request(int sockets[2])
{
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
    assert(fcntl(sockets[0], F_SETFL, fcntl(sockets[0], F_GETFL) | O_NONBLOCK) == 0);
    return (struct daemon_request) { .fd = sockets[0] };
}
static void done(struct daemon_request *r, int sockets[2])
{
    free(r->data);
    close(sockets[0]);
    close(sockets[1]);
}
int main(void)
{
    struct daemon_request slot = { .fd = -1, .deadline_ns = 2000001000 };
    assert(daemon_request_timeout(&slot, 2000001000, 2000) == 2000);
    slot.fd = 1;
    assert(daemon_request_timeout(&slot, 1000, 2000) == 2000);
    assert(daemon_request_timeout(&slot, 1000, 110) == 110);
    assert(daemon_request_timeout(&slot, 2000000999, 2000) == 1);
    assert(daemon_request_timeout(&slot, 2000001000, 2000) == 0);
    int a[2], b[2], length = 5;
    struct daemon_request slow = make_request(a), fast = make_request(b);
    assert(write(a[1], &length, 1) == 1);
    assert(daemon_request_read(&slow) == 0);
    assert(write(b[1], &length, sizeof(length)) == sizeof(length));
    assert(write(b[1], "abc\0", 5) == 5);
    assert(daemon_request_read(&fast) == 1);
    assert(memcmp(fast.data, "abc\0", 5) == 0);
    assert(write(a[1], (char *)&length + 1, sizeof(length) - 1) == sizeof(length) - 1);
    assert(write(a[1], "ab", 2) == 2);
    assert(daemon_request_read(&slow) == 0);
    assert(daemon_request_read(&slow) == 0);
    assert(write(a[1], "c\0", 3) == 3);
    assert(daemon_request_read(&slow) == 1);
    assert(memcmp(slow.data, "abc\0", 5) == 0);
    done(&slow, a); done(&fast, b);

    int c[2]; struct daemon_request invalid = make_request(c);
    length = 65537;
    assert(write(c[1], &length, sizeof(length)) == sizeof(length));
    assert(daemon_request_read(&invalid) == -1);
    done(&invalid, c);
    invalid = make_request(c); length = 2;
    assert(write(c[1], &length, sizeof(length)) == sizeof(length));
    assert(write(c[1], "xx", 2) == 2);
    assert(daemon_request_read(&invalid) == -1);
    done(&invalid, c);
    invalid = make_request(c);
    assert(write(c[1], &length, 1) == 1);
    assert(shutdown(c[1], SHUT_WR) == 0);
    assert(daemon_request_read(&invalid) == 0);
    assert(daemon_request_read(&invalid) == -1);
    done(&invalid, c);
    puts("daemon request tests passed");
    return 0;
}
