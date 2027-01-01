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

## Add an event

Type it the way you'd say it and it goes into Calendar. `remind me to call the bank at 3` goes into Reminders. If the time clashes with something else, you'll see that before you add it.

<p align="center"><img src="docs/event.webp" width="560" alt="“lunch with Priya friday 1pm”, ready to add to Calendar"></p>

## Find a file

Type part of a filename and its folder in either order. Both `lisbon ticket` and `ticket lisbon` find `Lisbon/Ticket.pdf`. Spotlight learns from files you open on this Mac, handles typos, and puts name matches ahead of related pictures. You can also search inside files. Results show the matching line, and new files turn up within seconds of being saved. You can also describe a file: `code that keeps the mac awake`, or `photo of a beach`. Pictures are searchable by what's in them and any text they show.

<p align="center"><img src="docs/files.webp" width="560" alt="Files found for “lease”, by name and by a line inside them"></p>

Right-click a result to copy its path, open it in a different app or show it in Finder. You can also drag it straight into another window.

## Find something when you've forgotten what it's called

Search everything looks through your documents, pictures, code, clipboard, Rewind and dictation by what they're about. `wifi at the hotel` finds the note with the network name in it, even if the note never says "wifi". `dog` finds the photo of one. It needs an 865 MB download. The first time, it goes through the start of every file so you can search within minutes, then reads the rest in the background.

<p align="center"><img src="docs/everything.webp" width="560" alt="“wifi at the hotel” finding a travel note with a network name and password"></p>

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

## Fix your spelling in any app

Misspelled words get an orange line under them while you write. So do real words that are wrong in that sentence, like "there" for "they're". Point at one to see what it should be, or press ⌃; to fix the whole sentence. It leaves slang, lowercase and grammar alone, and nothing changes until you ask.

<p align="center"><img src="docs/spelling.webp" width="560" alt="A letter with three words underlined, and “they're” offered over “there”"></p>

It's off until you turn it on in Settings, and it only knows English well. The wrong-word part needs a 386 MB download. Terminals and code editors are skipped. Google Docs doesn't tell other apps where its words are, so select the text there and press ⌃;.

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

Nothing you search, write, copy, dictate or record with Rewind is uploaded. Spotlight connects to the internet to get exchange rates and to download the models you ask for. If you choose to search the web, that opens in your browser.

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
