#include "CFiles.h"
#include <arm_acle.h>
#include <arm_neon.h>
#include <errno.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

static const char *take(const char *at, const attribute_set_t *has, files_entry *e, uint32_t *error) {
    // In the order getattrlistbulk(2) packs them.
    if (has->commonattr & ATTR_CMN_ERROR) { memcpy(error, at, 4); at += 4; }
    if (has->commonattr & ATTR_CMN_NAME) {
        attrreference_t ref; memcpy(&ref, at, sizeof ref);
        e->name = at + ref.attr_dataoffset; e->length = ref.attr_length ? ref.attr_length - 1 : 0; at += sizeof ref;
    }
    if (has->commonattr & ATTR_CMN_OBJTYPE) { uint32_t t; memcpy(&t, at, 4); e->type = (uint8_t)t; at += 4; }
    if (has->commonattr & ATTR_CMN_MODTIME) { struct timespec t; memcpy(&t, at, sizeof t); e->modified = t.tv_sec; e->nanoseconds = t.tv_nsec; at += sizeof t; }
    if (has->dirattr & ATTR_DIR_MOUNTSTATUS) { uint32_t m; memcpy(&m, at, 4); e->mount = (m & DIR_MNTSTATUS_MNTPOINT) != 0; at += 4; }
    if (has->fileattr & ATTR_FILE_DATALENGTH) { off_t s; memcpy(&s, at, sizeof s); e->size = s; at += sizeof s; }
    return at;
}

static struct attrlist wanted(void) {
    return (struct attrlist){.bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME,
        .dirattr = ATTR_DIR_MOUNTSTATUS, .fileattr = ATTR_FILE_DATALENGTH};
}

int files_list(int folder, void *buffer, size_t size, files_entry *out, int max) {
    struct attrlist want = wanted();
    (void)max;  // the buffer is sized so that it can't hold more than `max` (each takes at least 64 bytes)
    int count = getattrlistbulk(folder, &want, buffer, size, 0);
    if (count <= 0) return count;
    const char *at = buffer;
    int kept = 0;
    for (int i = 0; i < count; i++) {
        uint32_t length; memcpy(&length, at, 4);
        attribute_set_t has; memcpy(&has, at + 4, sizeof has);
        files_entry e = {0}; uint32_t error = 0;
        take(at + 4 + sizeof has, &has, &e, &error);
        if (e.name && e.length && kept < max) out[kept++] = e;
        at += length;
    }
    // Every entry of a full buffer was unreadable: not the end yet.
    return kept ? kept : files_list(folder, buffer, size, out, max);
}

int files_look(const char *path, files_entry *out, char *name) {
    struct attrlist want = wanted();
    want.commonattr &= ~(attrgroup_t)ATTR_CMN_ERROR;
    char buffer[2048] __attribute__((aligned(8)));
    if (getattrlist(path, &want, buffer, sizeof buffer, FSOPT_NOFOLLOW)) return -1;
    attribute_set_t has; memcpy(&has, buffer + 4, sizeof has);
    files_entry e = {0}; uint32_t error = 0;
    take(buffer + 4 + sizeof has, &has, &e, &error);
    if (!e.name || e.length >= 1024) return -1;
    memcpy(name, e.name, e.length); name[e.length] = 0;
    e.name = name; *out = e;
    return 0;
}

static inline uint8_t loose(uint8_t c) { return c >= 'a' && c <= 'z' ? 0x20 : 0; }

size_t files_find(const uint8_t *text, size_t from, size_t to, const uint8_t *find, size_t k, uint32_t *out, size_t max, size_t *next) {
    size_t found = 0, i = from;
    // A letter's bit 0x20 is its case, so OR-ing it in makes both cases one, and no other byte becomes a letter.
    uint8_t fm = loose(find[0]), lm = loose(find[k - 1]);
    uint8x16_t f = vdupq_n_u8(find[0]), l = vdupq_n_u8(find[k - 1]), fo = vdupq_n_u8(fm), lo = vdupq_n_u8(lm);
    const uint8x16_t bit = {1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128};
    while (i < to) {
        if (max - found < 64) break;
        uint8x16_t m[4];
        for (int j = 0; j < 4; j++) {
            uint8x16_t a = vorrq_u8(vld1q_u8(text + i + 16 * j), fo), b = vorrq_u8(vld1q_u8(text + i + 16 * j + k - 1), lo);
            m[j] = vandq_u8(vceqq_u8(a, f), vceqq_u8(b, l));
        }
        uint8x16_t any = vorrq_u8(vorrq_u8(m[0], m[1]), vorrq_u8(m[2], m[3]));
        if (vmaxvq_u32(vreinterpretq_u32_u8(any))) {
            uint8x16_t p = vpaddq_u8(vandq_u8(m[0], bit), vandq_u8(m[1], bit)), q = vpaddq_u8(vandq_u8(m[2], bit), vandq_u8(m[3], bit));
            p = vpaddq_u8(p, q); p = vpaddq_u8(p, p);
            uint64_t bits = vgetq_lane_u64(vreinterpretq_u64_u8(p), 0);
            while (bits) {
                size_t at = i + (size_t)__builtin_ctzll(bits); bits &= bits - 1;
                if (at >= to) break;
                size_t j = 1;
                while (j + 1 < k && (text[at + j] | loose(find[j])) == find[j]) j++;
                if (j + 1 >= k) out[found++] = (uint32_t)at;
            }
        }
        i += 64;
    }
    *next = i < to ? i : to;
    return found;
}

uint32_t files_sum(uint32_t sum, const void *bytes, size_t count) {
    const uint8_t *p = bytes;
    while (count >= 8) { uint64_t v; memcpy(&v, p, 8); sum = __crc32cd(sum, v); p += 8; count -= 8; }
    while (count--) sum = __crc32cb(sum, *p++);
    return sum;
}

static const uint8_t folded[256] = {
#define R(n) n, n + 1, n + 2, n + 3, n + 4, n + 5, n + 6, n + 7
#define L(n) (n) + 32, (n) + 33, (n) + 34, (n) + 35, (n) + 36, (n) + 37, (n) + 38, (n) + 39
    R(0), 8, 32, 32, 32, 32, 32, 14, 15, R(16), R(24), R(32), R(40), R(48), R(56), 64, 97, 98, 99, 100, 101, 102, 103, L(72), L(80),
    120, 121, 122, 91, 92, 93, 94, 95, R(96), R(104), R(112), R(120), R(128), R(136), R(144), R(152), R(160), R(168), R(176), R(184),
    R(192), R(200), R(208), R(216), R(224), R(232), R(240), R(248)};

void files_fold(const uint8_t *text, size_t count, uint8_t *out) {
    for (size_t i = 0; i < count; i++) out[i] = folded[text[i]];
}

size_t files_trigrams(const uint8_t *text, size_t count, uint64_t *seen, uint32_t *out) {
    if (count < 3) return 0;
    size_t kinds = 0;
    uint32_t t = (uint32_t)folded[text[0]] << 8 | folded[text[1]];
    for (size_t i = 2; i < count; i++) {
        t = (t << 8 | folded[text[i]]) & 0xFFFFFF;
        uint64_t bit = 1ull << (t & 63), had = seen[t >> 6];
        out[kinds] = t; kinds += !(had & bit); seen[t >> 6] = had | bit;
    }
    for (size_t i = 0; i < kinds; i++) seen[out[i] >> 6] = 0;
    return kinds;
}
