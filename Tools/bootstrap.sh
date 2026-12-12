#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.10.1
archive=Build/Sparkle-$version.tar.xz
mkdir -p Build Vendor/Sparkle
if [[ ! -f "$archive" ]]; then
  curl -fL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.partial"
  mv "$archive.partial" "$archive"
fi
echo "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C Vendor/Sparkle
test -x Vendor/Sparkle/bin/sign_update
test -d Vendor/Sparkle/Sparkle.framework
