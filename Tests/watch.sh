#!/bin/bash
# The file index's watch, end to end: builds the app, makes a folder with a hidden folder and an ignored
# one in it, has the app index and watch it as it watches your files, and changes it. What's added (deep
# down, at the top, in a folder made since) is found, what's removed goes, and what changes in the hidden
# and ignored folders never reaches the app. Takes about a minute, most of it the build.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-$(./build.sh | tail -1)}"
# The real path: FSEvents reports /private/var, not the /var a temporary folder is named by.
DIR="$(cd "$(mktemp -d -t watch-check)" && pwd -P)"
trap 'rm -rf "$DIR"' EXIT
OUT="$("$APP/Contents/MacOS/Spotlight" --bench --watch "$DIR")"
echo "$OUT"
fail() { echo "FAIL: $1"; exit 1; }
expect() { grep -qx "$1" <<<"$OUT" || fail "expected “$1”"; }
expect "paths heard from a hidden folder and an ignored one: 0"
expect "nested-new.txt found: true"
expect "top-new.txt found: true"
expect "in-fresh.txt found: true"
expect "nested-new.txt found after removal: false"
expect "top-new.txt found after removal: false"
expect "churn in hidden or ignored folders found: false"
echo PASS
