#!/bin/bash
# The README's pictures, docs/*.webp: the app on invented things (Showcase.swift), drawn into files by a test copy
# (build it first), each with its shadow and nothing behind it.
set -euo pipefail
cd "$(dirname "$0")/.."
shots=$(mktemp -d); trap 'rm -rf "$shots"' EXIT
Lab/quiet.sh . --bench --showcase "$shots" > /dev/null
rm -f docs/*.webp
save() { magick "$1" \( +clone -background black -shadow 36x22+0+12 \) +swap -background none -layers merge +repage "$shots/$2.out.png"; cwebp -quiet -q 88 -alpha_q 100 -m 6 "$shots/$2.out.png" -o "docs/$2.webp"; }
for f in "$shots"/*.png; do magick "$f" -trim +repage "$f" & done; wait
for name in translate event everything spelling files clipboard switcher layouts pill models rewind emoji settings; do save "$shots/$name.png" "$name" & done; wait
# Three answers under each other.
magick "$shots/money.png" "$shots/define.png" "$shots/color.png" -background none -splice 0x36 -append -trim +repage "$shots/answers.png"; save "$shots/answers.png" answers
ls docs/*.webp
