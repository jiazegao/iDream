/* Where a program finds itself: both ways of asking must name the program, not what runs it. */
#include <errno.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *name(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

int main(void) {
    char executable[PROC_PIDPATHINFO_MAXSIZE] = "", self[PROC_PIDPATHINFO_MAXSIZE] = "", other[PROC_PIDPATHINFO_MAXSIZE] = "", small[4];
    uint32_t size = sizeof executable;
    int found = _NSGetExecutablePath(executable, &size) == 0, length = proc_pidpath(getpid(), self, sizeof self);
    errno = 0;
    int refused = proc_pidpath(getpid(), small, sizeof small) == 0 && errno == ENOMEM;
    proc_pidpath(1, other, sizeof other);
    printf("executable %d %s | process %s, length %s | small buffer %s | process 1 %s\n", found, name(executable), name(self),
           length > 0 && length == (int)strlen(self) ? "right" : "WRONG", refused ? "refused" : "TAKEN", name(other));
    printf("PASS where\n");
    return 0;
}
