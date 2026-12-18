# How Spotlight is put together

```
Sources/Private     declarations for system calls the SDK leaves out
Sources/Spotlight
  App/              the entry point, the menu bar, the feature list,
                    permissions, backup
  Core/             settings, the command registry, shortcuts, event taps,
                    accessibility, pasting
  Launcher/         the panel, its model and views, the root search, the
                    other screens and settings, ranking and memory
  Search/           what the launcher searches: apps and Settings panes,
                    calculator, dictionary, emoji, clipboard, file index,
                    uninstaller
  Windows/          the window watcher, the window server, switcher, Dock,
                    window management, quit on close, focus follows mouse
  Input/            Spaces, scrolling, mouse acceleration
  Capture/          screenshots, capture text, color picker
  System/           keep awake
  UI/               panels, cards, toasts
```

Every action is a `Command`: an id, a title, a symbol and a default shortcut.
The launcher lists them, Settings binds keys to them, and one place registers
those keys. A background feature is a class with `start()` and `stop()`;
`Features` starts each one whose setting is on and whose permissions are
granted, and stops it when either changes. A feature that is off holds
nothing. Anything a feature takes from the system (a system shortcut, the
Dock's auto-hide, a mouse's acceleration) it gives back when it stops, and a
note on disk lets the next launch give it back after a crash.

A launcher screen gives its results at once, and fuller ones a moment later
from work done off the main thread (files, definitions, clipboard text),
cancelled as soon as you type on. Whatever the results were made from is
observed: a clip copied, an app installed, rates arriving or the index
growing search again while the launcher is open.

Everything runs on the main actor unless it says otherwise, and the
compiler checks it (Swift 6). What runs elsewhere is marked: the file index
build (names, then text) and its searches, dictionary lookups, OCR, window previews, the
window watcher, and the input taps, each on a thread of its own.

One accessibility observer per app, on one thread, serves the switcher's
history, its cards and quit on close.

## Command line and checks

`Spotlight --query "5 mi in km"
"define serendipity"` prints what the launcher shows for each search and
exits: the real search, end to end, without the window, including what
arrives later (files, definitions, rates). `Spotlight --bench` times the
search, the file index (built from /System/Library and /usr/share, the same
on every Mac with the same macOS) and the drawing, and
reports the memory and CPU they took; run it on two builds to see what a
change did. It reads your settings, history and file index and writes none
of them. `--bench --render
<folder>` saves pictures of the launcher's screens, drawn off screen;
`--bench --ocr <picture>` times reading the text in a picture;
`--bench --webp <file> [<picture>]` times encoding the picture (or else a
screenshot of the main display) lossless and at 80%, and writes both; `--bench --contents <folder> <queries>…` indexes a
folder on its own and prints what the Files screen finds for each query.

`Tests/switcher.sh` checks the switcher's order end to end: it builds the
app, which opens real windows in two helper apps, brings them forward,
switches, minimizes and hides them, and checks after each step that ⌘Tab
lists them as Windows' Alt-Tab would. It takes about 20 seconds, with the
helper windows on screen.

`Tests/contents.sh` checks file search by text end to end: it builds the
app, writes a folder of text, Markdown, Word, RTF and PDF files and the kinds
that must be left out, has the app index it and checks what each search
finds. It takes about a minute, most of it the build.

`Tests/calculator.sh` checks the calculator end to end: it builds the app
and checks what each search answers, and that names like `t3` and `m3` are
left alone. It takes about a minute, most of it the build.

`Tests/watch.sh` checks the file index's watch end to end: it builds the
app, which indexes and watches a folder with a hidden folder and an ignored
one in it, then makes files there from another process. What's added (deep
down, at the top, in a folder made since) is found, what's removed goes, and
nothing written in the hidden and ignored folders reaches the app. It takes
about a minute, most of it the build.

`Resources/emoji.tsv` is made by `Scripts/gen-emoji.swift` from Unicode's
emoji list and CLDR's English keywords; see the script for the sources.
