#include "NANDArchive.h"

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#define END_SIZE        22
#define ENTRY_SIZE      46
#define LOCAL_SIZE      30
#define MAX_COMMENT     65535
#define MAX_FILE_SIZE   65536
#define METHOD_STORED   0
#define METHOD_DEFLATED 8

static uint32_t get16(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8; }
static uint32_t get32(const uint8_t *p) { return get16(p) | get16(p + 2) << 16; }

static int fail(char *message, size_t capacity, const char *format, ...)
{
    va_list arguments;

    if (message && capacity) {
        va_start(arguments, format);
        vsnprintf(message, capacity, format, arguments);
        va_end(arguments);
    }
    return -1;
}

/* Turns a name like nand/cs0/12.page into a chip and a page */
static bool parse_name(const char *name, unsigned length, unsigned *chip, unsigned *page)
{
    static const char start[] = "nand/cs", end[] = ".page";
    const unsigned start_length = sizeof(start) - 1, end_length = sizeof(end) - 1;
    unsigned i = start_length + 2, digits;

    if (length < i + 1 + end_length || memcmp(name, start, start_length) ||
        name[start_length] < '0' || name[start_length] > '3' || name[start_length + 1] != '/' ||
        memcmp(name + length - end_length, end, end_length)) {
        return false;
    }
    *chip = name[start_length] - '0';
    digits = length - end_length - i;
    if (digits > 8) {
        return false;
    }
    for (*page = 0; digits; digits--, i++) {
        if (name[i] < '0' || name[i] > '9') {
            return false;
        }
        *page = *page * 10 + (name[i] - '0');
    }
    return true;
}

static bool write_page(const char *path, const uint8_t *data, size_t size)
{
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    bool ok;

    if (fd < 0) {
        return false;
    }
    ok = write(fd, data, size) == (ssize_t)size;
    return close(fd) == 0 && ok;
}

static bool make_folder(const char *path)
{
    return mkdir(path, 0755) == 0 || errno == EEXIST;
}

static int unpack(const uint8_t *zip, size_t size, const char *folder,
                  nand_archive_progress progress, void *context, char *message, size_t capacity)
{
    static const char damaged[] = "The NAND archive is damaged.";
    uint8_t *buffer;
    const uint8_t *end = NULL, *entry;
    size_t path_size = strlen(folder) + 32, offset, remaining;
    char *path = malloc(path_size);
    unsigned count, i, pages = 0;
    z_stream stream = { 0 };
    int result = -1;

    buffer = malloc(MAX_FILE_SIZE);
    if (!path || !buffer || inflateInit2(&stream, -MAX_WBITS) != Z_OK) {
        free(path);
        free(buffer);
        return fail(message, capacity, "Not enough memory.");
    }

    for (offset = size; size >= END_SIZE && offset + MAX_COMMENT >= size && offset-- >= END_SIZE;) {
        const uint8_t *p = zip + offset + 1 - END_SIZE;

        if (!memcmp(p, "PK\5\6", 4)) {
            end = p;
            break;
        }
    }
    if (!end) {
        fail(message, capacity, damaged);
        goto out;
    }
    count = get16(end + 10);
    offset = get32(end + 16);
    if (count == 0xffff || offset == 0xffffffff) {
        /* The numbers are too large for this record. A locator before it leads to another. */
        const uint8_t *locator = end - 20;
        uint64_t record;

        if (end - zip < 20 || memcmp(locator, "PK\6\7", 4)) {
            fail(message, capacity, damaged);
            goto out;
        }
        record = get32(locator + 8) | (uint64_t)get32(locator + 12) << 32;
        if (record > size || size - record < 56 || memcmp(zip + record, "PK\6\6", 4) ||
            get32(zip + record + 36) || get32(zip + record + 52)) {
            fail(message, capacity, damaged);
            goto out;
        }
        count = get32(zip + record + 32);
        offset = get32(zip + record + 48);
    }
    if (offset > size) {
        fail(message, capacity, damaged);
        goto out;
    }

    if (!make_folder(folder)) {
        fail(message, capacity, "Could not create the NAND folder: %s", strerror(errno));
        goto out;
    }
    for (i = 0; i < 4; i++) {
        snprintf(path, path_size, "%s/cs%u", folder, i);
        if (!make_folder(path)) {
            fail(message, capacity, "Could not create the NAND folder: %s", strerror(errno));
            goto out;
        }
    }

    entry = zip + offset;
    remaining = size - offset;
    for (i = 0; i < count; i++) {
        uint32_t method, checksum, packed_size, file_size, local, name_length, entry_size;
        const uint8_t *data;
        unsigned chip, page;

        if (remaining < ENTRY_SIZE || memcmp(entry, "PK\1\2", 4)) {
            fail(message, capacity, damaged);
            goto out;
        }
        method = get16(entry + 10);
        checksum = get32(entry + 16);
        packed_size = get32(entry + 20);
        file_size = get32(entry + 24);
        name_length = get16(entry + 28);
        local = get32(entry + 42);
        entry_size = ENTRY_SIZE + name_length + get16(entry + 30) + get16(entry + 32);
        if (remaining < entry_size || !name_length) {
            fail(message, capacity, damaged);
            goto out;
        }
        if (entry[ENTRY_SIZE + name_length - 1] != '/') {
            if (!parse_name((const char *)entry + ENTRY_SIZE, name_length, &chip, &page)) {
                fail(message, capacity, "This is not an archive with a NAND image.");
                goto out;
            }
            if (local > size || size - local < LOCAL_SIZE || memcmp(zip + local, "PK\3\4", 4) ||
                file_size > MAX_FILE_SIZE) {
                fail(message, capacity, damaged);
                goto out;
            }
            offset = (size_t)local + LOCAL_SIZE + get16(zip + local + 26) + get16(zip + local + 28);
            if (offset > size || packed_size > size - offset) {
                fail(message, capacity, damaged);
                goto out;
            }
            data = zip + offset;
            if (method == METHOD_DEFLATED) {
                inflateReset(&stream);
                stream.next_in = (Bytef *)data;
                stream.avail_in = packed_size;
                stream.next_out = buffer;
                stream.avail_out = MAX_FILE_SIZE;
                if (inflate(&stream, Z_FINISH) != Z_STREAM_END || stream.total_out != file_size) {
                    fail(message, capacity, damaged);
                    goto out;
                }
                data = buffer;
            } else if (method != METHOD_STORED || packed_size != file_size) {
                fail(message, capacity, damaged);
                goto out;
            }
            if (crc32(0, data, file_size) != checksum) {
                fail(message, capacity, damaged);
                goto out;
            }
            snprintf(path, path_size, "%s/cs%u/%u.page", folder, chip, page);
            if (!write_page(path, data, file_size)) {
                fail(message, capacity, "Could not write the NAND image: %s", strerror(errno));
                goto out;
            }
            pages++;
        }
        entry += entry_size;
        remaining -= entry_size;
        if (progress && i % 256 == 0 && !progress((double)i / count, context)) {
            fail(message, capacity, "Cancelled.");
            goto out;
        }
    }
    if (!pages) {
        fail(message, capacity, "This is not an archive with a NAND image.");
        goto out;
    }
    result = 0;
out:
    inflateEnd(&stream);
    free(buffer);
    free(path);
    return result;
}

int nand_archive_unpack(const char *archive, const char *folder, nand_archive_progress progress,
                        void *context, char *error_message, size_t error_capacity)
{
    int fd = open(archive, O_RDONLY), result;
    struct stat info;
    void *zip = MAP_FAILED;

    if (fd >= 0 && fstat(fd, &info) == 0 && info.st_size > 0) {
        zip = mmap(NULL, info.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    }
    if (fd >= 0) {
        close(fd);
    }
    if (zip == MAP_FAILED) {
        return fail(error_message, error_capacity, "Could not open the NAND archive.");
    }
    result = unpack(zip, info.st_size, folder, progress, context, error_message, error_capacity);
    munmap(zip, info.st_size);
    return result;
}
