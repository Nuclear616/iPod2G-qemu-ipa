/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "LightTouchEngine.h"

#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "EngineLibrary.h"
#include "QEMURuntime.h"

enum { ENGINE_STACK_SIZE = 8 * 1024 * 1024 };

/* What the framework exports. */
static struct {
    int (*main)(int argc, char **argv);
    const lighttouch_machine *(*device_info_at)(int index);
    void (*attach)(void (*callback)(void *), void *context);
    bool (*ready)(void);
    bool (*frame)(const void **pixels, int *width, int *height, uint64_t *serial);
    void (*touch)(int slot, int phase, double x, double y);
    void (*touch2)(int phase, double x, double y);
    void (*button)(int button, bool down);
    void (*pause)(void);
    void (*resume)(void);
    void (*quit)(void);
    void (*powerdown)(void);
    char *(*agent_report)(uint64_t *serial);
    uint64_t (*audio_start)(void);
    int (*audio_read)(uint64_t generation, void *buffer, int capacity, double *seconds);
    void (*use_code_memory)(void *executable, void *writable, size_t size);
    bool (*prepare_authority)(const char *path);
} engine;

static const engine_symbol symbols[] = {
    {"qemu_ios_main", (void **)&engine.main},
    {"qemu_ios_device_info_at", (void **)&engine.device_info_at},
    {"qemu_ios_ui_attach", (void **)&engine.attach},
    {"qemu_ios_ui_ready", (void **)&engine.ready},
    {"qemu_ios_ui_frame", (void **)&engine.frame},
    {"qemu_ios_ui_touch", (void **)&engine.touch},
    {"qemu_ios_ui_touch2", (void **)&engine.touch2},
    {"qemu_ios_ui_button", (void **)&engine.button},
    {"qemu_ios_ui_pause", (void **)&engine.pause},
    {"qemu_ios_ui_resume", (void **)&engine.resume},
    {"qemu_ios_ui_quit", (void **)&engine.quit},
    {"qemu_ios_ui_powerdown", (void **)&engine.powerdown},
    {"qemu_ios_agent_report", (void **)&engine.agent_report},
    {"qemu_ios_audio_capture_start", (void **)&engine.audio_start},
    {"qemu_ios_audio_capture_read", (void **)&engine.audio_read},
    {"qemu_ios_use_code_memory", (void **)&engine.use_code_memory},
    {"guest_tls_prepare", (void **)&engine.prepare_authority},
};
static engine_library library = {
    .name = "LightTouchEngine", .symbols = symbols, .symbol_count = sizeof(symbols) / sizeof(symbols[0]),
};

static atomic_int engine_state = QEMU_IOS_STATE_IDLE;
static int engine_argc;
static char **engine_argv;
/* Only the thread that reads the sound uses it. */
static uint64_t audio_generation;

static pthread_mutex_t library_lock = PTHREAD_MUTEX_INITIALIZER;

bool lighttouch_load(char *error_message, size_t error_capacity) {
    pthread_mutex_lock(&library_lock);
    /* What has run still knows its machines. */
    bool result = library.is_loaded || engine_library_load(&library, error_message, error_capacity);
    pthread_mutex_unlock(&library_lock);
    return result;
}

/* As lighttouch_load(), but for a start. */
static bool load_unused(char *error_message, size_t error_capacity) {
    pthread_mutex_lock(&library_lock);
    bool result = engine_library_load(&library, error_message, error_capacity);
    library.is_used = result || library.is_used;
    pthread_mutex_unlock(&library_lock);
    return result;
}

const lighttouch_machine *lighttouch_machine_at(int index) {
    return lighttouch_load(NULL, 0) ? engine.device_info_at(index) : NULL;
}

bool lighttouch_prepare_authority(const char *path) {
    return lighttouch_load(NULL, 0) && engine.prepare_authority(path);
}

int lighttouch_state(void) {
    return atomic_load(&engine_state);
}

static bool is_running(void) {
    return atomic_load(&engine_state) == QEMU_IOS_STATE_RUNNING && engine.ready();
}

/* The app looks for a new frame whenever its own screen refreshes. */
static void frame_is_ready(void *context) {
    (void)context;
}

static void *engine_thread(void *unused) {
    (void)unused;
    pthread_setname_np("Light Touch main loop");
    engine.attach(frame_is_ready, NULL);
    atomic_store(&engine_state, QEMU_IOS_STATE_RUNNING);
    engine.main(engine_argc, engine_argv);
    engine_return_code_memory();
    atomic_store(&engine_state, QEMU_IOS_STATE_FINISHED);
    return NULL;
}

int lighttouch_start(int argc, const char *const *argv, const char *log,
                     char *error_message, size_t error_capacity) {
    if (qemu_ios_jit_check() != QEMU_IOS_JIT_READY) {
        engine_fail(error_message, error_capacity, "Enable JIT for this app, then return here.");
        return -1;
    }
    /* That also makes sure that no other engine runs. */
    void *executable, *writable;
    if (!engine_take_code_memory(&executable, &writable, error_message, error_capacity)) {
        return -1;
    }
    int state = atomic_exchange(&engine_state, QEMU_IOS_STATE_STARTING);
    if (!load_unused(error_message, error_capacity)) {
        atomic_store(&engine_state, state);
        engine_return_code_memory();
        return -1;
    }
    engine.use_code_memory(executable, writable, ENGINE_CODE_SIZE);
    audio_generation = 0;

    /* What the last engine got stays, since it may still look at it. */
    engine_argc = argc;
    engine_argv = calloc((size_t)argc + 1, sizeof(*engine_argv));
    for (int i = 0; engine_argv && i < argc; i++) {
        engine_argv[i] = strdup(argv[i]);
    }
    /* The engine explains on the standard error why it exits. */
    int file = open(log, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (file >= 0) {
        dup2(file, STDOUT_FILENO);
        dup2(file, STDERR_FILENO);
        close(file);
        setvbuf(stdout, NULL, _IOLBF, 0);
    }
    /* iPhone OS 3 does not start without this, see BootRecipe.iPod in Light Touch. */
    setenv("IT_TVOUT_READY", "1", 1);
    /* The name of the Wi-Fi network. The devices know it from when they were set up. */
    setenv("IT_WIFI_SSID", "QEMU", 1);

    pthread_t thread;
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, ENGINE_STACK_SIZE);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    int result = engine_argv ? pthread_create(&thread, &attributes, engine_thread, NULL) : -1;
    pthread_attr_destroy(&attributes);
    if (result != 0) {
        atomic_store(&engine_state, state);
        engine_return_code_memory();
        engine_fail(error_message, error_capacity, "Could not create the thread of the emulator.");
        return -1;
    }
    return 0;
}

void lighttouch_request_stop(void) {
    if (is_running()) {
        engine.quit();
    }
}

void lighttouch_request_powerdown(void) {
    if (is_running()) {
        engine.powerdown();
    }
}

bool lighttouch_has_home_screen(void) {
    /* It only answers if something has changed since the report with this number. */
    uint64_t serial = 0;
    char *report = is_running() ? engine.agent_report(&serial) : NULL;
    const char *line = report ? strstr(report, "\nspringboard ") : NULL;
    bool result = line && atoi(line + strlen("\nspringboard ")) > 0;
    free(report);
    return result;
}

bool lighttouch_copy_frame(void *destination, size_t capacity, qemu_ios_frame_info *info) {
    const void *pixels = NULL;
    int width = 0, height = 0;
    uint64_t serial = info->sequence;
    if (!is_running() || !engine.frame(&pixels, &width, &height, &serial) || width <= 0 || height <= 0) {
        return false;
    }
    info->width = width;
    info->height = height;
    info->stride = width * 4;
    size_t size = (size_t)info->stride * (size_t)height;
    if (size > capacity) {
        return false;
    }
    /* The engine keeps a few frames, so it does not overwrite this one meanwhile. */
    memcpy(destination, pixels, size);
    info->sequence = serial;
    return true;
}

void lighttouch_send_touch(int finger, lighttouch_touch_phase phase, double x, double y) {
    if (!is_running()) {
        return;
    }
    if (finger == 0) {
        engine.touch(0, phase, x, y);
    } else {
        engine.touch2(phase, x, y);
    }
}

void lighttouch_send_button(qemu_ios_button button, bool down) {
    if (is_running()) {
        engine.button(button, down);
    }
}

void lighttouch_set_paused(bool paused) {
    if (is_running()) {
        paused ? engine.pause() : engine.resume();
    }
}

int lighttouch_read_audio(void *buffer, int capacity) {
    if (!is_running()) {
        return 0;
    }
    if (!audio_generation) {
        audio_generation = engine.audio_start();
    }
    double seconds = 0;
    int count = audio_generation ? engine.audio_read(audio_generation, buffer, capacity, &seconds) : 0;
    if (count < 0) {
        audio_generation = 0; /* It has expired, so the next call starts again. */
        return 0;
    }
    return count;
}
