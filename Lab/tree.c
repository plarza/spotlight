// Makes an invented home folder: `tree <folder> <files> [seed]`. The same seed makes the same names, sizes and
// times. Folders like a person's (documents, photos, projects), some the index must leave out, 2% of names not ASCII,
// one file in 16 holding text. Nothing in it comes from a real disk.
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static uint64_t state;
static uint64_t next(void) { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state; }
static unsigned below(unsigned n) { return (unsigned)(next() % n); }

static const char *words[] = {
    "harbour", "tide", "invoice", "report", "summary", "budget", "letter", "draft", "final", "notes", "meeting", "plan", "garden",
    "kitchen", "recipe", "bread", "travel", "tokyo", "lisbon", "ticket", "receipt", "contract", "lease", "photo", "scan", "poster",
    "logo", "banner", "design", "sketch", "icon", "main", "index", "utils", "helper", "server", "client", "model", "view", "table",
    "button", "layout", "theme", "color", "parser", "lexer", "token", "stream", "buffer", "cache", "queue", "worker", "thread",
    "config", "settings", "readme", "license", "changelog", "test", "bench", "sample", "example", "lesson", "chapter", "essay",
    "thesis", "reference", "manual", "guide", "song", "album", "cover", "mix", "master", "track", "chart", "data", "export",
    "import", "backup", "archive", "old", "new", "copy", "wedding", "birthday", "summer", "winter", "ocean", "mountain", "river",
    "bridge", "station", "museum", "coffee", "market", "house", "window", "engine", "wheel", "battery", "sensor", "robot", "signal"};
static const char *foreign[] = {"café", "Übersicht", "naïve", "résumé", "東京", "写真", "smörgåsbord", "Ångström", "piñata", "Ｆｕｌｌ"};
static const char *exts[] = {"txt", "md", "pdf", "png", "jpg", "HEIC", "docx", "xlsx", "swift", "ts", "py", "rs", "json", "css", "html", "zip", "mp3", "mov", "c", "h"};
static const char *tops[] = {"Documents", "Desktop", "Downloads", "Pictures", "Projects", "Music", "Movies", "Work"};
#define N(a) (unsigned)(sizeof(a) / sizeof((a)[0]))
#define W words[below(N(words))]

static void folder_name(char *out, size_t size) {
    unsigned k = below(100);
    if (k < 2) snprintf(out, size, "%s %u", foreign[below(N(foreign))], below(1000));
    else if (k < 40) snprintf(out, size, "%s-%s", W, W);
    else if (k < 60) snprintf(out, size, "%s %u", W, 2015 + below(12));
    else if (k < 62) snprintf(out, size, "build");
    else if (k < 63) snprintf(out, size, "node_modules");
    else if (k < 64) snprintf(out, size, ".hidden%u", below(100));
    else snprintf(out, size, "%s%u", W, below(1000));
}
static void file_name(char *out, size_t size) {
    unsigned k = below(100);
    const char *ext = exts[below(N(exts))];
    if (k < 2) snprintf(out, size, "%s %s %u.%s", foreign[below(N(foreign))], W, below(10000), ext);
    else if (k < 15) snprintf(out, size, "IMG_%04u.HEIC", below(10000));
    else if (k < 25) snprintf(out, size, "%c%s%c%s.%s", 'A' + below(26), W, 'A' + below(26), W, ext);
    else if (k < 45) snprintf(out, size, "%s_%s_%u.%s", W, W, below(1000), ext);
    else if (k < 60) snprintf(out, size, "%s %s %s.%s", W, W, W, ext);
    else if (k < 61) snprintf(out, size, "README.md");
    else if (k < 62) snprintf(out, size, "main.%s", ext);
    else snprintf(out, size, "%s-%s-%04x.%s", W, W, below(65536), ext);
}
static void text(char *out, size_t size, size_t *length) {
    size_t at = 0, want = 256 + below(1700);
    while (at < want) {
        int n = snprintf(out + at, size - at, "%s%s", W, below(12) ? " " : ".\n");
        at += (size_t)n;
    }
    *length = at;
}

int main(int argc, char **argv) {
    if (argc < 3) return 64;
    long files = atol(argv[2]);
    state = argc > 3 ? strtoull(argv[3], 0, 10) : 0x9E3779B97F4A7C15ull;
    mkdir(argv[1], 0755);
    if (chdir(argv[1])) { perror(argv[1]); return 1; }
    // Folders are kept by path, so new ones land anywhere in the tree.
    size_t capacity = (size_t)files / 8 + 64, count = 0;
    char **dirs = malloc(capacity * sizeof *dirs);
    int *depth = malloc(capacity * sizeof *depth);
    for (unsigned i = 0; i < N(tops); i++) { mkdir(tops[i], 0755); dirs[count] = strdup(tops[i]); depth[count++] = 1; }
    mkdir("Library", 0755);
    const time_t now = 1766620800;  // 25 December 2025: fixed, so two trees are the same
    long made = 0, folders = (long)count;
    char name[256], path[1024], body[4096];
    int current = open(dirs[0], O_RDONLY | O_DIRECTORY);
    unsigned left = 8;
    while (made < files) {
        if (left == 0) {
            close(current);
            size_t parent = below((unsigned)count);
            if (count < capacity && depth[parent] < 12) {
                folder_name(name, sizeof name);
                snprintf(path, sizeof path, "%s/%s", dirs[parent], name);
                if (strlen(path) < 700 && mkdir(path, 0755) == 0) { dirs[count] = strdup(path); depth[count] = depth[parent] + 1; parent = count++; folders++; }
            }
            current = open(dirs[parent], O_RDONLY | O_DIRECTORY);
            left = 1 + below(22);
            if (current < 0) { left = 0; current = open(".", O_RDONLY); continue; }
        }
        left--;
        file_name(name, sizeof name);
        int fd = openat(current, name, O_WRONLY | O_CREAT | O_EXCL, 0644);
        if (fd < 0) { if (errno == ENOSPC) { perror(name); return 1; } continue; }
        if (below(16) == 0) { size_t length; text(body, sizeof body, &length); if (write(fd, body, length) < 0) { perror(name); return 1; } }
        struct timespec times[2] = {{now, 0}, {now - (time_t)below(below(4) ? 63072000 : 5184000), 0}};
        futimens(fd, times);
        close(fd);
        made++;
    }
    printf("%ld files, %ld folders\n", made, folders);
}
