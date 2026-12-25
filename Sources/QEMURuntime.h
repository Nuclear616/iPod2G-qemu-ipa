#ifndef QEMU_IOS_RUNTIME_H
#define QEMU_IOS_RUNTIME_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

bool qemu_ios_runtime_available(void);
bool qemu_ios_jit_available(void);
bool qemu_ios_stikjit_requires_universal(void);
bool qemu_ios_stikjit_debugger_attached(void);
void *JIT26PrepareRegion(void *address, size_t length);
void JIT26Detach(void);
void qemu_ios_ipod_touch_home_button(bool pressed);
int qemu_ios_start(const char *bootrom_path, const char *nand_path, const char *nor_path,
                   char *error_message, unsigned long error_capacity);
int qemu_ios_stop(char *error_message, unsigned long error_capacity);

#ifdef __cplusplus
}
#endif

#endif
