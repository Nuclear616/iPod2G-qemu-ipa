/*
 * What both emulators in this app need from it: a copy of themselves that has not run yet, and memory for the
 * code that they generate.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef ENGINE_LIBRARY_H
#define ENGINE_LIBRARY_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    const char *name;
    void **function;
} engine_symbol;

typedef struct {
    const char *name;
    const engine_symbol *symbols;
    size_t symbol_count;
    bool is_loaded;
    bool is_used;
    unsigned used_count; /* How many files of it have been tried */
} engine_library;

/*
 * Loads the framework of this name, unless it already is, and looks its functions up. QEMU cannot be initialized
 * twice. So after is_used got set, this loads another copy of it, which has variables of its own.
 */
bool engine_library_load(engine_library *library, char *error_message, size_t error_capacity);

/* Room for generated code. A direct jump on ARM reaches this far. */
enum { ENGINE_CODE_SIZE = 128 * 1024 * 1024 };

/*
 * Memory that is mapped twice, once to be executed and once to be written. All engines use the same, one after
 * the other: since iOS 26, only a debugger can make memory executable, and that one leaves after the first time.
 * Taking it fails while another engine has it.
 */
bool engine_take_code_memory(void **executable, void **writable, char *error_message, size_t error_capacity);
void engine_return_code_memory(void);

/* Writes the message, and returns false. */
bool engine_fail(char *error_message, size_t error_capacity, const char *format, ...)
    __attribute__((format(printf, 3, 4)));

#endif
