#!/bin/bash
# Builds Spotlight.app.
#
#   ./build.sh           release build into build/Spotlight.app
#   ./build.sh install   the same, then copy to /Applications and (re)launch
set -euo pipefail
cd "$(dirname "$0")"
STEP="${1:-app}"
APP="build/Spotlight.app"
VERSION="$(cat VERSION)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
./deps.sh
# Of AzaUI only the system: Spotlight has no account.
export AZA_WITHOUT_ACCOUNT=1
swift build -c release --product Spotlight
BIN="$(swift build -c release --show-bin-path)/Spotlight"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Spotlight"
sed -e "s/VERSION/$VERSION/" -e "s/BUILD/$BUILD/" release/Info.plist > "$APP/Contents/Info.plist"
# Data the app reads at run time (the emoji list).
cp Resources/* "$APP/Contents/Resources/"
# The icon: release/Spotlight.icon (Icon Composer's format, a glyph on a fill),
# which actool renders into the Liquid Glass icon and an .icns.
# actool resolves relative paths against a directory of its own: absolute ones.
xcrun actool "$PWD/release/Spotlight.icon" --compile "$PWD/$APP/Contents/Resources" --app-icon Spotlight --platform macosx \
  --minimum-deployment-target 27.0 --output-partial-info-plist "$PWD/$APP/Contents/icon.plist" >/dev/null
rm "$APP/Contents/icon.plist"

# A stable certificate, so macOS remembers the Accessibility and Screen
# Recording grants across builds; an ad-hoc signature is a new app to it
# every time.
IDENTITY="${SPOTLIGHT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"

if [ "$STEP" = "install" ]; then
  # Quit the running copy the polite way, so it hands back what it holds
  # (system shortcuts, the Dock, mouse acceleration).
  # By its full path: macOS's own Spotlight is also a process called Spotlight.
  SELF="^/Applications/Spotlight.app/Contents/MacOS/Spotlight"
  pkill -TERM -f "$SELF" 2>/dev/null && while pgrep -f "$SELF" >/dev/null; do sleep 0.1; done
  rm -rf /Applications/Spotlight.app
  cp -R "$APP" /Applications/Spotlight.app
  open /Applications/Spotlight.app
  echo /Applications/Spotlight.app
else
  echo "$APP"
fi
