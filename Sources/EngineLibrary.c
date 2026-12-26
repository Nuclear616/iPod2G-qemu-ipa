/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "EngineLibrary.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

bool engine_fail(char *error_message, size_t error_capacity, const char *format, ...) {
    if (error_message && error_capacity) {
        va_list arguments;
        va_start(arguments, format);
        vsnprintf(error_message, error_capacity, format, arguments);
        va_end(arguments);
    }
    return false;
}

/* Where the app has the framework */
static bool find_library(const char *name, char *path, size_t capacity) {
    char program[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = sizeof(program);
    if (_NSGetExecutablePath(program, &size) != 0) {
        return false;
    }
#else
    ssize_t size = readlink("/proc/self/exe", program, sizeof(program) - 1);
    if (size < 0) {
        return false;
    }
    program[size] = 0;
#endif
    char *slash = strrchr(program, '/');
    if (!slash) {
        return false;
    }
    *slash = 0;
    return snprintf(path, capacity, "%s/Frameworks/%s.framework/%s", program, name, name) < (int)capacity;
}

/* The folder for copies, without those of earlier runs of the app */
static bool make_copy_folder(char *path, size_t capacity) {
    static bool is_clean;
    const char *temporary = getenv("TMPDIR");
    if (snprintf(path, capacity, "%s/Engines", temporary ? temporary : "/tmp") >= (int)capacity ||
        (mkdir(path, 0700) != 0 && errno != EEXIST)) {
        return false;
    }
    DIR *folder = is_clean ? NULL : opendir(path);
    if (folder) {
        struct dirent *entry;
        while ((entry = readdir(folder))) {
            if (entry->d_name[0] != '.') {
                unlinkat(dirfd(folder), entry->d_name, 0);
            }
        }
        closedir(folder);
    }
    is_clean = true;
    return true;
}

static bool copy_file(const char *from, const char *to) {
    enum { CHUNK = 1024 * 1024 };
    int input = open(from, O_RDONLY | O_CLOEXEC);
    int output = input < 0 ? -1 : open(to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0700);
    char *chunk = output < 0 ? NULL : malloc(CHUNK);
    bool ok = chunk != NULL;
    ssize_t count;
    while (ok && (count = read(input, chunk, CHUNK)) != 0) {
        ok = count > 0 && write(output, chunk, (size_t)count) == count;
    }
    int error = errno;
    free(chunk);
    if (output >= 0 && close(output) != 0) {
        ok = false;
    }
    if (input >= 0) {
        close(input);
    }
    if (!ok) {
        unlink(to);
        errno = error;
    }
    return ok;
}

bool engine_library_load(engine_library *library, char *error_message, size_t error_capacity) {
    if (library->is_loaded && !library->is_used) {
        return true;
    }
    char path[PATH_MAX];
    if (!find_library(library->name, path, sizeof(path))) {
        return engine_fail(error_message, error_capacity, "The emulator could not be found.");
    }
    if (library->is_used) {
        /* The same file again would only return the library that has already run. */
        static unsigned number;
        char folder[PATH_MAX - 100], copy[PATH_MAX];
        if (!make_copy_folder(folder, sizeof(folder))) {
            return engine_fail(error_message, error_capacity, "The emulator could not be copied: %s", strerror(errno));
        }
        snprintf(copy, sizeof(copy), "%s/%s-%u", folder, library->name, ++number);
        if (!copy_file(path, copy)) {
            return engine_fail(error_message, error_capacity, "The emulator could not be copied: %s", strerror(errno));
        }
        strcpy(path, copy);
    }
    /* Nothing ever closes it: some of its threads never end. */
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char *problem = dlerror();
        return engine_fail(error_message, error_capacity, "%s: %s",
                           library->is_used ? "Close and reopen the app, and enable JIT again. iOS did not load the emulator twice"
                                            : "The emulator could not be loaded", problem ? problem : "unknown error");
    }
    for (size_t i = 0; i < library->symbol_count; i++) {
        if (!dlsym(handle, library->symbols[i].name)) {
            return engine_fail(error_message, error_capacity, "The emulator lacks %s.", library->symbols[i].name);
        }
    }
    for (size_t i = 0; i < library->symbol_count; i++) {
        *library->symbols[i].function = dlsym(handle, library->symbols[i].name);
    }
    library->is_loaded = true;
    library->is_used = false;
    return true;
}
