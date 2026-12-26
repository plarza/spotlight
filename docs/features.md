# Spotlight features

## The launcher (⌘Space)

One search for apps, System Settings panes and every Spotlight command. It reads
what you type for what it means before matching names:

| Type | Get |
| --- | --- |
| `12% of 80`, `2^10`, `sqrt(2)`, `80 + 20%` | the answer |
| `5 ft 11 in in cm`, `100 f to c`, `60 mph`, `300 kWh / 5 h` | conversions; a lone measurement is shown in the other system, and units that work out to another are named as it (60 kW) |
| `€50`, `100 usd in yen`, `0.5 btc` | money and crypto at live rates; a lone amount in your currency |
| `0xff in binary`, `255 in hex` | number bases |
| `time in tokyo`, `3pm london in new york` | time zones |
| `days until christmas`, `today + 3 weeks`, `friday 5pm`, `1700000000` | dates and timestamps |
| `100 usd to yen * 10`, `(christmas - today) in weeks`, `3pm london in tokyo + 2h`, `0xff in binary * 2` | any of these chained: every answer is a value the next operation takes, and what follows a conversion works on what it gave |
| `define serendipity`, `ephemeral meaning`, `define serindipity` | the definition, spelling forgiven |
| `good morning in spanish`, `translate ich bin müde`, `how do you say thank you in japanese` | the translation, made on the Mac |
| `lunch with sam friday 1pm`, `gym every monday 7am`, `dinner at luigi's tomorrow at 7` | an event for Calendar, with what it clashes with |
| `remind me to call the bank at 3`, `remind me in 20 minutes to check the oven` | a reminder |
| `#ff5733`, `rgb(10, 20, 30)` | the color in every notation |
| `quit safari`, `force quit zoom`, `restart finder`, `uninstall spotify` | the app, acted on |
| `quit slack, zoom and discord`, `quit all except safari`, `hide others` | several apps at once |
| `awake 2h`, `awake 1h 30m`, `awake until 3pm tokyo`, `awake off` | keep the Mac awake |
| `:heart`, `emoji party` | emoji inline |
| `clip invoice` | clipboard history inline |
| `file readme`, `spotlight readme`, `file baby driver` | files from the index, by name and by what they say |
| `~/Downloads/inv`, `github.com` | paths (⇥ goes in) and web addresses |
| `left half`, `pick color`, `focus follows` | any command, or a feature switched on or off |

What you pick for what you type is learned and ranked higher next time,
though never above an exact name. The pointer selects what it moves onto;
⌘↑ and ⌘↓ go to the first and last. Esc goes back a screen to where you
left it. A right click on a result, or ⌘K, lists its actions, ⇧⌘A sets an alias, ⇧⌘K a
global shortcut, ⇧⌘F adds a favorite (⌘1–9 open them), ⇧⌘H hides an entry.

| Search tool | What it does |
| --- | --- |
| Clipboard history (⌃⌘V) | Text, links, colors, pictures and files you copy, searchable, pictures (and copied picture files, such as screenshots) by the words in them, with the selected clip in full beside the list. By day, with pins first. Passwords are never kept. |
| Menu commands | Every menu command of the app in front, by name or by what you want done (`make text bigger` is Zoom In), pressed for you, with its shortcut shown. |
| The selection (⇧⌘Space) | Opens on the text selected in any app: amounts, sizes and times worked out, another language translated, words defined, places, dates, numbers and links to act on, the answer put in its place. |
| Snippets | A short name typed in any app becomes the text, with the date, the time and the clipboard filled in. |
| Dragging | A file, clip, picture, emoji or answer can be dragged from its row into any app. |
| Emoji (⌃⌘Space) | Every emoji macOS draws, by what you would say when you mean it (`huh`, `sus`, `this is fine`), by name and keyword, and by meaning, so `flabbergasted` finds what `shocked` does. Slips in spelling are forgiven. Skin tones, and what you use most first. |
| Search everything | Documents, pictures, code, clips, Rewind and dictations in one list, by what they are about as well as by the words: `hotel wifi` finds the note with the network name in it. A model reads them on the Mac (865 MB, downloaded once): the beginning of everything first, so all of it can be found within minutes, then the whole. What you save, copy or say is read within seconds. The main search shows what surely fits under Related. |
| File search | A private index of your files, by name, by the text inside them, with the line it is on, and by what they are about (Related): documents, code, and pictures by what they show, so `dog` finds the photograph of one (on disks in or plugged into this Mac, not on servers). It is right the moment a file changes, and does nothing while none does. ~/Library and the dot folders in your home folder, which change all day, never wake the app. Text files up to 1 MB and the text of PDFs, Word, RTF and OpenDocument files; not lockfiles, minified code, large data files or folders of generated files (`build`, `dist`, `vendor`…). A disk that is unplugged keeps its place and is read again when it is back. Needs Full Disk Access. |
| Dictionary | A word set as a dictionary sets it: how it is said, its senses, examples and translations. ↩ opens every dictionary you have on. |
| All Applications, All Actions | Every app as a grid, every command with its shortcut. |
| Upcoming | The next two weeks of events and what is due, with a way to join the call. The meeting about to start is at the top of the launcher. |
| Uninstaller | An app with its caches, preferences and containers, to the Trash. |

## Windows and Spaces

| Feature | What it does |
| --- | --- |
| Window switcher | ⌘Tab through every window on every Space in the order Windows' Alt-Tab keeps: the window you are in, then the rest by when they were last brought to the front, with a live preview of each. Focus follows mouse moving the keyboard does not reorder it; a minimized window or a hidden app's go last. Apps with no window come last. The ✕ on a card closes that window (or quits a windowless app). |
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
| Rewind | Off until you turn it on. Everything that was in the window in front, searched by what it said or what it was about, shown as it looked with the words marked, and ↩ opens the page or file again. It looks every other second while you work and reads only what changed. It stays on this Mac, in the room you give it (8 GB unless you change it): the oldest pictures go first, the words stay longest. Never password managers, password fields or private windows, nor the apps you name. Forgetting writes over the pictures. |
| Dictation (hold 🌐) | Talk, let go, and the words are at the cursor. Tapped twice it listens without being held; Esc drops it. It all happens on the Mac. Leaves out um and uh in English, and learns the names you give it. |
| Spelling | Off until you turn it on. In any app, a line under words that are misspelled, and under real words that aren't the one meant (`there` for `they're`, `form` for `from`). Point at one to change it or to have it left alone from now on; ⌃; fixes the sentence, or what is selected. Nothing changes by itself, and slang, lowercase and grammar are left as they are. A small model (386 MB, downloaded once) reads the sentence on the Mac; without it only misspellings are found. Not in terminals, code editors, password managers or the apps you name. |
| Speech models | Parakeet Unified English to start with, and 84 others to download and switch between: Whisper, Cohere Transcribe, Qwen3-ASR, Voxtral, Canary and more. |
| Transcription history | What you dictated, searchable, kept up to the number or age you set. The recordings are kept only if you ask for it, to play back or to read again with another model. |
| Pick color | An eyedropper; the color is copied as HEX, RGB or HSL. |
| Keep awake | Until off, for a while, or until a time; the menu bar icon becomes a cup. |
| Invert mouse scrolling | Reverses the mouse wheel; the trackpad is left alone. |
| Disable mouse acceleration | For mice only. |
| Settings (⌘,) | A screen of the launcher like any other: the sections down the left, ⇥ or ⌘1–9 to go between them, type to search them all, ↩ to change it, Esc to go back. |
| Settings backup | Every setting, shortcut, alias and favorite in one file. |
