# Spotlight

A launcher for the Mac that does what macOS's own Spotlight does, and the
small things macOS leaves out. Everything, settings included, is in one
search: type a command, a setting or a question. Every command can have a
global shortcut.

## The launcher (⌘Space)

One search for apps, System Settings panes and every Spotlight command. It reads
what you type for what it means before matching names:

| Type | Get |
| --- | --- |
| `12% of 80`, `2^10`, `sqrt(2)`, `80 + 20%` | the answer |
| `5 ft 11 in in cm`, `100 f to c`, `60 mph`, `1 GB in MiB` | conversions; a lone measurement is shown in the other system |
| `€50`, `100 usd in yen`, `0.5 btc` | money and crypto at live rates; a lone amount in your currency |
| `0xff in binary`, `255 in hex` | number bases |
| `time in tokyo`, `3pm london in new york` | time zones |
| `days until christmas`, `today + 3 weeks`, `1700000000` | dates and timestamps |
| `define serendipity`, `ephemeral meaning`, `define serindipity` | the definition, spelling forgiven |
| `#ff5733`, `rgb(10, 20, 30)` | the color in every notation |
| `quit safari`, `force quit zoom`, `restart finder`, `uninstall spotify` | the app, acted on |
| `awake 2h`, `awake until 5pm`, `awake off` | keep the Mac awake |
| `:heart`, `emoji party` | emoji inline |
| `clip invoice` | clipboard history inline |
| `file readme`, `spotlight readme` | files from the index |
| `~/Downloads/inv`, `github.com` | paths (⇥ goes in) and web addresses |
| `left half`, `pick color`, `focus follows` | any command, or a feature switched on or off |

What you pick for what you type is learned and ranked higher next time,
though never above an exact name. The pointer selects what it moves onto;
⌘↑ and ⌘↓ go to the first and last. Esc goes back a screen to where you
left it. ⌘K lists every action for the selection, ⇧⌘A sets an alias, ⇧⌘K a
global shortcut, ⇧⌘F adds a favorite (⌘1–9 open them), ⇧⌘H hides an entry.

| Search tool | What it does |
| --- | --- |
| Clipboard history (⌃⌘V) | Text, links, colors, pictures and files you copy, searchable, pictures by the words in them. Passwords are never kept. |
| Emoji (⌃⌘Space) | Every emoji macOS draws, by name and keyword, with skin tones and your most used first. |
| File search | A private index of your files, memory-mapped so it costs the app almost nothing, kept current by FSEvents. Needs Full Disk Access. |
| Dictionary | Definitions from the Mac's dictionaries, laid out in full. |
| Uninstaller | An app with its caches, preferences and containers, to the Trash. |

## Windows and Spaces

| Feature | What it does |
| --- | --- |
| Window switcher | ⌘Tab through every window on every Space, most recently used first, with a live preview of each. Apps with no window come last. The ✕ on a card closes that window (or quits a windowless app). |
| Window management | Halves (press again for ⅔ and ⅓), quarters, thirds, maximize, center, other displays, restore: ⌃⌥ with arrows and letters, or from the launcher. |
| Green-button maximize | The green button fills the screen instead of going full screen; it shares Restore's memory. |
| Instant Space switching | Changes Spaces with no slide animation: by shortcut (⌃← ⌃→ ⌃1–9) and by trackpad swipe. |
| Dock preview | Hover a Dock icon to see that app's windows from every Space. |
| Dock clicks | Clicking the Dock icon of the app in front hides it. |
| Quit on close | Closing an app's last window quits the app. |
| Focus follows mouse | The window under the pointer gets the keyboard. |

## Everything else

| Feature | What it does |
| --- | --- |
| Area screenshot (⇧⌘S) | Saved as WebP in the macOS screenshot folder and copied. |
| Capture text (⇧⌘2) | Drag over text anywhere on screen; it is read on the Mac and copied. |
| Pick color | An eyedropper; the color is copied as HEX, RGB or HSL. |
| Keep awake | Until off, for a while, or until a time; the menu bar icon becomes a cup. |
| Invert mouse scrolling | Reverses the mouse wheel; the trackpad is left alone. |
| Disable mouse acceleration | For mice only. |
| Settings backup | Every setting, shortcut, alias and favorite in one file. |

## Build

Needs macOS 27 and Xcode 27.2 (Swift 6.4).

```sh
./build.sh           # build/Spotlight.app
./build.sh install   # the same, then copy to /Applications and (re)launch
```

Spotlight asks for Accessibility (window features, pasting, shortcuts that
replace macOS's own), Screen Recording (previews, screenshots, capture text)
and Full Disk Access (file search), each under Settings ▸ Permissions in the
launcher. The build is
signed with the development certificate in the keychain, so the grants survive
rebuilds.

Settings live in the launcher: type "spotlight settings" or press ⌘, in it
("settings" alone is System Settings), or any setting's name ("focus follows
mouse", "gap") to change it where it is. The menu-bar icon
opens the launcher. `Spotlight --settings` opens settings at launch. `Spotlight --query "5 mi in km"
"define serendipity"` prints what the launcher shows for each search and
exits: the real search, end to end, without the window, including what
arrives later (files, definitions, rates). `Spotlight --bench` times the
search, the file index (built from /Applications, /System/Applications and
/System/Library/Frameworks, the same on every Mac) and the drawing, and
reports the memory and CPU they took; run it on two builds to see what a
change did. It reads your settings, history and file index and writes none
of them. `--bench --render
<folder>` saves pictures of the launcher's screens, drawn off screen;
`--bench --ocr <picture>` times reading the text in a picture;
`--bench --webp <file>` times encoding a screenshot of the main display and
writes it to the file.

`Resources/emoji.tsv` is made by `Scripts/gen-emoji.swift` from Unicode's
emoji list and CLDR's English keywords; see the script for the sources.

## How it is put together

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
build and its searches, dictionary lookups, OCR, window previews, the
window watcher, and the input taps, each on a thread of its own.

One accessibility observer per app, on one thread, serves the switcher's
history, its cards and quit on close.
