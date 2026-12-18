"""Run the manager's upkeep of its names in /tmp (message socket and lock) on real files."""
from pathlib import Path
import subprocess
import tempfile
import unittest


def extract(source: str, start: str, end: str) -> str:
    body = source.split(start, 1)[1].split(end, 1)[0]
    return start + body


class TmpNamesTest(unittest.TestCase):
    def test_names_are_kept(self):
        root = Path(__file__).resolve().parents[1]
        message = (root / 'vendor/yabai/src/message.c').read_text()
        yabai = (root / 'vendor/yabai/src/yabai.c').read_text()
        keep_socket = extract(message, 'static int message_loop_listen', 'static void *message_loop_run')
        keep_lock = extract(yabai, '#define LOCK_FILE_TOUCH_NS', 'static void parse_arguments')
        harness = r'''
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#define MESSAGE_LOOP_KEEP_MS 0
static struct { int sockfd; bool is_running; char path[104]; } g_message_loop;
static char g_lock_file[512];
static int g_lock_fd = -1;
static pid_t g_pid;
static int warnings;
static void warn(const char *format, ...) { (void) format; ++warnings; }
static void lock_file_keep(void);
'''
        checks = r'''
static bool connects(const char *path)
{
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    snprintf(address.sun_path, sizeof(address.sun_path), "%s", path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    bool ok = connect(fd, (struct sockaddr *) &address, sizeof(address)) == 0;
    close(fd);
    return ok;
}
/* Whether another process can take the lock (a process never conflicts with its own). */
static bool lock_free(void)
{
    pid_t child = fork();
    if (child == 0) {
        int fd = open(g_lock_file, O_WRONLY);
        struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        _exit(fd >= 0 && fcntl(fd, F_SETLK, &lock) == 0 ? 0 : 1);
    }
    int status = 0; waitpid(child, &status, 0);
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}
static ino_t inode(const char *path) { struct stat info; return lstat(path, &info) == 0 ? info.st_ino : 0; }

int main(int argc, char **argv)
{
    assert(argc == 2);
    g_pid = getpid();
    snprintf(g_message_loop.path, sizeof(g_message_loop.path), "%s/m.socket", argv[1]);
    snprintf(g_lock_file, sizeof(g_lock_file), "%s/m.lock", argv[1]);
    g_message_loop.sockfd = message_loop_listen(g_message_loop.path);
    assert(g_message_loop.sockfd >= 0 && connects(g_message_loop.path));
    g_lock_fd = open(g_lock_file, O_CREAT | O_WRONLY, 0600);
    struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_pid = g_pid };
    assert(g_lock_fd >= 0 && fcntl(g_lock_fd, F_SETLK, &lock) == 0 && !lock_free());

    /* A lock last touched five days ago (as tmp_cleaner would see it) is touched. */
    struct timeval old[2] = { { time(NULL) - 5 * 86400, 0 }, { time(NULL) - 5 * 86400, 0 } };
    assert(!utimes(g_lock_file, old));
    message_loop_keep();
    struct stat info; assert(!stat(g_lock_file, &info) && info.st_mtime > time(NULL) - 60 && info.st_atime > time(NULL) - 60);
    assert(warnings == 0);

    /* Both names removed: both are back, the socket answers, the lock is held. */
    assert(!unlink(g_message_loop.path) && !unlink(g_lock_file));
    assert(!connects(g_message_loop.path) && lock_free() == false);
    message_loop_keep();
    assert(connects(g_message_loop.path));
    assert(inode(g_lock_file) && !lock_free());
    assert(warnings == 2);

    /* Anything else found under the socket's name is left alone. */
    char other[160]; snprintf(other, sizeof(other), "%s/other", argv[1]);
    int file = open(other, O_CREAT | O_WRONLY, 0600); assert(file >= 0); close(file);
    assert(!rename(other, g_message_loop.path));
    message_loop_keep();
    assert(!lstat(g_message_loop.path, &info) && S_ISREG(info.st_mode));
    assert(!unlink(g_message_loop.path));
    message_loop_keep();
    assert(connects(g_message_loop.path) && warnings == 3);

    /* The lock's name taken by another manager in the meantime: it keeps
     * it, this one says so once and keeps its own (now nameless) lock. */
    int ready[2], release[2]; assert(!pipe(ready) && !pipe(release));
    int held = g_lock_fd;
    assert(!unlink(g_lock_file));
    pid_t rival = fork();
    if (rival == 0) {
        int fd = open(g_lock_file, O_CREAT | O_WRONLY, 0600);
        struct flock taken = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        char byte = fd >= 0 && fcntl(fd, F_SETLK, &taken) == 0;
        write(ready[1], &byte, 1); read(release[0], &byte, 1);
        _exit(0);
    }
    char byte = 0; assert(read(ready[0], &byte, 1) == 1 && byte == 1);
    message_loop_keep(); message_loop_keep();
    assert(g_lock_fd == held && warnings == 4);
    write(release[1], &byte, 1); waitpid(rival, NULL, 0);

    /* Once it has gone, the name is taken again. */
    message_loop_keep();
    assert(g_lock_fd != held && !lock_free() && warnings == 5);
    return 0;
}
'''
        with tempfile.TemporaryDirectory(dir='/tmp') as folder:
            path = Path(folder)
            (path / 'names.c').write_text(harness + keep_socket + keep_lock + checks)
            subprocess.run(['xcrun', 'clang', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-result',
                            '-fsanitize=address,undefined', str(path / 'names.c'), '-o', str(path / 'names')], check=True)
            subprocess.run([str(path / 'names'), folder], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main()
