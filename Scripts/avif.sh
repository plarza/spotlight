#!/bin/bash
# Builds libavif with libaom's AV1 encoder, NEON and all, into
# Vendor/avif.xcframework, which the app links statically.
#
# ImageIO can write AVIF but only with half-resolution colour (4:2:0), which
# smears coloured text in screenshots; libavif writes full colour (4:4:4).
# SDWebImage's libaom package leaves out the ARM code and runs several times
# slower, so it is built here from the upstream sources at pinned versions.
#
#   Scripts/avif.sh      builds it unless it is already there (build.sh runs this)
set -euo pipefail
cd "$(dirname "$0")/.."
AVIF_TAG="v1.4.2"   # its ext/ pins libaom (v3.14.1)
OUT="Vendor/avif.xcframework"
STAMP="Vendor/avif.version"
[ -d "$OUT" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$AVIF_TAG" ] && exit 0

WORK="Vendor/.avif-build"
rm -rf "$WORK" "$OUT"
mkdir -p "$WORK"
git clone -q -c advice.detachedHead=false --depth 1 -b "$AVIF_TAG" https://github.com/AOMediaCodec/libavif.git "$WORK/src"
cmake -S "$WORK/src" -B "$WORK/out" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 \
  -DBUILD_SHARED_LIBS=OFF -DAVIF_CODEC_AOM=LOCAL -DAVIF_CODEC_AOM_DECODE=OFF -DAVIF_CODEC_AOM_ENCODE=ON \
  -DAVIF_LIBYUV=OFF -DAVIF_LIBSHARPYUV=OFF -DAVIF_LIBXML2=OFF -DAVIF_BUILD_APPS=OFF -DAVIF_BUILD_TESTS=OFF >/dev/null
cmake --build "$WORK/out" --parallel "$(sysctl -n hw.ncpu)" >/dev/null

# One archive: libavif and the aom it was built against.
AOM="$(find "$WORK" -name libaom.a -path '*build.libavif*' -o -name libaom.a -path '*_deps*' | head -1)"
libtool -static -o "$WORK/libavif-aom.a" "$WORK/out/libavif.a" "$AOM"
mkdir -p "$WORK/include/avif"
cp "$WORK/src/include/avif/avif.h" "$WORK/include/avif/"
cat > "$WORK/include/module.modulemap" <<'EOF'
module libavif {
    header "avif/avif.h"
    export *
}
EOF
xcodebuild -create-xcframework -library "$WORK/libavif-aom.a" -headers "$WORK/include" -output "$OUT" >/dev/null
echo "$AVIF_TAG" > "$STAMP"
rm -rf "$WORK"
echo "$OUT"
