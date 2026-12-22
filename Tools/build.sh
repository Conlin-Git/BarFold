#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.conf
if [[ "${BARFOLD_SIGN_IDENTITY:-}" == - ]]; then
    identity=-
elif [[ ! "$identity" =~ ^[A-Fa-f0-9]{40}$ || "${BARFOLD_SIGN_IDENTITY:-$identity}" != "$identity" ]]; then
    echo '请核对 scripts/release.conf 中的 BarFold 证书指纹。' >&2
    exit 1
fi
vendor="$PWD/Vendor/Sparkle"
[[ -d "$vendor/Sparkle.framework" ]] || Tools/bootstrap.sh
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
out="$PWD/${out//VERSION/$version}"
mkdir -p "$out" Build/cache
stage=$(mktemp -d "$PWD/Build/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
shasum -a 256 "$plist" Sources/*.swift Resources/*.lproj/*.strings Resources/OtohaSettings.json Tools/{Icon.swift,build.sh,bootstrap.sh} scripts/release.conf > "$stage/build-inputs.sha256"
staged_app="$stage/$name.app"
c="$staged_app/Contents"
mkdir -p "$c"/{Frameworks,Resources,MacOS}
ditto "$vendor/Sparkle.framework" "$c/Frameworks/Sparkle.framework"
cp "$vendor/LICENSE" "$c/Resources/Sparkle-LICENSE.txt"
cp "$plist" "$c/Info.plist"
if [[ ! -f Build/BarFold.icns || Tools/Icon.swift -nt Build/BarFold.icns ]]; then
    xcrun swift -module-cache-path Build/cache Tools/Icon.swift Build/BarFold.iconset
    iconutil -c icns -o Build/BarFold.icns Build/BarFold.iconset
fi
cp Build/BarFold.icns "$c/Resources/"
for strings in Resources/*.lproj; do ditto "$strings" "$c/Resources/${strings##*/}"; done
sources=("$PWD"/Sources/*.swift)
(cd "$stage" && xcrun swiftc -swift-version 6 -O -wmo -num-threads 3 -g -target arm64-apple-macos13.0 -module-name BarFold -module-cache-path "$OLDPWD/Build/cache" -F "$vendor" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks "${sources[@]}" -o BarFold)
[[ -d "$stage/BarFold.dSYM" ]] || dsymutil "$stage/BarFold" -o "$stage/BarFold.dSYM"
ditto "$stage/BarFold.dSYM" "$out/BarFold.app.dSYM"
strip -S "$stage/BarFold"
mv "$stage/BarFold" "$c/MacOS/"
if [[ "$identity" != "-" ]]; then
    sp="$c/Frameworks/Sparkle.framework/Versions/B"
    for code in "$sp/XPCServices/Installer.xpc" "$sp/XPCServices/Downloader.xpc" "$sp/Autoupdate" "$sp/Updater.app" "$sp"; do
        codesign --force --sign "$identity" --preserve-metadata=identifier,entitlements,flags "$code"
    done
fi
codesign --force --sign "$identity" "$staged_app"
if [[ "$identity" == - ]]; then
    codesign --verify --strict --deep "$staged_app"
else
    codesign --verify --strict --deep "-R=$requirement" "$staged_app"
fi
shasum -a 256 -c "$stage/build-inputs.sha256" >/dev/null
if [[ -d "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$staged_app" "$app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
    exit 1
fi
mv "$stage/build-inputs.sha256" "$out/"
codesign -dr - "$app"
