#!/bin/bash
# The switcher's order, end to end: builds the app, then has it open real
# windows in two helper apps, move them the ways a person does, and check
# after each step that ⌘Tab would list them as Windows' Alt-Tab does.
#
# Run through `open` so the check has the app's own Accessibility grant.
# Takes about 20 seconds; the helper windows come and go on screen.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-$(./build.sh | tail -1)}"
REPORT="$(mktemp -t switcher-check)"
open -W -n "$APP" --args --check-switcher "$REPORT"
cat "$REPORT"
tail -1 "$REPORT" | grep -qx PASS
