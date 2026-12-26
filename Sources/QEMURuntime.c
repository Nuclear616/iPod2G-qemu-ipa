/*
 * The engine for iPhone OS 2.1.1 on the iPod touch 2G, see engine/ios-bridge.c. It is a framework in this app,
 * see EngineLibrary.h.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "QEMURuntime.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "EngineLibrary.h"

/* What the framework exports. */
static struct {
    void (*init)(int argc, char **argv);
    int (*main_loop)(void);
    void (*cleanup)(int status);
    void (*shutdown)(int reason);
    void (*use_code_memory)(void *executable, void *writable, size_t size);
    void (*free_memory)(void);
    bool (*attach)(void);
    void (*detach)(void);
    uint64_t (*display_sequence)(void);
    bool (*display_copy)(void *destination, size_t capacity, qemu_ios_frame_info *info);
    void (*send_touch)(float x, float y, bool down);
    void (*send_button)(qemu_ios_button button, bool down);
    void (*set_paused)(bool paused);
} engine;

static const engine_symbol symbols[] = {
    {"qemu_init", (void **)&engine.init},
    {"qemu_main_loop", (void **)&engine.main_loop},
    {"qemu_cleanup", (void **)&engine.cleanup},
    {"qemu_system_shutdown_request", (void **)&engine.shutdown},
    {"qemu_ios_use_code_memory", (void **)&engine.use_code_memory},
    {"qemu_ios_free_memory", (void **)&engine.free_memory},
    {"qemu_ios_bridge_attach", (void **)&engine.attach},
    {"qemu_ios_bridge_detach", (void **)&engine.detach},
    {"qemu_ios_display_sequence", (void **)&engine.display_sequence},
    {"qemu_ios_display_copy", (void **)&engine.display_copy},
    {"qemu_ios_send_touch", (void **)&engine.send_touch},
    {"qemu_ios_send_button", (void **)&engine.send_button},
    {"qemu_ios_set_paused", (void **)&engine.set_paused},
};
static engine_library library = {
    .name = "IPodEngine", .symbols = symbols, .symbol_count = sizeof(symbols) / sizeof(symbols[0]),
};

enum { QEMU_SHUTDOWN_CAUSE_HOST_QMP_QUIT = 2 };
/* Secondary threads get 512 KiB on iOS, but this one is QEMU's main thread. */
enum { ENGINE_STACK_SIZE = 8 * 1024 * 1024 };

static atomic_int engine_state = QEMU_IOS_STATE_IDLE;
static char machine_argument[8 * 1024];
static char log_argument[1024];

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
    engine.init((int)(sizeof(arguments) / sizeof(arguments[0])) - 1, arguments);
    int status = 1;
    if (engine.attach()) {
        atomic_store(&engine_state, QEMU_IOS_STATE_RUNNING);
        status = engine.main_loop();
        engine.detach();
    }
    engine.cleanup(status);
    engine.free_memory();
    engine_return_code_memory();
    atomic_store(&engine_state, QEMU_IOS_STATE_FINISHED);
    return NULL;
}

static int fail(char *buffer, size_t capacity, const char *message) {
    engine_fail(buffer, capacity, "%s", message);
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

    /* That also makes sure that no other engine runs. */
    void *executable, *writable;
    if (!engine_take_code_memory(&executable, &writable, error_message, error_capacity)) {
        return -1;
    }
    int state = atomic_exchange(&engine_state, QEMU_IOS_STATE_STARTING);
    if (!engine_library_load(&library, error_message, error_capacity)) {
        atomic_store(&engine_state, state);
        engine_return_code_memory();
        return -1;
    }
    library.is_used = true;
    engine.use_code_memory(executable, writable, ENGINE_CODE_SIZE);

    pthread_t thread;
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, ENGINE_STACK_SIZE);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    int result = pthread_create(&thread, &attributes, engine_thread, NULL);
    pthread_attr_destroy(&attributes);
    if (result != 0) {
        atomic_store(&engine_state, state);
        engine_return_code_memory();
        return fail(error_message, error_capacity, "Could not create the QEMU thread.");
    }
    return 0;
}

static bool is_running(void) {
    return atomic_load(&engine_state) == QEMU_IOS_STATE_RUNNING;
}

void qemu_ios_request_stop(void) {
    if (is_running()) {
        engine.shutdown(QEMU_SHUTDOWN_CAUSE_HOST_QMP_QUIT);
    }
}

/* ---- what the app calls while it runs ---- */

uint64_t qemu_ios_display_sequence(void) {
    return is_running() ? engine.display_sequence() : 0;
}

bool qemu_ios_display_copy(void *destination, size_t capacity, qemu_ios_frame_info *info) {
    return is_running() && engine.display_copy(destination, capacity, info);
}

void qemu_ios_send_touch(float x, float y, bool down) {
    if (is_running()) {
        engine.send_touch(x, y, down);
    }
}

void qemu_ios_send_button(qemu_ios_button button, bool down) {
    if (is_running()) {
        engine.send_button(button, down);
    }
}

void qemu_ios_set_paused(bool paused) {
    if (is_running()) {
        engine.set_paused(paused);
    }
}
