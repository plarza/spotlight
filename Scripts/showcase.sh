#!/bin/bash
# docs/showcase.webp: the launcher on four searches, drawn off screen by the
# built app (./build.sh first), laid out two by two with shadows.
set -euo pipefail
cd "$(dirname "$0")/.."
shots=$(mktemp -d)
build/Spotlight.app/Contents/MacOS/Spotlight --bench --showcase "$shots" > /dev/null
for f in "$shots"/*.png; do
  magick "$f" -trim +repage \( +clone -background black -shadow 35x24+0+20 \) +swap \
    -background none -layers merge +repage "$f"
done
# Two columns, the right one a little lower, a gap of 64 px between panels.
read -r w h < <(magick identify -format '%w %h\n' "$shots/1-money.png" | head -1)
pad=48  # the shadow's margin on each side
x=$((w - 2 * pad + 64)); y=$((h - 2 * pad + 64)); drop=$((h / 4))
magick -size $((x + w))x$((y + h + drop)) xc:none \
  "$shots/1-money.png" -geometry +0+0 -composite \
  "$shots/3-time.png" -geometry +$x+$drop -composite \
  "$shots/2-define.png" -geometry +0+$y -composite \
  "$shots/4-color.png" -geometry +$x+$((y + drop)) -composite \
  -trim +repage "$shots/sheet.png"
mkdir -p docs
cwebp -quiet -q 85 -alpha_q 100 -m 6 "$shots/sheet.png" -o docs/showcase.webp
rm -rf "$shots"
echo docs/showcase.webp
