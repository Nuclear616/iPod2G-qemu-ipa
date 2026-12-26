/*
 * Display and input bridge between the app and the linked QEMU engine.
 *
 * The implementation lives in engine/ios-bridge.c and is compiled inside the
 * QEMU tree. This header is deliberately free of QEMU types so that it can be
 * imported by Swift.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef QEMU_IOS_BRIDGE_H
#define QEMU_IOS_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Native iPod touch 2G panel size, used before the guest has drawn anything. */
#define QEMU_IOS_DISPLAY_WIDTH 320
#define QEMU_IOS_DISPLAY_HEIGHT 480

typedef enum {
    QEMU_IOS_BUTTON_HOME = 0,
    QEMU_IOS_BUTTON_POWER = 1,
    QEMU_IOS_BUTTON_VOLUME_UP = 2,
    QEMU_IOS_BUTTON_VOLUME_DOWN = 3,
} qemu_ios_button;

typedef struct {
    int32_t width;
    int32_t height;
    int32_t stride;    /* bytes per row, always width * 4 */
    uint64_t sequence; /* increases every time the picture changes */
} qemu_ios_frame_info;

/*
 * Lifecycle. Both must be called on the thread that called qemu_init(), after
 * qemu_init() and before qemu_cleanup() respectively.
 */
bool qemu_ios_bridge_attach(void);
void qemu_ios_bridge_detach(void);
/* After qemu_cleanup(): gives the memory of the guest back. */
void qemu_ios_free_memory(void);
/* Before qemu_init(): the memory for generated code, see EngineLibrary.h. */
void qemu_ios_use_code_memory(void *executable, void *writable, size_t size);

/*
 * Display. Safe to call from any thread at any time.
 *
 * qemu_ios_display_sequence() is a cheap "has anything changed" check; zero
 * means that no frame has been published yet. qemu_ios_display_copy() copies
 * the newest frame as 32-bit BGRX pixels and fails if there is no frame or if
 * the destination is too small; info is filled in either way.
 */
uint64_t qemu_ios_display_sequence(void);
bool qemu_ios_display_copy(void *destination, size_t capacity,
                           qemu_ios_frame_info *info);

/*
 * Input. Safe to call from any thread; events are queued and delivered in
 * order on QEMU's main loop. Touch coordinates are fractions of the panel,
 * with the origin in the top left corner.
 */
void qemu_ios_send_touch(float x, float y, bool down);
void qemu_ios_send_button(qemu_ios_button button, bool down);
void qemu_ios_set_paused(bool paused);

#ifdef __cplusplus
}
#endif

#endif
