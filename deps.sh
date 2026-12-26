#!/bin/sh
# Puts what deps.lock names into .deps/ (ignored): the speech engine, built, and AzaUI unpacked, for it isn't published yet, and azalab-1 gets only
# this folder. Usage: ./deps.sh [latest]
set -eu
cd "$(dirname "$0")"
[ "${1:-}" != latest ] || { echo "ui $(git -C ~/aza/ui rev-parse rebuild)"; grep '^transcribe ' deps.lock; } > .deps/lock.new
[ "${1:-}" != latest ] || mv .deps/lock.new deps.lock
# The speech engine, built once at its commit into one library: C++, on the graphics chip.
speech=$(sed -n 's/^transcribe //p' deps.lock)
if [ "$(cat .deps/transcribe/.rev 2>/dev/null || true)" != "$speech" ] || [ ! -f Resources/default.metallib ]; then
  rm -rf .deps/transcribe .deps/transcribe.src; git clone -q --filter=blob:none https://github.com/anomalyco/transcribe.cpp .deps/transcribe.src
  (cd .deps/transcribe.src && git checkout -q "$speech" && cmake -B b -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_EXAMPLES=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=OFF -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 >/dev/null && cmake --build b -j 8 >/dev/null)
  mkdir -p .deps/transcribe/lib; cp -R .deps/transcribe.src/include .deps/transcribe/
  libtool -static -o .deps/transcribe/lib/libtranscribe.a $(find .deps/transcribe.src/b -name '*.a') 2>/dev/null
  # The graphics chip's code, compiled here: made on the Mac it takes twenty seconds after every update.
  find .deps/transcribe.src/b -name '*.metallib' -exec cp {} Resources/ \;
  rm -rf .deps/transcribe.src; echo "$speech" > .deps/transcribe/.rev
fi
rev=$(sed -n 's/^ui //p' deps.lock)
[ "$(cat .deps/ui/.rev 2>/dev/null || true)" != "$rev" ] || exit 0
rm -rf .deps/ui; mkdir -p .deps/ui
git -C ~/aza/ui archive "$rev" | tar -xm -C .deps/ui
echo "$rev" > .deps/ui/.rev
