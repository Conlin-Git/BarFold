#!/bin/bash
# Only package and test locally. Publishing is an explicit scripts/release.sh action.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -f "$2" ]] || { echo '用法：Tools/release.sh 1.0.1 Notes.md';exit 1; }
source scripts/release.conf
[[ "$identity" =~ ^[A-Fa-f0-9]{40}$ && "${BARFOLD_SIGN_IDENTITY:-$identity}" == "$identity" ]] || {
    echo '发版需使用 scripts/release.conf 指定的 BarFold 证书。' >&2; exit 1;
}
version=$1
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
old=$(plutil -extract CFBundleShortVersionString raw Info.plist)
number=$(plutil -extract CFBundleVersion raw Info.plist)
if [[ "$version" != "$old" ]]; then
    [[ "$(printf '%s\n%s\n' "$version" "$old" | sort -V | tail -1)" == "$version" ]] || exit 1
    plutil -replace CFBundleVersion -string "$((number+1))" Info.plist
    plutil -replace CFBundleShortVersionString -string "$version" Info.plist
fi
out="$PWD/${out//VERSION/$version}"
"${build_command[@]}"
Tests/run.sh
Tools/package.sh "$PWD/$app" "$out" "$2"
source scripts/hosted.sh
hosted_archive package
Tests/updates.sh
echo "本地校验完成，尚未发布。附件清单保存在 $out/release-assets.txt"
