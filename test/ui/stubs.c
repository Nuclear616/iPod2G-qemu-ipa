/* Stands in for Sources/QEMURuntime.c, Sources/JIT.c, Sources/PairingHost.m and the engines, which only exist for real devices. */
#include "EngineLibrary.h"
#include "QEMURuntime.h"

#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

/* See Setup.swift and Helper.swift. */
void ui_test_setup(void *context);
void ui_test_helper(void *context);

__attribute__((constructor)) static void begin(void) {
    if (getenv("UI_TEST_SETUP")) {
        dispatch_async_f(dispatch_get_main_queue(), NULL, ui_test_setup);
    } else if (getenv("UI_TEST_HELPER")) {
        dispatch_async_f(dispatch_get_main_queue(), NULL, ui_test_helper);
    }
}

qemu_ios_jit_status qemu_ios_jit_check(void) {
    return getenv("UI_TEST_JIT") ? QEMU_IOS_JIT_READY : QEMU_IOS_JIT_NOT_ENABLED;
}

bool qemu_ios_jit_claim(void) { return true; }
bool qemu_ios_jit_is_allowed(void) { return true; }

/* Shows a code, and waits like the real one. */
static atomic_bool pairing_is_stopped;

uint8_t *pairing_host_run(const char *name, double seconds, pairing_host_callback callback, void *context,
                          size_t *length, char *error_message, size_t error_capacity) {
    callback(NULL, context);
    if (getenv("UI_TEST_CODE")) {
        callback("012345", context);
    }
    while (!atomic_load(&pairing_is_stopped)) {
        usleep(100000);
    }
    return NULL;
}

void pairing_host_stop(void) { atomic_store(&pairing_is_stopped, true); }

bool engine_take_code_memory(void **executable, void **writable, char *error_message, size_t error_capacity) {
    return engine_fail(error_message, error_capacity, "The simulator has no engine.");
}

void engine_return_code_memory(void) {}

int qemu_ios_start(qemu_ios_paths paths, char *error_message, size_t error_capacity) {
    snprintf(error_message, error_capacity, "The simulator has no engine.");
    return -1;
}

qemu_ios_engine_state qemu_ios_state(void) { return QEMU_IOS_STATE_IDLE; }
void qemu_ios_request_stop(void) {}
uint64_t qemu_ios_display_sequence(void) { return 0; }
bool qemu_ios_display_copy(void *destination, size_t capacity, qemu_ios_frame_info *info) { return false; }
void qemu_ios_send_touch(float x, float y, bool down) {}
void qemu_ios_send_button(qemu_ios_button button, bool down) {}
void qemu_ios_set_paused(bool paused) {}
