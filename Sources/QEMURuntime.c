#include "QEMURuntime.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <unistd.h>

/* QEMU's own entry points, linked in from build/qemu-runtime. */
extern void qemu_init(int argc, char **argv);
extern int qemu_main_loop(void);
extern void qemu_cleanup(int status);
extern void qemu_system_shutdown_request(int reason);

enum { QEMU_SHUTDOWN_CAUSE_HOST_QMP_QUIT = 2 };
/* Secondary threads get 512 KiB on iOS, but this one is QEMU's main thread. */
enum { ENGINE_STACK_SIZE = 8 * 1024 * 1024 };

static atomic_int engine_state = QEMU_IOS_STATE_IDLE;
static char machine_argument[8 * 1024];
static char log_argument[1024];

/* ---- JIT ---- */

static bool jit_enabled(void) {
    enum { OPERATION_STATUS = 0, FLAG_DEBUGGED = 0x10000000 };
    typedef int (*csops_fn)(pid_t, unsigned int, void *, size_t);
    csops_fn csops = (csops_fn)dlsym(RTLD_DEFAULT, "csops");
    uint32_t flags = 0;
    return csops && csops(getpid(), OPERATION_STATUS, &flags, sizeof(flags)) == 0 &&
           (flags & FLAG_DEBUGGED) != 0;
}

static bool debugger_attached(void) {
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    struct kinfo_proc info = {0};
    size_t size = sizeof(info);
    return sysctl(name, 4, &info, &size, NULL, 0) == 0 && size > 0 &&
           (info.kp_proc.p_flag & P_TRACED) != 0;
}

/* Called by the engine as well, see 0001-tcg-prepare-jit-buffer-on-ios-26.patch. */
bool qemu_ios_jit_needs_prepare(void) {
    char version[64] = {0};
    size_t length = sizeof(version) - 1;
    if (sysctlbyname("kern.osproductversion", version, &length, NULL, 0) != 0) {
        return true;
    }
    return strtol(version, NULL, 10) >= 26;
}

qemu_ios_jit_status qemu_ios_jit_check(void) {
    if (!jit_enabled()) {
        return QEMU_IOS_JIT_NOT_ENABLED;
    }
    if (qemu_ios_jit_needs_prepare()) {
        return debugger_attached() ? QEMU_IOS_JIT_READY : QEMU_IOS_JIT_HELPER_DETACHED;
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
 * StikJIT's "universal" script handles these breakpoints. It prepares the given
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

void *qemu_ios_jit_prepare(void *address, size_t size) {
    if (!debugger_attached()) {
        return NULL; /* An unhandled breakpoint would kill the app. */
    }
    void *prepared = jit26_prepare_region(address, size);
    jit26_detach();
    return prepared;
}

/* ---- lifecycle ---- */

qemu_ios_engine_state qemu_ios_state(void) {
    return (qemu_ios_engine_state)atomic_load(&engine_state);
}

static void *engine_thread(void *unused) {
    (void)unused;
    pthread_setname_np("QEMU main loop");
    char *arguments[] = {
        "qemu-system-arm",
        "-M", machine_argument,
        /* Not a newer one: programs from before 2009 split jumps in a way that those misread. */
        "-cpu", "arm1176",
        "-m", "128M",
        "-accel", "tcg,split-wx=on,tb-size=64",
        /* Shares the connection of this device, as the Wi-Fi network "QEMU". */
        "-nic", "user,mac=00:23:32:6e:aa:10",
        /* The app reads the console through QEMUBridge.h. */
        "-display", "none",
        "-serial", "null",
        "-monitor", "none",
        "-D", log_argument,
        NULL
    };
    qemu_init((int)(sizeof(arguments) / sizeof(arguments[0])) - 1, arguments);
    int status = 1;
    if (qemu_ios_bridge_attach()) {
        atomic_store(&engine_state, QEMU_IOS_STATE_RUNNING);
        status = qemu_main_loop();
        qemu_ios_bridge_detach();
    }
    qemu_cleanup(status);
    atomic_store(&engine_state, QEMU_IOS_STATE_FINISHED);
    return NULL;
}

static int fail(char *buffer, size_t capacity, const char *message) {
    if (buffer && capacity) {
        snprintf(buffer, capacity, "%s", message);
    }
    return -1;
}

int qemu_ios_start(qemu_ios_paths paths, char *error_message, size_t error_capacity) {
    const char *in_machine[] = {
        paths.bootrom, paths.nand, paths.nor, paths.changes, paths.install, paths.roots,
        paths.authority,
    };
    for (size_t i = 0; i < sizeof(in_machine) / sizeof(in_machine[0]); i++) {
        if (!in_machine[i]) {
            return fail(error_message, error_capacity, "A path is missing.");
        }
        /* Commas separate the options of the machine, which keeps most paths in 1024 bytes. */
        if (strchr(in_machine[i], ',') || strlen(in_machine[i]) >= 1024) {
            return fail(error_message, error_capacity,
                        "Paths which are too long or contain commas are not supported.");
        }
    }
    /* The machine exits the process on bad paths, so check them up front. */
    struct stat info;
    if (stat(paths.bootrom, &info) != 0 || !S_ISREG(info.st_mode)) {
        return fail(error_message, error_capacity, "BootROM path is missing or is not a file.");
    }
    if (stat(paths.nor, &info) != 0 || !S_ISREG(info.st_mode)) {
        return fail(error_message, error_capacity, "NOR path is missing or is not a file.");
    }
    if (stat(paths.nand, &info) != 0 || !S_ISDIR(info.st_mode)) {
        return fail(error_message, error_capacity,
                    "NAND must be an extracted folder; QEMU cannot boot a single NAND file.");
    }
    if (snprintf(machine_argument, sizeof(machine_argument),
                 "iPod-Touch,bootrom=%s,nand=%s,nor=%s,nand-changes=%s,nand-install=%s,"
                 "tls-roots=%s,tls-authority=%s",
                 paths.bootrom, paths.nand, paths.nor, paths.changes, paths.install, paths.roots,
                 paths.authority) >= (int)sizeof(machine_argument) ||
        !paths.log ||
        snprintf(log_argument, sizeof(log_argument), "%s", paths.log) >= (int)sizeof(log_argument)) {
        return fail(error_message, error_capacity, "The firmware paths are too long.");
    }
    if (qemu_ios_jit_check() != QEMU_IOS_JIT_READY) {
        return fail(error_message, error_capacity, "Enable JIT for this app, then return here.");
    }

    int expected = QEMU_IOS_STATE_IDLE;
    if (!atomic_compare_exchange_strong(&engine_state, &expected, QEMU_IOS_STATE_STARTING)) {
        return fail(error_message, error_capacity,
                    expected == QEMU_IOS_STATE_FINISHED
                        ? "Close and reopen the app first, and enable JIT again."
                        : "A device is already running.");
    }

    pthread_t thread;
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, ENGINE_STACK_SIZE);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    int result = pthread_create(&thread, &attributes, engine_thread, NULL);
    pthread_attr_destroy(&attributes);
    if (result != 0) {
        atomic_store(&engine_state, QEMU_IOS_STATE_IDLE);
        return fail(error_message, error_capacity, "Could not create the QEMU thread.");
    }
    return 0;
}

void qemu_ios_request_stop(void) {
    if (atomic_load(&engine_state) == QEMU_IOS_STATE_RUNNING) {
        qemu_system_shutdown_request(QEMU_SHUTDOWN_CAUSE_HOST_QMP_QUIT);
    }
}
