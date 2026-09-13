// Some sandbox procfs implementations expose /proc/self/task but omit the
// equivalent /proc/<own-pid>/task alias. Translate ONLY that directory lookup.
// No fake metrics, transaction interception, or access to another process.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *alias(const char *name) {
    char own[80];
    snprintf(own, sizeof own, "/proc/%d/task", (int)getpid());
    return strcmp(name, own) == 0 ? "/proc/self/task" : name;
}
DIR *opendir(const char *name) {
    DIR *(*real_opendir)(const char *) = dlsym(RTLD_NEXT, "opendir");
    return real_opendir(alias(name));
}
int open64(const char *name, int flags, ...) {
    int (*real_open)(const char *, int, ...) = dlsym(RTLD_NEXT, "open64");
    mode_t mode = 0;
    if ((flags & O_CREAT) || (flags & O_TMPFILE) == O_TMPFILE) {
        va_list args; va_start(args, flags); mode = va_arg(args, mode_t); va_end(args);
    }
    return real_open(alias(name), flags, mode);
}
int openat64(int dir, const char *name, int flags, ...) {
    int (*real_openat)(int, const char *, int, ...) = dlsym(RTLD_NEXT, "openat64");
    mode_t mode = 0;
    if ((flags & O_CREAT) || (flags & O_TMPFILE) == O_TMPFILE) {
        va_list args; va_start(args, flags); mode = va_arg(args, mode_t); va_end(args);
    }
    return real_openat(dir, alias(name), flags, mode);
}
