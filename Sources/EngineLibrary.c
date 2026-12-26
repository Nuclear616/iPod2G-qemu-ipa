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

/* Where the app has its frameworks */
static bool find_frameworks(char *path, size_t capacity) {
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
    return snprintf(path, capacity, "%s/Frameworks", program) < (int)capacity;
}

static void remove_tree(const char *path) {
    DIR *folder = opendir(path);
    if (folder) {
        struct dirent *entry;
        while ((entry = readdir(folder))) {
            char inside[PATH_MAX];
            if (strcmp(entry->d_name, ".") != 0 && strcmp(entry->d_name, "..") != 0 &&
                snprintf(inside, sizeof(inside), "%s/%s", path, entry->d_name) < (int)sizeof(inside)) {
                remove_tree(inside);
            }
        }
        closedir(folder);
    }
    remove(path);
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
    errno = error;
    return ok;
}

static bool copy_tree(const char *from, const char *to) {
    DIR *folder = opendir(from);
    if (!folder) {
        return errno == ENOTDIR && copy_file(from, to);
    }
    bool ok = mkdir(to, 0700) == 0;
    struct dirent *entry;
    while (ok && (entry = readdir(folder))) {
        char source[PATH_MAX], target[PATH_MAX];
        if (strcmp(entry->d_name, ".") != 0 && strcmp(entry->d_name, "..") != 0) {
            ok = snprintf(source, sizeof(source), "%s/%s", from, entry->d_name) < (int)sizeof(source) &&
                 snprintf(target, sizeof(target), "%s/%s", to, entry->d_name) < (int)sizeof(target) &&
                 copy_tree(source, target);
        }
    }
    int error = errno;
    closedir(folder);
    errno = error;
    return ok;
}

/*
 * Finds a file of the library that has not been loaded yet: the same one again would only return the library that
 * has already run. The app contains spare ones, with numbers after their names, which got signed along with it.
 * After those, this copies the framework. It takes all of it, as its signature covers more than the one file.
 */
static bool find_unused(engine_library *library, char *path, size_t capacity) {
    char frameworks[PATH_MAX - 200], framework[PATH_MAX - 100];
    if (!find_frameworks(frameworks, sizeof(frameworks))) {
        return false;
    }
    unsigned number = ++library->used_count;
    if (number == 1) {
        return snprintf(path, capacity, "%s/%s.framework/%s", frameworks, library->name, library->name) < (int)capacity;
    }
    snprintf(path, capacity, "%s/%s%u.framework/%s%u", frameworks, library->name, number, library->name, number);
    if (access(path, R_OK) == 0) {
        return true;
    }

    static bool is_clean;
    const char *temporary = getenv("TMPDIR");
    char folder[PATH_MAX - 300], copy[PATH_MAX - 200];
    if (snprintf(folder, sizeof(folder), "%s/Engines", temporary ? temporary : "/tmp") >= (int)sizeof(folder)) {
        return false;
    }
    if (!is_clean) {
        remove_tree(folder); /* From earlier runs of the app */
        is_clean = true;
    }
    snprintf(copy, sizeof(copy), "%s/%s-%u", folder, library->name, number);
    if ((mkdir(folder, 0700) != 0 && errno != EEXIST) || mkdir(copy, 0700) != 0) {
        return false;
    }
    snprintf(framework, sizeof(framework), "%s/%s.framework", frameworks, library->name);
    snprintf(path, capacity, "%s/%s.framework", copy, library->name);
    if (!copy_tree(framework, path)) {
        int error = errno;
        remove_tree(copy);
        errno = error;
        return false;
    }
    return snprintf(path, capacity, "%s/%s.framework/%s", copy, library->name, library->name) < (int)capacity;
}

bool engine_library_load(engine_library *library, char *error_message, size_t error_capacity) {
    if (library->is_loaded && !library->is_used) {
        return true;
    }
    char path[PATH_MAX];
    if (!find_unused(library, path, sizeof(path))) {
        return engine_fail(error_message, error_capacity, "The emulator could not be copied: %s", strerror(errno));
    }
    /* Nothing ever closes it: some of its threads never end. */
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char *problem = dlerror();
        return engine_fail(error_message, error_capacity, "%s: %s",
                           library->is_used ? "Close and reopen the app, and enable JIT again. iOS did not load the emulator again"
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
