# MacUtils

One menu-bar app for the small things macOS leaves out. Every feature has its
own switch in Settings, and every shortcut can be rebound.

| Feature | What it does |
| --- | --- |
| Instant Space switching | Changes Spaces with no slide animation: by shortcut (⌃← ⌃→ ⌃1–9) and by trackpad swipe. |
| App switcher | ⌘Tab through every window on every Space, most recently used first, with a live preview of each. Apps with no window come last. The ✕ on a card closes that window (or quits a windowless app). |
| Dock preview | Hover a Dock icon to see that app's windows from every Space. Click a card to go to the window; its ✕ closes it. The Dock stays out while you look. |
| Dock clicks | Clicking the Dock icon of the app in front hides it. |
| Quit on close | Closing an app's last window quits the app. |
| Green-button maximize | The green button fills the screen instead of going full screen. |
| Focus follows mouse | The window under the pointer gets the keyboard. |
| Invert mouse scrolling | Reverses the mouse wheel; the trackpad is left alone. |
| Disable mouse acceleration | For mice only. |
| Area screenshot | ⌘⇧S, drag an area: saved as WebP in the macOS screenshot folder and copied to the clipboard. |

## Build

Needs macOS 27 and Xcode 27.

```sh
./build.sh           # build/MacUtils.app
./build.sh install   # the same, then copy to /Applications and (re)launch
```

MacUtils needs two permissions, both asked for in Settings ▸ General:
Accessibility (everything except screenshots and mouse acceleration) and
Screen Recording (window previews and screenshots). The build is signed with
the development certificate in the keychain, so the grants survive rebuilds.

`MacUtils --settings` opens Settings at launch.

## How it is put together

```
Sources/Private     declarations for system calls the SDK leaves out
Sources/MacUtils
  App/              the app, the feature list, permissions
  Core/             settings, shortcuts, event taps, accessibility, the
                    window server, the Dock
  Features/         one file per feature
  UI/               Settings, the shortcut recorder, the glass panels
```

A feature is a class with `start()` and `stop()`. `Features` starts each one
whose setting is on and whose permissions are granted, and stops it when
either changes. Anything a feature takes from the system while it runs (a
system shortcut, the Dock's auto-hide, a mouse's acceleration) it gives back
when it stops, and a note is kept on disk so that the next launch can give it
back after a crash.

WebP is encoded by libwebp, compiled into the app.
