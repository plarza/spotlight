<p align="center"><img src="docs/icon.png" width="104" height="104" alt=""></p>

<h1 align="center">Spotlight</h1>

<p align="center">Press ⌘Space and type what you want. It replaces the Spotlight that comes with your Mac.</p>

<p align="center"><img src="docs/translate.webp" width="620" alt="A search for “where is the train station in spanish”, answered with the translation"></p>

It also does the jobs of several other small apps: clipboard manager, window switcher, dictation and screenshots. It's written in Swift and runs on macOS 27.

## Type a question

You can do sums, convert units and money, look up a word, or check the time in another city. Translation covers 25 languages and works offline once macOS has downloaded the language.

<p align="center"><img src="docs/answers.webp" width="560" alt="Dollars converted to yen, a dictionary entry, and a colour shown as RGB and HSL"></p>

A few more to try:

- `15% of 240`
- `5 ft 11 in in cm`
- `time in tokyo`
- `friday + 3 weeks`
- `quit slack and zoom`
- `awake until 5pm`

## Find a file

Search by name or by something written inside the file. Results show the matching line, and new files turn up as soon as they're saved.

<p align="center"><img src="docs/files.webp" width="560" alt="Files found for “lease”, by name and by a line inside them"></p>

Right-click a result to copy its path, open it in a different app or show it in Finder. You can also drag it straight into another window.

## Get back something you copied

⌃⌘V opens your clipboard history. Text inside copied images is searchable too. Pin the things you paste often.

<p align="center"><img src="docs/clipboard.webp" width="560" alt="Clipboard history"></p>

## Switch windows

⌘Tab shows every open window, including the ones on other Spaces.

<p align="center"><img src="docs/switcher.webp" width="640" alt="Six windows to switch between, each with a preview"></p>

You can also snap windows to halves, quarters and thirds from the keyboard, preview an app's windows by pointing at its Dock icon, and change Spaces without the sliding animation.

<p align="center"><img src="docs/layouts.webp" width="560" alt="Window layouts and their keyboard shortcuts"></p>

## Talk instead of typing

Hold 🌐 while you speak. When you let go, the text is typed wherever your cursor is.

<p align="center"><img src="docs/pill.webp" width="480" alt="Words appearing during dictation, above a waveform"></p>

The speech model runs on your Mac. Parakeet is the default and only understands English, but there are 84 others to choose from, and many of them are multilingual. Everything you dictate is saved in a searchable list, which you can shorten or turn off.

<p align="center"><img src="docs/models.webp" width="560" alt="Speech models to download, with their size, accuracy and speed"></p>

## Find something you saw earlier

Rewind remembers what was in your active window, so you can search for a page or note you've since closed. It's off by default. It ignores private browsing windows and password managers, and you can add other apps to that list.

<p align="center"><img src="docs/rewind.webp" width="560" alt="A search in Rewind, with the matching words highlighted in a picture of the window"></p>

## Pick an emoji

⌃⌘Space. Describe what you mean, even loosely.

<p align="center"><img src="docs/emoji.webp" width="560" alt="Emoji for “huh”"></p>

## And the rest

Snippets, area screenshots, copying text off the screen, a colour picker, searching the current app's menus, an uninstaller, and separate scroll directions for mouse and trackpad. Each one has a switch in Settings, so you can keep only the parts you use. They're all listed in [docs/features.md](docs/features.md).

<p align="center"><img src="docs/settings.webp" width="560" alt="Settings"></p>

## What leaves your Mac

Nothing you search, copy, dictate or record with Rewind is uploaded. Spotlight connects to the internet to get exchange rates and to download a speech model if you pick one. If you choose to search the web, that opens in your browser.

## Install

You'll have to build it yourself for now. You need macOS 27, Xcode 27.2 and CMake.

```sh
git clone https://github.com/plarza/spotlight.git
cd spotlight
./build.sh install
```

The first build takes a few minutes. When it's done, the app opens and takes over ⌘Space. Quit it and Apple's Spotlight comes back.

Some features need permission from macOS: Accessibility for windows and pasting, Screen Recording for previews and screenshots, Full Disk Access for file search, and the microphone for dictation. The Permissions page in Settings shows what's missing. To use dictation, download a speech model from its settings page first. The default is 731 MB.

If you want to change the code, start with [docs/architecture.md](docs/architecture.md).
