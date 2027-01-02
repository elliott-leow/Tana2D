"""Exercise the production listener on an isolated, private Unix socket."""
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "vendor/yabai/src"


def request(word):
    body = word.encode() + b"\0\0"
    return struct.pack("=i", len(body)) + body


class ListenerTests(unittest.TestCase):
    def test_independent_requests_and_expiry(self):
        code = (SRC / "message.c").read_text()
        start = code.index("#define MESSAGE_PENDING_MAX")
        listener = code[start:code.index("#pragma clang diagnostic pop", start)]
        # Substitute only the surrounding manager. Accept, polling, client
        # lifetime, message parsing, descriptor transfer and replies are real.
        harness = r'''
#include <assert.h>
#include <stdbool.h>
#include <fcntl.h>
#include "daemon_request.h"
#include "daemon_response.h"
#define MESSAGE_LOOP_KEEP_MS 2000
static struct { int sockfd; bool is_running; } g_message_loop;
static void message_loop_keep(void) {}
static void socket_close(int fd) { close(fd); }
static void reply(FILE *out, char *message) { fprintf(out, "%s", message); }
static void dispatch_message(char *message, int fd) {
    assert(fcntl(fd, F_GETFL) & O_NONBLOCK);
    assert(fcntl(fd, F_GETFD) & FD_CLOEXEC);
    if (!strcmp(message,"done")) g_message_loop.is_running = false;
    daemon_respond(fd, message, reply);
    free(message);
}
#define event_loop_post(loop, kind, message, fd) dispatch_message(message,fd)
''' + listener + r'''
int main(int argc, char **argv) {
    assert(argc==2);
    g_message_loop.sockfd = atoi(argv[1]);
    g_message_loop.is_running = true;
    message_loop_run(NULL);
    close(g_message_loop.sockfd);
    return 0;
}
'''
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="tana2d-listener.") as raw:
            source = Path(raw) / "test.c"
            source.write_text(harness)
            binary = Path(raw) / "test"
            subprocess.run(["xcrun", "clang", "-std=c11", "-Wall", "-Wextra", "-Werror",
                            "-Wno-unused-parameter", "-fblocks", "-fsanitize=address,undefined",
                            "-I", str(SRC), str(source), "-o", str(binary)], check=True)
            path = str(Path(raw) / "local")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
                server.bind(path)
                server.listen()
                fd = server.fileno()
                proc = subprocess.Popen([str(binary), str(fd)], pass_fds=(fd,))
                try:
                    def client():
                        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                        self.addCleanup(sock.close)
                        sock.settimeout(5)
                        sock.connect(path)
                        return sock

                    def read_reply(sock):
                        with sock.makefile("rb") as stream:
                            return stream.read()

                    stalled, split = client(), client()
                    stalled.sendall(request("never")[:1])
                    split.sendall(request("split")[:6])
                    fast = client()
                    fast.sendall(request("ready"))
                    fast.shutdown(socket.SHUT_WR)
                    self.assertEqual(read_reply(fast), b"ready")
                    split.sendall(request("split")[6:])
                    self.assertEqual(read_reply(split), b"split")
                    self.assertEqual(read_reply(stalled), b"")
                    final = client()
                    final.sendall(request("done"))
                    self.assertEqual(read_reply(final), b"done")
                    self.assertEqual(proc.wait(timeout=3), 0)
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait()
