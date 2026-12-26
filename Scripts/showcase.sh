#!/bin/bash
# The README's pictures, docs/*.webp: the launcher and the dictation pill on invented things, drawn into files by a test
# copy of the app (build it first), on a ground of their own.
set -euo pipefail
cd "$(dirname "$0")/.."
shots=$(mktemp -d); trap 'rm -rf "$shots"' EXIT
Lab/quiet.sh . --bench --showcase "$shots" > /dev/null
for f in "$shots"/*.png; do
  magick "$f" -trim +repage \( +clone -background black -shadow 40x28+0+16 \) +swap -background none -layers merge +repage "$f"
done
# ground <name> <width> <height> <picture> <x> <y> …: pictures laid on a soft gradient, their middles x and y from its middle.
ground() {
  local name=$1 w=$2 h=$3; shift 3
  local on=(); while [ $# -gt 0 ]; do on+=("$shots/$1.png" -gravity center -geometry "$(printf '%+d%+d' "$2" "$3")" -composite); shift 3; done
  magick -size "${w}x${h}" -define gradient:angle=135 gradient:'#5b7c99-#c08a7d' "${on[@]}" "$shots/$name.sheet.png"
  cwebp -quiet -q 86 -m 6 "$shots/$name.sheet.png" -o "docs/$name.webp"
}
ground answers 3000 1500 translate -730 -330 money 730 -330 define -730 320 color 730 320
ground clipboard 1760 1400 clipboard 0 0
ground emoji 1760 1400 emoji 0 0
ground dictation 1760 760 pill 0 0
ground models 3000 1400 models -730 0 history 730 0
ls docs/*.webp
