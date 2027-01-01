#!/bin/bash
# Spelling in a web page: Playwright's Chrome, out of sight, with a text area, read and put right by a test copy (build it first).
set -eu
cd "$(dirname "$0")/.."
chrome=$(ls -d ~/Library/Caches/ms-playwright/chromium-*/chrome-mac-arm64/*.app | tail -1); work=$(mktemp -d)
cat > "$work/page.html" <<'P'
<meta charset=utf-8><title>Page</title><textarea autofocus style="width:640px;height:240px;font:15px sans-serif">I think there going to be late. The meeting is no Tuesday.
Can you sent me the file? Thanks fro the lift yesterday.

Everything here is fine as it is.</textarea>
P
set +eu; . ~/aza/std/Gallery/scripts/quiet/quiet.sh
trap 'kill $CHROME; wait $CHROME; rm -rf "$work"' EXIT 2>/dev/null
quiet_open "$chrome" -- --user-data-dir="$work/data" --no-first-run --no-default-browser-check --use-mock-keychain --disable-backgrounding-occluded-windows --disable-features=CalculateNativeWinOcclusion "file://$work/page.html" 2>/dev/null
CHROME=$PID; sleep 3
Lab/quiet.sh . --field-in $CHROME
