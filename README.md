<p align="center"><img src="docs/icon.png" width="112" height="112" alt="Spotlight"></p>

<h1 align="center">Spotlight</h1>

<p align="center">The Mac launcher on ⌘Space that replaces macOS's.</p>

<p align="center"><img src="docs/showcase.webp" alt="The launcher answering a currency sum, a time zone, a definition and a colour"></p>

One search for apps, System Settings panes, every command and every setting. It reads what you
type before matching names: sums, units, money at live rates, time zones, dates, definitions,
colours and emoji, chained, so `100 usd in yen * 10` works. Your files come from its own
index, by name and by the text inside them, right the moment they change. It also brings clipboard history, a ⌘Tab
that lists every window on every Space, window snapping, instant Space switching, Dock previews,
area screenshots as WebP, text capture, a colour picker and Keep Awake. Every command can have a
global shortcut. The full list is in [docs/features.md](docs/features.md).

## Run

```sh
./build.sh install   # build, copy to /Applications and (re)launch
```

It asks for Accessibility, Screen Recording and Full Disk Access under Settings ▸ Permissions in
the launcher. The build is signed with the keychain's development certificate, so the grants
survive rebuilds. Type "spotlight settings" or press ⌘, in the launcher for settings.

## How a search works

1. **Read.** What you type is parsed for what it means first: a sum, a conversion, a time, a
   colour, an app to quit. Each answer is a value the next operation takes.
2. **Match.** Apps, Settings panes and commands are matched by name. What you picked for a query
   before ranks higher, though never above an exact name.
3. **Fill in.** Results show at once. Files, definitions and rates arrive a moment later from work
   off the main thread, cancelled as soon as you type on.
4. **Act.** Every entry is a `Command`: ⌘K lists its actions, ⇧⌘K gives it a global shortcut.

How the code is laid out is in [docs/architecture.md](docs/architecture.md).

## Build and test

Needs macOS 27 and Xcode 27.2 (Swift 6.4).

```sh
./build.sh                                     # build/Spotlight.app
Lab/build.sh                                   # what the checks below run: a test copy, and the index alone
Lab/quiet.sh . --check                         # copying, the clipboard and what it leaves out, the import, menus
Lab/quiet.sh . --query "5 mi in km"            # the real search, no window
Tests/calculator.sh
python3 Tests/files.py .build/out/Products/Release/files-lab .build   # the file index, a minute, on a small disk image
Lab/shots.sh <folder> dark --ask "define run" "@clipboard"            # pictures, off every display
Tests/switcher.sh                              # 20 s, with helper windows on screen
```

Only the installed app uses your data, your clipboard and your keys. Any other copy refuses to start without a folder of
its own (`SPOTLIGHT_LAB`), has a clipboard of its own and can't become the active app.
