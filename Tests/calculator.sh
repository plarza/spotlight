#!/bin/bash
# The calculator, end to end: builds the app and asks it what the launcher
# shows for each search. Names that look like a unit and a number ("t3",
# "m3") are names, and a unit's power belongs to the unit alone. Takes about
# a minute, most of it the build.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-$(./build.sh | tail -1)}"

fail() { echo "FAIL: $1"; exit 1; }
answer() { "$APP/Contents/MacOS/Spotlight" --query "$1" | awk 'NR == 2 && /^    = / { sub(/^    = /, ""); sub(/    \(.*/, ""); print }'; }
expect() { local got; got="$(answer "$1")"; [ "$got" = "$2" ] || fail "“${1}” should be “${2}”, got “${got}”"; }
none() { local got; got="$(answer "$1")"; [ -z "$got" ] || fail "“${1}” should not be answered, got “${got}”"; }

for name in t3 m3 h2 s3 m2 "m²" "km 5" a4; do none "$name"; done
expect "3 m2" "32.2917 ft²"
expect "5 m^2" "53.8196 ft²"
expect "2 ft²" "0.185806 m²"
expect "3 m^2 in ft^2" "32.2917 ft²"
expect "2 km2" "0.772204 mi²"
expect "10 cm^3" "0.610237 in³"
expect "1h 30m" "1.5 h"
expect "1h 30m in min" "90 min"
expect "5 km" "3.10686 mi"
expect "5 ft 11 in in cm" "180.34 cm"
expect "pi 2" "6.2831853072"
expect "5²" "25"
expect "3 m * 2" "6 m"
echo PASS
