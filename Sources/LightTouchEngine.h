/*
 * Light Touch's emulator, which is a framework of its own in this app. It is loaded only when a device needs
 * it, because both it and the engine that is linked into the app contain QEMU.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef LIGHTTOUCH_ENGINE_H
#define LIGHTTOUCH_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "QEMUBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The same as QemuIosDeviceInfo in the engine's contrib/ios-app/qemu-ios-ui.h. */
typedef struct {
    const char *machine;
    const char *board;
    int screen_width;
    int screen_height;
    int screen_scale;
    int default_orientation;
    bool has_cellular;
    bool has_usb_host;
    bool has_compass;
    bool has_usb_charger;
    int panel_min;
    int panel_max_width;
    int panel_max_height;
    int panel_width_step;
    int panel_max_pixels;
} lighttouch_machine;

typedef enum {
    LIGHTTOUCH_TOUCH_BEGAN = 0,
    LIGHTTOUCH_TOUCH_MOVED = 1,
    LIGHTTOUCH_TOUCH_ENDED = 2,
} lighttouch_touch_phase;

/* Loads the framework, unless it already is. */
bool lighttouch_load(char *error_message, size_t error_capacity);
/* The index-th machine that it emulates, or NULL after the last one. */
const lighttouch_machine *lighttouch_machine_at(int index);

/*
 * Starts it with these arguments on a thread of its own. It works only once per process, see
 * qemu_ios_engine_state in QEMURuntime.h. What the engine prints goes to the file at log.
 */
int lighttouch_start(int argc, const char *const *argv, const char *log,
                     char *error_message, size_t error_capacity);
/* A qemu_ios_engine_state */
int lighttouch_state(void);
void lighttouch_request_stop(void);

/* The rest is safe to call from any thread, and does nothing unless the engine runs. */

/* As qemu_ios_display_copy(), but fails as well if the frame is the one that info has the sequence of. */
bool lighttouch_copy_frame(void *destination, size_t capacity, qemu_ios_frame_info *info);
/* finger is 0 or 1. The coordinates are fractions of the panel, with the origin in the top left corner. */
void lighttouch_send_touch(int finger, lighttouch_touch_phase phase, double x, double y);
void lighttouch_send_button(qemu_ios_button button, bool down);
void lighttouch_set_paused(bool paused);

/* What the guest plays: 16-bit stereo at 44100 Hz. Returns the bytes that were read, or 0. */
enum { LIGHTTOUCH_AUDIO_PACKET = 16384 };
int lighttouch_read_audio(void *buffer, int capacity);

#ifdef __cplusplus
}
#endif

#endif
