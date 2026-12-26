/*
 * Lets this device pair with the app, as it would with a computer.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef PAIRING_HOST_H
#define PAIRING_HOST_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Called with NULL when the Settings app can find this one, and with the code that the user has to enter there. */
typedef void (*pairing_host_callback)(const char *code, void *context);

/*
 * Waits until the user has paired the device, which Settings offers since iOS 27, and returns the file that proves it.
 * The caller frees that. Without one, there is a message, or an empty one after pairing_host_stop(). Only one at a time.
 */
uint8_t *pairing_host_run(const char *name, double seconds, pairing_host_callback callback, void *context,
                          size_t *length, char *error_message, size_t error_capacity);
/* From any thread */
void pairing_host_stop(void);

#ifdef __cplusplus
}
#endif

#endif
