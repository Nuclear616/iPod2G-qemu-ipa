#include "QEMURuntime.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <unistd.h>

/*
 * Resolve the QEMU entry points at runtime. This keeps shell-only app builds
 * launchable while requiring the linked static runtime before Boot is enabled.
 */
typedef void (*qemu_init_fn)(int argc, char **argv);
typedef int (*qemu_main_loop_fn)(void);
typedef void (*qemu_cleanup_fn)(int status);
typedef void (*qemu_shutdown_fn)(int reason);

static qemu_init_fn engine_init;
static qemu_main_loop_fn engine_main_loop;
static qemu_cleanup_fn engine_cleanup;
static qemu_shutdown_fn engine_shutdown;

enum { QEMU_SHUTDOWN_HOST_QMP_QUIT = 2 };

static void resolve_qemu_symbols(void) {
    engine_init = (qemu_init_fn)dlsym(RTLD_DEFAULT, "qemu_init");
    engine_main_loop = (qemu_main_loop_fn)dlsym(RTLD_DEFAULT, "qemu_main_loop");
    engine_cleanup = (qemu_cleanup_fn)dlsym(RTLD_DEFAULT, "qemu_cleanup");
    engine_shutdown = (qemu_shutdown_fn)dlsym(RTLD_DEFAULT, "qemu_system_shutdown_request");
}

static pthread_t qemu_thread;
static atomic_int qemu_state = 0;
static char *qemu_argv[20];
static char qemu_log_path[4096];
static int qemu_argc;
static char qemu_machine_argument[4096];

static void set_error(char *buffer, unsigned long capacity, const char *message) {
    if (buffer && capacity) {
        snprintf(buffer, capacity, "%s", message);
    }
}

bool qemu_ios_runtime_available(void) {
    resolve_qemu_symbols();
    return engine_init && engine_main_loop && engine_cleanup && engine_shutdown;
}

static int qemu_ios_csops(pid_t pid, unsigned int operation, void *buffer, size_t size) {
    typedef int (*csops_fn)(pid_t, unsigned int, void *, size_t);
    csops_fn function = (csops_fn)dlsym(RTLD_DEFAULT, "csops");
    return function ? function(pid, operation, buffer, size) : -1;
}

bool qemu_ios_stikjit_debugger_attached(void) {
    uint32_t code_sign_flags = 0;
    enum { QEMU_CS_OPS_STATUS = 0, QEMU_CS_DEBUGGED = 0x10000000 };
    return qemu_ios_csops(getpid(), QEMU_CS_OPS_STATUS, &code_sign_flags,
                          sizeof(code_sign_flags)) == 0 &&
           (code_sign_flags & QEMU_CS_DEBUGGED) != 0;
}

bool qemu_ios_stikjit_requires_universal(void) {
    char version[64] = {0};
    size_t length = sizeof(version);
    if (sysctlbyname("kern.osproductversion", version, &length, NULL, 0) != 0) {
        return true;
    }
    char *end = NULL;
    long major = strtol(version, &end, 10);
    return end == version || major >= 26;
}

bool qemu_ios_jit_available(void) {
    if (!qemu_ios_stikjit_debugger_attached()) {
        return false;
    }
    /* On iOS 26+, the universal protocol prepares QEMU's RX region at boot.
       A MAP_JIT probe is unrelated and can fail despite a valid debugger. */
    if (qemu_ios_stikjit_requires_universal()) {
        return true;
    }
#if defined(MAP_JIT)
    long page_size = sysconf(_SC_PAGESIZE);
    if (page_size <= 0) {
        return false;
    }
    void *page = mmap(NULL, (size_t)page_size, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (page == MAP_FAILED) {
        return false;
    }
    bool available = true;
    if (!qemu_ios_stikjit_requires_universal()) {
        available = mprotect(page, (size_t)page_size, PROT_READ | PROT_EXEC) == 0;
    }
    munmap(page, (size_t)page_size);
    return available;
#else
    return false;
#endif
}

__attribute__((naked, noinline, optnone))
void *JIT26PrepareRegion(void *address, size_t length) {
    __asm__ volatile("mov x16, #1\n"
                     "brk #0xf00d\n"
                     "ret\n");
}

__attribute__((naked, noinline, optnone))
void JIT26Detach(void) {
    __asm__ volatile("mov x16, #0\n"
                     "brk #0xf00d\n"
                     "ret\n");
}

static void *qemu_worker(void *unused) {
    (void)unused;
    engine_init(qemu_argc, qemu_argv);
    int result = engine_main_loop();
    engine_cleanup(result);
    atomic_store(&qemu_state, 0);
    return NULL;
}

int qemu_ios_start(const char *bootrom_path, const char *nand_path, const char *nor_path,
                   char *error_message, unsigned long error_capacity) {
    if (!qemu_ios_runtime_available()) {
        set_error(error_message, error_capacity, "The QEMU runtime is not linked into this app build.");
        return -1;
    }
    if (!qemu_ios_stikjit_debugger_attached()) {
        set_error(error_message, error_capacity, "Enable JIT for this app in SideStore, then return here.");
        return -1;
    }
    if (!bootrom_path || !nand_path || !nor_path) {
        set_error(error_message, error_capacity, "BootROM, NAND, and NOR paths are required.");
        return -1;
    }
    struct stat path_info;
    if (stat(bootrom_path, &path_info) != 0 || !S_ISREG(path_info.st_mode)) {
        set_error(error_message, error_capacity, "BootROM path is missing or is not a file.");
        return -1;
    }
    if (stat(nor_path, &path_info) != 0 || !S_ISREG(path_info.st_mode)) {
        set_error(error_message, error_capacity, "NOR path is missing or is not a file.");
        return -1;
    }
    if (stat(nand_path, &path_info) != 0 || !S_ISDIR(path_info.st_mode)) {
        set_error(error_message, error_capacity, "NAND must be an extracted folder; QEMU cannot boot a single NAND file.");
        return -1;
    }
    if (strchr(bootrom_path, ',') || strchr(nand_path, ',') || strchr(nor_path, ',')) {
        set_error(error_message, error_capacity, "Image paths containing commas are not supported.");
        return -1;
    }

    int expected = 0;
    if (!atomic_compare_exchange_strong(&qemu_state, &expected, 1)) {
        set_error(error_message, error_capacity, "QEMU is already starting or running.");
        return -1;
    }

    const char *home_path = getenv("HOME");
    if (!home_path || snprintf(qemu_log_path, sizeof(qemu_log_path),
                               "%s/Documents/QEMUFiles/qemu.log", home_path) >=
                      (int)sizeof(qemu_log_path)) {
        atomic_store(&qemu_state, 0);
        set_error(error_message, error_capacity, "Could not create the QEMU log path.");
        return -1;
    }

    const char *arguments[] = {
        "qemu-system-arm",
        "-M", NULL,
        "-cpu", "max",
        "-m", "128M",
        "-d", "unimp",
        /* iOS display bridge will be initialized by the host app. */
        "-serial", "null",
        "-accel", "tcg,split-wx=on,tb-size=64",
        "-D", qemu_log_path
    };
    int written = snprintf(qemu_machine_argument, sizeof(qemu_machine_argument),
                          "iPod-Touch,bootrom=%s,nand=%s,nor=%s",
                          bootrom_path, nand_path, nor_path);
    if (written < 0 || (size_t)written >= sizeof(qemu_machine_argument)) {
        atomic_store(&qemu_state, 0);
        set_error(error_message, error_capacity, "The firmware folder paths are too long.");
        return -1;
    }

    qemu_argc = (int)(sizeof(arguments) / sizeof(arguments[0]));
    for (int i = 0; i < qemu_argc; ++i) {
        qemu_argv[i] = (char *)arguments[i];
    }
    qemu_argv[2] = qemu_machine_argument;
    qemu_argv[qemu_argc] = NULL;

    int result = pthread_create(&qemu_thread, NULL, qemu_worker, NULL);
    if (result != 0) {
        atomic_store(&qemu_state, 0);
        set_error(error_message, error_capacity, "Could not create the QEMU worker thread.");
        return -1;
    }
    set_error(error_message, error_capacity, "QEMU boot requested.");
    return 0;
}

int qemu_ios_stop(char *error_message, unsigned long error_capacity) {
    if (!qemu_ios_runtime_available()) {
        set_error(error_message, error_capacity, "The QEMU runtime is not linked into this app build.");
        return -1;
    }
    if (atomic_load(&qemu_state) == 0) {
        set_error(error_message, error_capacity, "QEMU is not running.");
        return -1;
    }
    engine_shutdown(QEMU_SHUTDOWN_HOST_QMP_QUIT);
    pthread_join(qemu_thread, NULL);
    set_error(error_message, error_capacity, "QEMU stopped.");
    return 0;
}
