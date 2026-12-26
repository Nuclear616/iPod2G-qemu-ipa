/* Stands in for Sources/QEMURuntime.c, Sources/JIT.c and the engines, which only exist for real devices. */
#include "EngineLibrary.h"
#include "QEMURuntime.h"

#include <dispatch/dispatch.h>
#include <stdio.h>
#include <stdlib.h>

/* See Setup.swift. */
void ui_test_setup(void *context);

__attribute__((constructor)) static void begin(void) {
    if (getenv("UI_TEST_SETUP")) {
        dispatch_async_f(dispatch_get_main_queue(), NULL, ui_test_setup);
    }
}

qemu_ios_jit_status qemu_ios_jit_check(void) {
    return getenv("UI_TEST_JIT") ? QEMU_IOS_JIT_READY : QEMU_IOS_JIT_NOT_ENABLED;
}

bool qemu_ios_jit_claim(void) { return true; }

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
