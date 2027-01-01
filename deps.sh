#!/bin/sh
# Puts what deps.lock names into .deps/ (ignored): the speech engine, built, and AzaUI, from the copy beside this one or from the forge.
# Usage: ./deps.sh [latest]
set -eu
cd "$(dirname "$0")"
[ "${1:-}" != latest ] || { echo "ui $(git -C ~/aza/std rev-parse main)"; grep -v '^ui ' deps.lock; } > .deps/lock.new
[ "${1:-}" != latest ] || mv .deps/lock.new deps.lock
# The speech engine, built once at its commit into one library: C++, on the graphics chip.
speech=$(sed -n 's/^transcribe //p' deps.lock)
# transcribe.patch is our faster engine: the words from the stored 8-bit weights on the fast cores, and the sound on better-fitting graphics kernels.
built="$speech $(shasum -a 256 < transcribe.patch | cut -c1-16)"
if [ "$(cat .deps/transcribe/.rev 2>/dev/null || true)" != "$built" ] || [ ! -f Resources/default.metallib ]; then
  rm -rf .deps/transcribe .deps/transcribe.src; git clone -q --filter=blob:none https://github.com/anomalyco/transcribe.cpp .deps/transcribe.src
  (cd .deps/transcribe.src && git checkout -q "$speech" && git apply ../../transcribe.patch && cmake -B b -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_EXAMPLES=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=OFF -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 >/dev/null && cmake --build b -j 8 >/dev/null)
  mkdir -p .deps/transcribe/lib; cp -R .deps/transcribe.src/include .deps/transcribe/
  rm -rf .deps/ggml; cp -R .deps/transcribe.src/ggml .deps/ggml
  libtool -static -o .deps/transcribe/lib/libtranscribe.a $(find .deps/transcribe.src/b -name '*.a') 2>/dev/null
  # The graphics chip's code, compiled here: made on the Mac it takes twenty seconds after every update.
  find .deps/transcribe.src/b -name '*.metallib' -exec cp {} Resources/ \;
  rm -rf .deps/transcribe.src; echo "$built" > .deps/transcribe/.rev
fi
# What reads meaning, of words and pictures: llama.cpp, on the speech engine's own ggml, so there is one of it in the app and both have its faster kernels.
llama=$(sed -n 's/^llama //p' deps.lock)
if [ "$(cat .deps/llama/.rev 2>/dev/null || true)" != "$llama $built sight" ]; then
  rm -rf .deps/llama .deps/llama.src; mkdir -p .deps/llama.src .deps/llama/include
  curl -fsSL "https://github.com/ggml-org/llama.cpp/archive/$llama.tar.gz" | tar -xz --strip-components 1 -C .deps/llama.src
  rm -rf .deps/llama.src/ggml; cp -R .deps/ggml .deps/llama.src/ggml
  # Its half that hears stays on the disk: a third of a gigabyte nothing here asks for.
  sed -i '' 's/res.v->proj_type == PROJECTOR_TYPE_GEMMA3NV;/(res.v->proj_type == PROJECTOR_TYPE_GEMMA3NV || res.v->proj_type == PROJECTOR_TYPE_GEMMA4V);/' .deps/llama.src/tools/mtmd/mtmd-model.cpp
  grep -q "GEMMA3NV || res.v" .deps/llama.src/tools/mtmd/mtmd-model.cpp
  (cd .deps/llama.src && cmake -B b -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_COMMON=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_SERVER=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=OFF -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DCMAKE_CXX_FLAGS=-w >/dev/null && cmake --build b -j 8 --target llama mtmd >/dev/null)
  cp .deps/llama.src/include/llama.h .deps/llama.src/tools/mtmd/mtmd.h .deps/llama.src/ggml/include/*.h .deps/llama/include/
  libtool -static -o .deps/transcribe/lib/libllama.a $(find .deps/llama.src/b -name libllama.a -o -name libmtmd.a -o -name libvendor-hash.a) 2>/dev/null
  rm -rf .deps/llama.src; echo "$llama $built sight" > .deps/llama/.rev
fi
rev=$(sed -n 's/^ui //p' deps.lock)
[ "$(cat .deps/ui/.rev 2>/dev/null || true)" != "$rev" ] || exit 0
rm -rf .deps/ui; mkdir -p .deps/ui
ui=${AZA_UI:-$HOME/aza/std}
if git -C "$ui" cat-file -e "$rev" 2>/dev/null; then git -C "$ui" archive "$rev" | tar -xm -C .deps/ui
else rm -rf .deps/ui.git; git clone -q --bare https://git.aza.network/aza/std .deps/ui.git; git -C .deps/ui.git archive "$rev" | tar -xm -C .deps/ui; rm -rf .deps/ui.git; fi
echo "$rev" > .deps/ui/.rev
