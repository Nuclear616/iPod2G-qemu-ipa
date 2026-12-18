#ifndef QEMU_IOS_RUNTIME_H
#define QEMU_IOS_RUNTIME_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

bool qemu_ios_runtime_available(void);
int qemu_ios_start(const char *bootrom_path, const char *nand_path, const char *nor_path,
                   char *error_message, unsigned long error_capacity);
int qemu_ios_stop(char *error_message, unsigned long error_capacity);

#ifdef __cplusplus
}
#endif

#endif
