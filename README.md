<p align="center"><img src="docs/icon.png" width="112" height="112" alt=""></p>

<h1 align="center">Spotlight</h1>

<p align="center">A replacement for Spotlight on the Mac. Press ⌘Space and type.</p>

<p align="center"><img src="docs/answers.webp" alt="Four searches: a sentence translated into Finnish, dollars converted to yen, a word defined, and a colour in other notations"></p>

It opens apps, finds files and changes settings. It also answers questions as you type them:

| Type | Get |
| --- | --- |
| `this is a dog in finnish` | tämä on koira |
| `100 usd in yen * 10` | ¥161,894, at today's rate |
| `3pm london in tokyo` | the time there |
| `define serendipity` | the dictionary entry |
| `days until christmas` | the number of days |
| `quit slack, zoom and discord` | quits all three |
| `awake 2h` | stops the Mac sleeping for two hours |

Right-click any result to see what else you can do with it, such as copying a file's path or opening it in another app.

## Files

Spotlight keeps its own index of your files. It searches names and the text inside documents and PDFs, and shows you the line that matched. The index updates when a file changes.

## Clipboard history

⌃⌘V shows everything you've copied: text, links, images, files and colours. You can search it, including the words inside images. Copies marked as passwords are skipped.

<p align="center"><img src="docs/clipboard.webp" width="640" alt="Clipboard history, with a pinned address and the clips from today and yesterday"></p>

## Dictation

Hold 🌐, talk, and let go. The text appears where your cursor is. Speech is turned into text on your Mac, so it works offline.

<p align="center"><img src="docs/dictation.webp" width="640" alt="The dictation panel, showing the words as they are said above a waveform"></p>

It starts with NVIDIA's Parakeet, for English. You can download other models, including Whisper, Cohere Transcribe, Qwen and Voxtral, and some of them handle around a hundred languages. Past dictations are kept in a list you can search. You choose how many to keep.

<p align="center"><img src="docs/models.webp" alt="The list of speech models, and the transcription history"></p>

## Emoji

⌃⌘Space opens the emoji search. You can type what you mean instead of the emoji's name, so `huh` works.

<p align="center"><img src="docs/emoji.webp" width="640" alt="Emoji found for the word huh"></p>

## Windows

- ⌘Tab switches between windows instead of apps, across every Space.
- ⌃⌥ with the arrow keys moves a window to half the screen. There are shortcuts for quarters, thirds and other displays too.
- Pointing at a Dock icon shows that app's windows.
- Switching Spaces skips the animation.

## Also included

- **Look up selection:** select text in any app and press ⇧⌘Space to translate, convert or search it.
- **Rewind:** search what was on your screen earlier. It's off until you turn it on, and you set how much disk space it can use.
- **Snippets:** type a short keyword and it's replaced with longer text.
- **Screen capture:** take a screenshot of an area, copy text from the screen, or pick a colour.
- **Menu search:** find and run any menu command in the current app.

You can turn each of these off in Settings, and give any command a keyboard shortcut. [docs/features.md](docs/features.md) has the full list.

## Privacy

Your files, clipboard, dictation and Rewind history stay on your Mac. Spotlight goes online to fetch exchange rates and to download a speech model when you ask for one. Web searches open in your browser.

## Install

There's no download yet, so you'll need to build it. That takes macOS 27, Xcode 27.2 and CMake.

```sh
git clone https://github.com/plarza/spotlight.git
cd spotlight
./build.sh install
```

This builds the app, copies it to `/Applications` and opens it. The first build takes a few minutes because it also builds the speech engine.

Spotlight takes over ⌘Space while it's running and gives it back when you quit. It needs a few permissions, which you'll find in its settings under Permissions: Accessibility, Screen Recording, Full Disk Access and, for dictation, the microphone. Dictation also needs a speech model, which you download from Settings ▸ Dictation (731 MB for the default one).

## Development

[docs/architecture.md](docs/architecture.md) explains how the code is organised. To build a test copy and run the checks:

```sh
./build.sh
Lab/quiet.sh . --check
Lab/quiet.sh . --query "5 mi in km"
```

The checks also need a copy of [AzaUI](https://github.com/plarza/ui) in `~/aza/ui`. A test copy keeps its own data and clipboard, so it can't touch yours.
