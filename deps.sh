#!/bin/sh
# Unpacks AzaUI at the commit in deps.lock into .deps/ (ignored): it isn't published yet, and azalab-1 gets only
# this folder. Usage: ./deps.sh [latest]
set -eu
cd "$(dirname "$0")"
[ "${1:-}" != latest ] || echo "ui $(git -C ~/aza/ui rev-parse rebuild)" > deps.lock
rev=$(sed -n 's/^ui //p' deps.lock)
[ "$(cat .deps/ui/.rev 2>/dev/null || true)" != "$rev" ] || exit 0
rm -rf .deps/ui; mkdir -p .deps/ui
git -C ~/aza/ui archive "$rev" | tar -xm -C .deps/ui
echo "$rev" > .deps/ui/.rev
