/* Unpacks the published NAND image, a zip archive with a small file for each page. */
#ifndef NAND_ARCHIVE_H
#define NAND_ARCHIVE_H

#include <stdbool.h>
#include <stddef.h>

/* Gets called now and then with a fraction from 0 to 1. Returning false cancels. */
typedef bool (*nand_archive_progress)(double fraction, void *context);

/*
 * Creates the folder and the folders cs0 to cs3 in it. Any other files in the archive,
 * and any with a wrong checksum, are errors. Returns 0, or -1 with a message.
 */
int nand_archive_unpack(const char *archive, const char *folder, nand_archive_progress progress,
                        void *context, char *error_message, size_t error_capacity);

#endif
