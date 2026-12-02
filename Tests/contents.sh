#!/bin/bash
# File search by what files say, end to end: builds the app, writes a folder
# of files (text, Markdown, Word, RTF, PDF, and the kinds that must be left
# out), has the app index it as it indexes your files, and searches it as
# the Files screen does. Takes about a minute, most of it the build.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-$(./build.sh | tail -1)}"
DIR="$(mktemp -d -t contents-check)"
trap 'rm -rf "$DIR"' EXIT

printf 'Films to see again\nWatched Baby Driver last night, the opening chase is perfect.\n' > "$DIR/notes.txt"
printf '# Soundtracks\n\nThe best one is BABY\nDRIVER, then Drive.\n' > "$DIR/music.md"
printf 'Booked the Baby Driver screening for Friday.\n' > "$DIR/letter.txt"
textutil -convert docx "$DIR/letter.txt" -output "$DIR/letter.docx"
textutil -convert rtf "$DIR/letter.txt" -output "$DIR/letter.rtf"
rm "$DIR/letter.txt"
printf 'Invoice 4471\nBaby Driver poster, framed: 40.00\n' > "$DIR/invoice.txt"
cupsfilter "$DIR/invoice.txt" > "$DIR/invoice.pdf" 2>/dev/null
rm "$DIR/invoice.txt"
# Left out: binary files, lockfiles, generated folders, ignored folders.
printf 'baby driver\0\0\0' > "$DIR/blob.txt"
printf '{"baby driver": 1}' > "$DIR/package-lock.json"
mkdir -p "$DIR/dist" "$DIR/node_modules/x"
printf 'baby driver' > "$DIR/dist/bundle.js"
printf 'baby driver' > "$DIR/node_modules/x/readme.md"
# Found by name, so not again by its text.
printf 'baby driver' > "$DIR/Baby Driver poster.txt"

OUT="$("$APP/Contents/MacOS/Spotlight" --bench --contents "$DIR" "baby driver" "opening chase" "zzqx nothing" "4471")"
echo "$OUT"

fail() { echo "FAIL: $1"; exit 1; }
section() { awk -v q="» $1" '$0 == q {on = 1; next} /^» / {on = 0} on' <<<"$OUT"; }
BABY="$(section "baby driver")"
for name in notes.txt music.md letter.docx letter.rtf invoice.pdf; do
  grep -q -- "- $name — " <<<"$BABY" || fail "“baby driver” should find $name by its text"
done
grep -q "Watched Baby Driver last night" <<<"$BABY" || fail "the line it was found on should show"
grep -q "BABY DRIVER, then Drive." <<<"$BABY" || fail "a line break should match a space"
for name in blob.txt package-lock.json bundle.js readme.md; do
  grep -q -- "- $name" <<<"$BABY" && fail "“baby driver” should not find $name"
done
[ "$(grep -c -- "- Baby Driver poster.txt" <<<"$BABY")" = 1 ] || fail "a file found by name should be listed once"
section "opening chase" | grep -q -- "- notes.txt" || fail "“opening chase” should find notes.txt"
section "opening chase" | grep -q "\[Names\]" && fail "a search found only by text should not say Names"
section "zzqx nothing" | grep -q "No files match" || fail "“zzqx nothing” should find nothing"
section "4471" | grep -q -- "- invoice.pdf" || fail "“4471” should find the PDF"
echo PASS
