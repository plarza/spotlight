#!/bin/bash
# Makes a test copy of a built Spotlight, with its own bundle ID and data folder, and starts it with the guard that
# keeps its windows out of sight and off the keyboard (ends with 76 or 75 if one could be seen or took it): `Lab/quiet.sh <repo> <arguments>`.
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
export SPOTLIGHT_LAB=${SPOTLIGHT_LAB:-~/aza/rebuild/.scratch/spotlight/data}
. ~/aza/std/Gallery/scripts/quiet/quiet.sh
# Started through the shared guard and nothing else: no window of it can be seen or take the keyboard.
trap 'kill "$PID" 2>/dev/null' TERM INT
quiet_open "$app" -- "$@"
wait "$PID"
