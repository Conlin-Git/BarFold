#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Build/cache
xcrun swiftc -target arm64-apple-macos13.0 -module-cache-path Build/cache -swift-version 6 Sources/Layout.swift Sources/Interaction.swift Tests/main.swift -o Build/LayoutTests
Build/LayoutTests
xcrun swiftc -target arm64-apple-macos13.0 -module-cache-path Build/cache -swift-version 6 Sources/Layout.swift Sources/Interaction.swift Sources/Discovery.swift Tests/DiscoveryTests.swift -o Build/DiscoveryTests
Build/DiscoveryTests
plutil -lint Info.plist
python3 Tests/strings.py
for f in Tools/*.sh Tests/*.sh; do bash -n "$f"; done
