#!/bin/bash
# Makes a test copy of a built Spotlight, with its own bundle ID and data folder, and starts it with the guard that
# keeps it from ever taking the keyboard or the front: `Lab/quiet.sh <repo> <arguments>`.
set -e
repo=$(cd "$1" && pwd); shift
app=$repo/.build/SpotlightLab.app
bin=$(ls -d "$repo"/.build/out/Products/Release/Spotlight)
if [ ! -d "$app" ] || [ "$bin" -nt "$app/Contents/MacOS/Spotlight" ]; then
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$bin" "$app/Contents/MacOS/"; cp "$repo"/Resources/* "$app/Contents/Resources/"
  sed -e 's/network\.aza\.spotlight[a-z.]*/network.aza.spotlight.test/' -e 's/VERSION/0/' -e 's/BUILD/0/' "$repo/release/Info.plist" > "$app/Contents/Info.plist"
  codesign --force --sign - "$app" 2>/dev/null
  touch "$app/Contents/MacOS/Spotlight"
fi
source ~/aza/std/Gallery/scripts/quiet/quiet.sh
quiet "$app"
export SPOTLIGHT_LAB=${SPOTLIGHT_LAB:-~/aza/rebuild/.scratch/spotlight/data}
DYLD_INSERT_LIBRARIES="$QUIET" exec "$app/Contents/MacOS/Spotlight" "$@"
