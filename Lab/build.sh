#!/bin/bash
# Builds what is named (default: the app and the index's lab) in the rebuild's lane; the whole output goes to .build/log.
cd "$(dirname "$0")/.."; mkdir -p .build; export AZA_WITHOUT_ACCOUNT=1; [ ! -x deps.sh ] || ./deps.sh
~/aza/rebuild/build.sh sh -c 'for p in "$@"; do swift build -c release --product $p || exit 1; done' - ${@:-files-lab Spotlight} > .build/log 2>&1; rc=$?
sed 's/\x1b\[[0-9;]*m//g' .build/log | grep -aE "^/.*error:|fatal error|Stack dump|^[0-9]+\.\s|Build |undefined" | sort -u | cut -c1-260 | head -${LINES_MAX:-25}; exit $rc
