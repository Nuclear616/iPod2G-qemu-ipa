/* Engine lifecycle and JIT checks. Also serves as the Swift bridging header. */
#ifndef QEMU_IOS_RUNTIME_H
#define QEMU_IOS_RUNTIME_H

#include <stdbool.h>
#include <stddef.h>

#include "LightTouchEngine.h"
#include "NANDArchive.h"
#include "PairingHost.h"
#include "QEMUBridge.h"
#ifdef __OBJC__
#include "HelperLauncher.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    QEMU_IOS_STATE_IDLE = 0,
    QEMU_IOS_STATE_STARTING = 1,
    QEMU_IOS_STATE_RUNNING = 2,
    /* It ended, and can be started again. */
    QEMU_IOS_STATE_FINISHED = 3,
} qemu_ios_engine_state;

typedef enum {
    QEMU_IOS_JIT_READY = 0,
    /* No debugger has enabled JIT for this process. */
    QEMU_IOS_JIT_NOT_ENABLED = 1,
    /* iOS 26+: JIT was enabled, but nothing is attached to prepare memory. */
    QEMU_IOS_JIT_HELPER_DETACHED = 2,
    /* JIT is enabled, but iOS still refuses executable memory. */
    QEMU_IOS_JIT_REFUSED = 3,
    /* iOS 26+: a debugger is attached, and could prepare memory. */
    QEMU_IOS_JIT_HELPER_ATTACHED = 4,
} qemu_ios_jit_status;

qemu_ios_jit_status qemu_ios_jit_check(void);
/* Whether the app was signed in a way that lets a debugger attach to it, with the entitlement get-task-allow */
bool qemu_ios_jit_is_allowed(void);
/*
 * Gets the memory that the emulators need. From then on, JIT is ready for as long as the app runs, even without the
 * debugger. If one is attached that does not know what the app asks of it, the app ends here.
 */
bool qemu_ios_jit_claim(void);
qemu_ios_engine_state qemu_ios_state(void);

typedef struct {
    const char *bootrom;
    const char *nand;
    const char *nor;
    /* The images are not modified. What the guest saves goes to this file. */
    const char *changes;
    const char *log;
    /* Tar archives, separated by colons, to unpack in the guest once. New ones need new names. */
    const char *install;
    /* For secure connections: the roots to trust, and a private file which gets created. */
    const char *roots;
    const char *authority;
} qemu_ios_paths;

int qemu_ios_start(qemu_ios_paths paths, char *error_message, size_t error_capacity);
/* Asks the machine to stop; the state becomes FINISHED once it has. */
void qemu_ios_request_stop(void);

#ifdef __cplusplus
}
#endif

#endif
