#include "QEMURuntime.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * These entry points are supplied by the linked QEMU softmmu runtime.
 * Weak imports let the app explain that the runtime is missing instead of
 * failing to launch when someone builds only the Swift shell.
 */
extern void qemu_init(int argc, char **argv) __attribute__((weak_import));
extern int qemu_main_loop(void) __attribute__((weak_import));
extern void qemu_cleanup(int status) __attribute__((weak_import));
extern void qemu_system_shutdown_request(int reason) __attribute__((weak_import));

enum { QEMU_SHUTDOWN_HOST_QMP_QUIT = 2 };

static pthread_t qemu_thread;
static atomic_int qemu_state = 0;
static char *qemu_argv[16];
static int qemu_argc;

static void set_error(char *buffer, unsigned long capacity, const char *message) {
    if (buffer && capacity) {
        snprintf(buffer, capacity, "%s", message);
    }
}

bool qemu_ios_runtime_available(void) {
    return qemu_init && qemu_main_loop && qemu_cleanup && qemu_system_shutdown_request;
}

static void *qemu_worker(void *unused) {
    (void)unused;
    qemu_init(qemu_argc, qemu_argv);
    int result = qemu_main_loop();
    qemu_cleanup(result);
    atomic_store(&qemu_state, 0);
    return NULL;
}

int qemu_ios_start(const char *bootrom_path, const char *nand_path, const char *nor_path,
                   char *error_message, unsigned long error_capacity) {
    if (!qemu_ios_runtime_available()) {
        set_error(error_message, error_capacity, "The QEMU runtime is not linked into this app build.");
        return -1;
    }
    if (!bootrom_path || !nand_path || !nor_path) {
        set_error(error_message, error_capacity, "BootROM, NAND, and NOR paths are required.");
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

    const char *arguments[] = {
        "qemu-system-arm",
        "-M", NULL,
        "-cpu", "max",
        "-m", "2G",
        "-d", "unimp",
        "-display", "none",
        "-serial", "null"
    };
    char machine[4096];
    int written = snprintf(machine, sizeof(machine),
                          "iPod-Touch,bootrom=%s,nand=%s,nor=%s",
                          bootrom_path, nand_path, nor_path);
    if (written < 0 || (size_t)written >= sizeof(machine)) {
        atomic_store(&qemu_state, 0);
        set_error(error_message, error_capacity, "The firmware folder paths are too long.");
        return -1;
    }

    qemu_argc = (int)(sizeof(arguments) / sizeof(arguments[0]));
    for (int i = 0; i < qemu_argc; ++i) {
        qemu_argv[i] = (char *)arguments[i];
    }
    qemu_argv[2] = machine;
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
    qemu_system_shutdown_request(QEMU_SHUTDOWN_HOST_QMP_QUIT);
    pthread_join(qemu_thread, NULL);
    set_error(error_message, error_capacity, "QEMU stopped.");
    return 0;
}
