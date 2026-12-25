#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// What a folder holds, read many at a time: one system call answers for hundreds of files, where fts asks for each.
typedef struct {
    const char *name;       // in the buffer given, ends with a zero
    uint32_t length;
    uint8_t type;           // VREG 1, VDIR 2, VLNK 5
    bool mount;             // another disk begins here
    int64_t modified;       // seconds since 1970
    int64_t nanoseconds;
    int64_t size;
} files_entry;

/// The next entries of an open folder. 0 at the end, -1 when it can't be read (errno says why).
int files_list(int folder, void *buffer, size_t size, files_entry *out, int max);

/// What is at a path now, as it is written on the disk ("Notes" where "notes" was asked for on a disk that ignores case).
/// 0, or -1 when nothing is there. `name` needs 1,024 bytes.
int files_look(const char *path, files_entry *out, char *name);

/// Places in `text` where `find` is, letters in either case (`find` is lower case). Looks at starts in [from, to), and
/// `text` must be readable for 64 bytes after `to + length`. Stops when `out` is full; `*next` is where to go on.
size_t files_find(const uint8_t *text, size_t from, size_t to, const uint8_t *find, size_t length, uint32_t *out, size_t max, size_t *next);

/// A checksum (CRC-32C) of a file's bytes, by the processor's own instruction.
uint32_t files_sum(uint32_t sum, const void *bytes, size_t count);

/// Three bytes at a time, folded, each kind once: `seen` has a bit for each of 2^24 and comes back empty.
size_t files_trigrams(const uint8_t *text, size_t count, uint64_t *seen, uint32_t *out);

/// Letters in lower case and every kind of space one space, the same length.
void files_fold(const uint8_t *text, size_t count, uint8_t *out);
