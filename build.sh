#!/bin/bash
# Builds MacUtils.app.
#
#   ./build.sh           release build into build/MacUtils.app
#   ./build.sh install   the same, then copy to /Applications and (re)launch
set -euo pipefail
cd "$(dirname "$0")"
STEP="${1:-app}"
APP="build/MacUtils.app"
VERSION="$(cat VERSION)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
swift build -c release --product MacUtils
BIN="$(swift build -c release --show-bin-path)/MacUtils"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacUtils"
sed -e "s/VERSION/$VERSION/" -e "s/BUILD/$BUILD/" release/Info.plist > "$APP/Contents/Info.plist"
# Data the app reads at run time (the emoji list).
cp Resources/* "$APP/Contents/Resources/"
# The icon: release/MacUtils.icon (Icon Composer's format, a glyph on a fill),
# which actool renders into the Liquid Glass icon and an .icns.
# actool resolves relative paths against a directory of its own: absolute ones.
xcrun actool "$PWD/release/MacUtils.icon" --compile "$PWD/$APP/Contents/Resources" --app-icon MacUtils --platform macosx \
  --minimum-deployment-target 27.0 --output-partial-info-plist "$PWD/$APP/Contents/icon.plist" >/dev/null
rm "$APP/Contents/icon.plist"

# A stable certificate, so macOS remembers the Accessibility and Screen
# Recording grants across builds; an ad-hoc signature is a new app to it
# every time.
IDENTITY="${MACUTILS_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"

if [ "$STEP" = "install" ]; then
  # Quit the running copy the polite way, so it hands back what it holds
  # (system shortcuts, the Dock, mouse acceleration).
  pkill -TERM -x MacUtils 2>/dev/null && while pgrep -x MacUtils >/dev/null; do sleep 0.1; done
  rm -rf /Applications/MacUtils.app
  cp -R "$APP" /Applications/MacUtils.app
  open /Applications/MacUtils.app
  echo /Applications/MacUtils.app
else
  echo "$APP"
fi
