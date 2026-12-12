#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${BARFOLD_SIGN_IDENTITY:-Misaka Self Signed}"
vendor="$PWD/Vendor/Sparkle"
[[ -d "$vendor/Sparkle.framework" ]] || Tools/bootstrap.sh
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
out="$PWD/Build/Release-$version"
mkdir -p "$out" Build/cache
stage=$(mktemp -d "$PWD/Build/stage.XXXXXX")
app="$stage/BarFold.app"
c="$app/Contents"
mkdir -p "$c"/{Frameworks,Resources,MacOS}
ditto "$vendor/Sparkle.framework" "$c/Frameworks/Sparkle.framework"
cp "$vendor/LICENSE" "$c/Resources/Sparkle-LICENSE.txt"
cp Info.plist "$c/"
if [[ ! -f Build/BarFold.icns || Tools/Icon.swift -nt Build/BarFold.icns ]]; then
    xcrun swift -module-cache-path Build/cache Tools/Icon.swift Build/BarFold.iconset
    iconutil -c icns -o Build/BarFold.icns Build/BarFold.iconset
fi
cp Build/BarFold.icns "$c/Resources/"
sources=("$PWD"/Sources/*.swift)
(cd "$stage" && xcrun swiftc -swift-version 6 -O -wmo -num-threads 3 -g -target arm64-apple-macos26.0 -module-name BarFold -module-cache-path "$OLDPWD/Build/cache" -F "$vendor" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks "${sources[@]}" -o BarFold)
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
codesign --force --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
if [[ -d Build/BarFold.app ]]; then mv Build/BarFold.app "$stage/previous.app"; fi
mv "$app" Build/BarFold.app
codesign -dr - Build/BarFold.app
