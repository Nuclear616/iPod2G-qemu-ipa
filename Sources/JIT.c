/*
 * Memory for the code that the engines generate, and whether iOS allows that.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <dlfcn.h>
#include <errno.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <unistd.h>

#include "EngineLibrary.h"
#include "QEMURuntime.h"

/* See engine_take_code_memory(). The lock is for all of them. */
static pthread_mutex_t code_lock = PTHREAD_MUTEX_INITIALIZER;
static void *code_executable, *code_writable;
static bool code_is_taken;

/* What the kernel knows about how this process was signed, and what happened to it */
static bool has_flag(uint32_t flag) {
    enum { OPERATION_STATUS = 0 };
    typedef int (*csops_fn)(pid_t, unsigned int, void *, size_t);
    csops_fn csops = (csops_fn)dlsym(RTLD_DEFAULT, "csops");
    uint32_t flags = 0;
    return csops && csops(getpid(), OPERATION_STATUS, &flags, sizeof(flags)) == 0 && (flags & flag) != 0;
}

static bool jit_enabled(void) {
    enum { FLAG_DEBUGGED = 0x10000000 };
    return has_flag(FLAG_DEBUGGED);
}

bool qemu_ios_jit_is_allowed(void) {
    enum { FLAG_GET_TASK_ALLOW = 0x4 };
    return has_flag(FLAG_GET_TASK_ALLOW);
}

static bool debugger_attached(void) {
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    struct kinfo_proc info = {0};
    size_t size = sizeof(info);
    return sysctl(name, 4, &info, &size, NULL, 0) == 0 && size > 0 &&
           (info.kp_proc.p_flag & P_TRACED) != 0;
}

static bool needs_debugger(void) {
    char version[64] = {0};
    size_t length = sizeof(version) - 1;
    if (sysctlbyname("kern.osproductversion", version, &length, NULL, 0) != 0) {
        return true;
    }
    return strtol(version, NULL, 10) >= 26;
}

qemu_ios_jit_status qemu_ios_jit_check(void) {
    pthread_mutex_lock(&code_lock);
    bool has_memory = code_executable != NULL;
    pthread_mutex_unlock(&code_lock);
    if (has_memory) {
        return QEMU_IOS_JIT_READY;
    }
    if (!jit_enabled()) {
        return QEMU_IOS_JIT_NOT_ENABLED;
    }
    if (needs_debugger()) {
        return debugger_attached() ? QEMU_IOS_JIT_HELPER_ATTACHED : QEMU_IOS_JIT_HELPER_DETACHED;
    }
    size_t size = (size_t)getpagesize();
    void *page = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (page == MAP_FAILED) {
        return QEMU_IOS_JIT_REFUSED;
    }
    bool executable = mprotect(page, size, PROT_READ | PROT_EXEC) == 0;
    munmap(page, size);
    return executable ? QEMU_IOS_JIT_READY : QEMU_IOS_JIT_REFUSED;
}

/*
 * StikJIT's "universal" script handles these breakpoints, in StikDebug and in our JITHelper. It prepares the given
 * region for execution and returns its address, or detaches from the app.
 */
__attribute__((naked, noinline, optnone))
static void *jit26_prepare_region(void *address, size_t length) {
    __asm__ volatile("mov x16, #1\n"
                     "brk #0xf00d\n"
                     "ret\n");
}

__attribute__((naked, noinline, optnone))
static void jit26_detach(void) {
    __asm__ volatile("mov x16, #0\n"
                     "brk #0xf00d\n"
                     "ret\n");
}

/* A second view of the memory at address, or NULL */
static void *map_again(void *address, int protection) {
    vm_address_t view = 0;
    vm_prot_t current, maximum;
    if (vm_remap(mach_task_self(), &view, ENGINE_CODE_SIZE, 0, VM_FLAGS_ANYWHERE, mach_task_self(),
                 (vm_address_t)address, false, &current, &maximum, VM_INHERIT_NONE) != KERN_SUCCESS) {
        return NULL;
    }
    if (mprotect((void *)view, ENGINE_CODE_SIZE, protection) != 0) {
        munmap((void *)view, ENGINE_CODE_SIZE);
        return NULL;
    }
    return (void *)view;
}

/*
 * From iOS 26 on, the kernel only lets us execute anonymous pages which an attached debugger has touched. The
 * executable view therefore has to come first: map it, have the debugger prepare it, and only then make the other.
 */
static bool prepare_with_debugger(void) {
    if (!debugger_attached()) {
        return false; /* An unhandled breakpoint would kill the app. */
    }
    void *memory = mmap(NULL, ENGINE_CODE_SIZE, PROT_READ | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED) {
        return false;
    }
    void *prepared = jit26_prepare_region(memory, ENGINE_CODE_SIZE);
    jit26_detach();
    void *view = prepared == memory ? map_again(memory, PROT_READ | PROT_WRITE) : NULL;
    if (!view) {
        munmap(memory, ENGINE_CODE_SIZE);
        return false;
    }
    code_executable = memory;
    code_writable = view;
    return true;
}

static bool prepare(void) {
    if (needs_debugger()) {
        return prepare_with_debugger();
    }
    void *memory = mmap(NULL, ENGINE_CODE_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    void *view = memory == MAP_FAILED ? NULL : map_again(memory, PROT_READ | PROT_EXEC);
    if (!view) {
        if (memory != MAP_FAILED) {
            munmap(memory, ENGINE_CODE_SIZE);
        }
        return false;
    }
    code_executable = view;
    code_writable = memory;
    return true;
}

bool qemu_ios_jit_claim(void) {
    pthread_mutex_lock(&code_lock);
    bool result = code_executable || prepare();
    pthread_mutex_unlock(&code_lock);
    return result;
}

bool engine_take_code_memory(void **executable, void **writable, char *error_message, size_t error_capacity) {
    if (!qemu_ios_jit_claim()) {
        return engine_fail(error_message, error_capacity,
                           "iOS gave the emulator no memory for its code. Close and reopen the app, and enable JIT again.");
    }
    pthread_mutex_lock(&code_lock);
    bool result = false;
    if (code_is_taken) {
        engine_fail(error_message, error_capacity, "Another device is running.");
    } else if (mprotect(code_writable, ENGINE_CODE_SIZE, PROT_READ | PROT_WRITE) != 0) {
        /* The last engine may have left pages in it that nothing can write to. */
        engine_fail(error_message, error_capacity, "The memory of the emulator is unusable: %s", strerror(errno));
    } else {
        *executable = code_executable;
        *writable = code_writable;
        code_is_taken = result = true;
    }
    pthread_mutex_unlock(&code_lock);
    return result;
}

void engine_return_code_memory(void) {
    pthread_mutex_lock(&code_lock);
    code_is_taken = false;
    pthread_mutex_unlock(&code_lock);
}
