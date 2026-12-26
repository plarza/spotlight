#!/bin/bash
# Type errors only, in seconds and without a build's lane: Lab/types.sh. Needs one build before it, for the packages.
cd "$(dirname "$0")/.."; web="-Xcc -fmodule-map-file=$(find .build/out .build/checkouts/libwebp-Xcode -name '*.modulemap' | grep -i webp | head -1) -Xcc -I.build/checkouts/libwebp-Xcode/include"
mkdir -p .build/types; [ -z "$(find Sources/Files Sources/CFiles -newer .build/types/Files.swiftmodule 2>/dev/null)" ] && [ -f .build/types/Files.swiftmodule ] || nice swiftc -emit-module -emit-module-path .build/types/Files.swiftmodule -parse-as-library -swift-version 6 -module-name Files -I Sources/CFiles/include Sources/Files/*.swift 2>&1 | grep error: 
nice swiftc -typecheck -parse-as-library -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  -enable-upcoming-feature MemberImportVisibility -module-name Spotlight -I .build/types -I .build/out/Products/Release -I Sources/CFiles/include -I Sources/Private -I Sources/Transcribe $web $(find Sources/Spotlight -name '*.swift') 2>&1 | grep -A4 "error:" | head -${1:-80}
