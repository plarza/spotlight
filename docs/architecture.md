# How Spotlight is put together

```
Sources/Files       the file index, with no AppKit in it; Sources/CFiles its two inner loops
Sources/Private     declarations for system calls the SDK leaves out
Sources/Spotlight
  App/              the entry point, the menu bar, the feature list,
                    permissions, backup
  Core/             settings, the command registry, shortcuts, event taps,
                    accessibility, pasting
  Launcher/         the panel, its model and views, the root search, the
                    other screens and settings, ranking and memory
  Search/           what the launcher searches: apps and Settings panes,
                    calculator, dictionary, emoji, clipboard, uninstaller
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

## Rows

A result is a plain row unless it brings its own: a `RichRow` is a type that is its data and its view, and what VoiceOver
says of it. The list gives it the highlight, the pointer, the keys, ⌘K and its height, worked out once for each value.
`Answer`, `DefinitionRow` and `FoundRow` are the ones there are. All rows share one column for pictures (32 pt) and one for
text.

A definition is read from the dictionary's own XML (`EntryReader`), which marks the word, how it is said, its senses,
translations and examples. An entry without those marks is a title and text.

## Files

`FilesIndex` walks the folders once, with a system call that answers for hundreds of files at a time. The names lie in one
file, a folder's together and sorted, mapped into memory. A search looks at every name, 64 bytes at a time, on several
cores. Names that came since are kept after the file's, and all is written as a new file when enough has changed.

`Rank` scores the match, filename length, folder depth, modification time and local opening history. We fitted the
weights on searches generated from filenames on one Mac. `Habits` reads the last-opened timestamp macOS stores in
`com.apple.lastuseddate#PS`. It learns which files, extensions and projects you use. Recent activity fades over a day,
and familiarity fades over 64 days. The index keeps this history on the Mac in `opened.json`.

A query can mix words from the filename and its folders in either order. At least one word must match the name.
When no word starts with the query, `files_near` looks for a one-letter insertion, deletion, substitution or adjacent
swap. The launcher ranks files alongside apps, commands and settings. Content and related results follow name matches.
If the index is busy or contains over 524,288 entries, the launcher runs the name search in the background.

`Opener` checks Finder's per-file choice and Launch Services preferences for the extension and type. It uses the
system handler when available. For unclaimed text, a cached app, or source code mistaken for a video stream, it can
fall back to the plain-text editor. If opening fails, Spotlight reveals the file in Finder.
`Spotlight --opens <files>` prints the selected app and the system suggestion without launching either.

`files-lab own <folder> <ignored>` builds a separate index for benchmarking. `files-lab replay <folder>` generates
queries from opened files, including prefixes, folder names and transposed letters. Each target gets a share of the
weight of its filename family. The first pass hides the target's opening history. The second simulates an open one day
earlier. These are replay measurements on the fitting machine. They do not measure actual typed queries.
`python3 Tests/search.py` checks the first row of the built launcher using an isolated catalog.

What the system tells of changes (FSEvents) is a hint of where to look: each path is looked up again. A folder is watched
before it is read, and a watch is never replaced, only added to, so nothing falls in between. The system's record of past
events has holes, so it isn't used: at launch the saved index is searched at once and checked against the disk behind it.

The text in files is a list of files for every three letters, in segments that are written once. A changed file is read
directly until 128 have changed, which then make a segment; segments are merged as they gather.

## Clipboard

`~/Library/Application Support/Spotlight/Clipboard`: `clips.log`, one line for each change, with the pictures and very long
texts beside it. Readable by you alone, not encrypted beyond FileVault. Deleting writes the file again without the clip at
once. Never kept: what is marked concealed, transient or generated, what password managers mark as theirs, copies from
other devices, and apps you list.

## Command line and checks

`Spotlight --query "5 mi in km"
"define serendipity"` prints what the launcher shows for each search and
exits: the real search, end to end, without the window, including what
arrives later (files, definitions, rates). `--check` checks what can be
checked without a screen, `--answers` prints what searches give, to set beside
another version's, and `--bench` times the search and the drawing. They run in
a test copy (`Lab/quiet.sh`), never in the installed app. The file index has a
command line of its own, `files-lab`.

`Tests/switcher.sh` checks the switcher's order end to end: it builds the
app, which opens real windows in two helper apps, brings them forward,
switches, minimizes and hides them, and checks after each step that ⌘Tab
lists them as Windows' Alt-Tab would. It takes about 20 seconds, with the
helper windows on screen.

`Tests/files.py` checks the file index: ordinary changes, a kill, a disk that
goes away, a full disk, a damaged file, many changes at once, and idling.

`Tests/calculator.sh` checks the calculator end to end: it builds the app
and checks what each search answers, and that names like `t3` and `m3` are
left alone. It takes about a minute, most of it the build.

`Resources/emoji.tsv` is made by `Scripts/gen-emoji.swift` from Unicode's
emoji list and CLDR's English keywords; `Scripts/gen-emoji-meaning.py` adds the
keywords and shortcodes other apps use, and writes `emoji.meaning`: where
131,072 English words, every emoji and every line of `emoji-said.txt` lie in
meaning, in 128 numbers each from a large embedding model run once, here. A
search only adds and compares them. `emoji-said.txt` is written by hand: what
people type, and the emoji they mean, best first. Run the second script after
changing it, or nothing is found by meaning. `Lab/quiet.sh . --emoji
Tests/emoji.tsv Tests/emoji-unseen.tsv` says how often the right one comes
first; no line of the second file stands in `emoji-said.txt`, and none may.

Dictation reads with transcribe.cpp, a C++ engine on the graphics chip, which
`deps.sh` builds once at the commit in `deps.lock`; `Sources/Transcribe` is its
C interface. What was said up to a pause is settled, so only
the last seconds are read again while you talk. `Lab/quiet.sh . --dictate
<sound files>` plays files as if they were being said and prints how long you
would wait after the last word. `Resources/meaning.words`, made by `Scripts/gen-meaning.py`, tells
how near two texts are in meaning; `Resources/menu-said.txt` is written by hand.

Search by meaning (`Recall/`): `Embedder` runs EmbeddingGemma 2 on llama.cpp, which `deps.sh` builds on the speech engine's
own ggml, and says where a text or a picture lies in 256 numbers, both in one space. `Recall` keeps those with the first lines of each part, and where the
thing is; `RecallFeature` keeps it in step: beginnings before wholes, many texts to a batch, what is new in between, and nothing
while he types. A second copy of the model does the reading, so a search never queues behind it. Pictures go to the
model itself (`Sight`), in up to 64 squares of 48 pixels, one at a time: read together, this llama.cpp gives some of them
another's place. No project puts more than a thousand files before those of the others. `--recall pictures <list> <queries>`
says how long they take and what is found. `--recall scale <folders>` times all this on real files. `Everything` puts nearness in meaning and the very words on one scale.
`Lab/quiet.sh . --recall $PWD/Tests/recall-things.tsv $PWD/Tests/recall.tsv` says how often the thing meant comes first
(62 of 64; the sum of word vectors that menus still use, 47), `--recall whole <folder>` runs all of it on invented things.

Events and reminders (`Agenda/`) are read by `Appointment`, which takes the times and days out of a line and keeps the
rest as the title; `Tests/plans.tsv` is what it has to get right (`Lab/quiet.sh . --plans $PWD/Tests/plans.tsv`). They
are kept by macOS's Calendar and Reminders, which are asked for only when the first is added.

Spelling (`Spelling/`): `Speller` lists what each word could have been, from macOS's dictionary, the words people mix up
and those one slip away, and `Judge`, a small language model on llama.cpp, says how likely the sentence is with each. A
word is called wrong only when another is much likelier. `Field` reads and changes the text field in front through
accessibility; `Proofreader` watches it and draws the lines. `Lab/quiet.sh . --spelling $PWD/Tests/spelling-new.tsv
$PWD/Tests/spelling-new-fine.txt` says how many mistakes are put right and how many good lines are touched; those two files
were written after the lists and nothing may be tuned on them. `--field` tries it on a text view in another process, and
needs the screen unlocked: macOS shows no app's windows to another while it is locked. `Scripts/field-web.sh` tries it on a
page in Chrome, whose engine says nothing of its pages until `AXEnhancedUserInterface` is set, and takes only typed text.

Translation (`Search/Translator.swift`) is macOS's own: it did better than the open models tried beside
it, and it needs no download. It takes at least a fifth of a second for a
sentence, so `Translator.guess` starts on what comes before "in" while the language's name is still being typed.

Rewind (`Sources/Spotlight/Rewind`) takes the window in front at one pixel a
point, compares it with the last look, and only where something changed reads
that part with Vision and adds the picture to the window's strand of HEVC film
(`Film.swift`): a whole picture, then up to fifteen that hold only what is new.
`Archive.swift` is SQLite: each line of text once a stay in its full-text index,
and what the title and each forty words mean, compared one by one in memory. The
two orders are put together by rank. `Lab/quiet.sh . --rewind 192` runs all of it
on invented windows and says what each part costs.
