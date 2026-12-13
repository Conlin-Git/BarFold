#!/bin/bash
# Isolated AppKit harness. Never run the app delegate or install real status items.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Build/cache
flags=()
if [[ "${BARFOLD_ASAN:-0}" == 1 ]]; then flags+=(-sanitize=address -g); fi
xcrun swiftc -swift-version 6 -target arm64-apple-macos13.0 -module-cache-path Build/cache -D BARFOLD_TESTING \
  -F "$PWD/Vendor/Sparkle" -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
  ${flags[@]+"${flags[@]}"} Sources/*.swift Tests/{StripTests,RuntimeTests}.swift -o Build/RuntimeTests
Build/RuntimeTests "$@"
