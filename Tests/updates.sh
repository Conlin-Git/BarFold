#!/bin/bash
# Check the real Sparkle information-only cycle, without installing or launching the status bar.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/Build/BarFold.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
out="$PWD/Build/Release-$version"
work=$(mktemp -d "$PWD/Build/check.XXXXXX")
signer="$PWD/Vendor/Sparkle/bin/sign_update"
ditto -x -k "$out/BarFold-Updates-$version.zip" "$work"
feed="$work/BarFold-Updates"
"$signer" --account Conlin-BarFold --verify "$feed/appcast.xml"
python3 - "$feed" "$signer" <<'PY'
import sys,pathlib,subprocess,xml.etree.ElementTree as ET
root=pathlib.Path(sys.argv[1])
for e in ET.parse(root/'appcast.xml').iter('enclosure'):
    archive=root/e.get('url')
    assert archive.resolve().parent==root.resolve() and archive.stat().st_size==int(e.get('length'))
    sig=e.get('{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature')
    cmd=[sys.argv[2],'--account','Conlin-BarFold','--verify']
    subprocess.run(cmd+[str(archive),sig],check=True)
    bad=root/'tampered.zip'
    bad.write_bytes(archive.read_bytes()+b'changed')
    if subprocess.run(cmd+[str(bad),sig],capture_output=True).returncode==0:
        raise RuntimeError('accepted modified archive')
    print('PASS · 已验证归档和长度，拒绝修改包',archive.name)
PY
ditto -x -k "$feed/BarFold-$version.zip" "$work/extracted"
target="$work/extracted/BarFold.app"
codesign --verify --strict --deep "$target"
codesign -dr - "$target" 2>&1 | grep -F 'certificate leaf'
"$target/Contents/MacOS/BarFold" --check-feed "$feed" | tee "$work/current.log" | grep '^CURRENT'
# A temporary older test build differs only in its version metadata. Never distribute it.
ditto "$target" "$work/Older.app"
plutil -replace CFBundleVersion -string "$((build-1))" "$work/Older.app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 0.9.0 "$work/Older.app/Contents/Info.plist"
codesign --force --sign "${BARFOLD_SIGN_IDENTITY:-Misaka Self Signed}" "$work/Older.app"
"$work/Older.app/Contents/MacOS/BarFold" --check-feed "$feed" | tee "$work/old.log" | grep -F "UPDATE $version"
mkdir "$work/bad"
sed 's/BarFold/BarXold/g' "$feed/appcast.xml" > "$work/bad/appcast.xml"
if "$target/Contents/MacOS/BarFold" --check-feed "$work/bad" > "$work/bad.log" 2>&1; then
    echo '错误：未拒绝被篡改的清单';exit 1
fi
grep '^ERROR' "$work/bad.log"
echo "PASS · 当前版本、旧版发现新版、损坏签名清单拒绝"
