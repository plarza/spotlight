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
    int64_t touched;        // when anything of it last changed, what is noted beside it too; seconds since 1970
} files_entry;

/// The next entries of an open folder. 0 at the end, -1 when it can't be read (errno says why).
int files_list(int folder, void *buffer, size_t size, files_entry *out, int max);

/// What is at a path now, as it is written on the disk ("Notes" where "notes" was asked for on a disk that ignores case).
/// 0, or -1 when nothing is there. `name` needs 1,024 bytes.
int files_look(const char *path, files_entry *out, char *name);

/// When it was last opened, as macOS notes it beside the file for whoever opens one through it: seconds since 1970, 0 if never.
int64_t files_opened(const char *path);

/// Whether a word starts here: after what is no letter or digit, at a capital after a small letter, and between letters and digits.
bool files_starts(const uint8_t *name, size_t at);

/// Where each letter stands in what was typed (lower case, 2 to 62 letters; false for others), a bit for each place, in `has`, of 256.
bool files_places(const uint8_t *find, size_t length, uint64_t *has);

/// Whether a word of a name starts with what was typed, or what is one slip from it: a letter wrong, missing, too many, or two
/// swapped. Where that word starts, or -1.
int files_near(const uint8_t *name, size_t count, const uint64_t *has, size_t length);

/// The names from `from` up to `to` that are near what was typed, by their number, in `out`. Stops when that is full; `*next` is where to go on.
size_t files_near_find(const uint8_t *text, const uint32_t *starts, size_t from, size_t to, const uint64_t *has, size_t length, uint32_t *out, size_t max, size_t *next);

/// Places in `text` where `find` is, letters in either case (`find` is lower case). Looks at starts in [from, to), and
/// `text` must be readable for 64 bytes after `to + length`. Stops when `out` is full; `*next` is where to go on.
size_t files_find(const uint8_t *text, size_t from, size_t to, const uint8_t *find, size_t length, uint32_t *out, size_t max, size_t *next);

/// A checksum (CRC-32C) of a file's bytes, by the processor's own instruction.
uint32_t files_sum(uint32_t sum, const void *bytes, size_t count);

/// Three bytes at a time, folded, each kind once: `seen` has a bit for each of 2^24 and comes back empty.
size_t files_trigrams(const uint8_t *text, size_t count, uint64_t *seen, uint32_t *out);

/// Letters in lower case and every kind of space one space, the same length.
void files_fold(const uint8_t *text, size_t count, uint8_t *out);
