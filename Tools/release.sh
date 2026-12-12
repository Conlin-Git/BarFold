#!/bin/bash
# Local packaging only. Private source pushes and distribution are separate.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -f "$2" ]] || { echo '用法：Tools/release.sh 1.0.1 Notes.md';exit 1; }
version=$1
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
old=$(plutil -extract CFBundleShortVersionString raw Info.plist)
number=$(plutil -extract CFBundleVersion raw Info.plist)
if [[ "$version" != "$old" ]]; then
    [[ "$(printf '%s\n%s\n' "$version" "$old" | sort -V | tail -1)" == "$version" ]] || exit 1
    plutil -replace CFBundleVersion -string "$((number+1))" Info.plist
    plutil -replace CFBundleShortVersionString -string "$version" Info.plist
fi
out="$PWD/Build/Release-$version"
Tools/build.sh
Tests/run.sh
Tools/package.sh "$PWD/Build/BarFold.app" "$out" "$2"
Build/BarFold.app/Contents/MacOS/BarFold --check-feed "$out" | grep '^CURRENT'
echo "检查完成，未联网发布。"
