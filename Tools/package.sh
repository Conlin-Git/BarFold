#!/bin/bash
# Package a built application and write the signed appcast for the selected release.
# Usage: package.sh [app] [output folder] <release notes file, or the notes as text>
# A delta from the previous release (the newest Build/Release-*/BarFold-[0-9]*.zip older than this version) is added when one exists;
# BARFOLD_DELTA_FROM=<zip> picks another base, BARFOLD_DELTA_FROM= (empty) turns deltas off.
# The local files to distribute are listed one per line in <output folder>/release-assets.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/Build/BarFold.app}"
out="${2:-$PWD/Build/Release}"
notes_arg="${3:-}"
if [[ -f "$notes_arg" ]]; then notes=$(cat "$notes_arg"); else notes="$notes_arg"; fi
if [[ -z "${notes//[[:space:]]/}" ]]; then
    echo "缺少发版说明：package.sh <app> <输出目录> <说明文件或文字>" >&2
    exit 1
fi
signer="$PWD/Vendor/Sparkle/bin/sign_update"
delta_tool="$PWD/Vendor/Sparkle/bin/BinaryDelta"
codesign --verify --deep --strict "$app"
codesign -dr - "$app" 2>&1 | grep -q 'certificate leaf' || { echo "禁止打包临时签名"; exit 1; }
key=$("$PWD/Vendor/Sparkle/bin/generate_keys" --account Conlin-BarFold -p)
[[ "$key" == "$(plutil -extract SUPublicEDKey raw "$app/Contents/Info.plist")" ]] || { echo "公钥与本机发布身份不匹配"; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
name="BarFold-${version}.zip"
base="."
mkdir -p "$out"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/$name"
sig=$("$signer" --account Conlin-BarFold -p "$out/$name")
"$signer" --account Conlin-BarFold --verify "$out/$name" "$sig"
printf '%s\n' "$out/$name" "$out/appcast.xml" > "$out/release-assets.txt"

# Delta from the previous release.
if [[ -n "${BARFOLD_DELTA_FROM+set}" ]]; then
    previous="$BARFOLD_DELTA_FROM"
else
    previous=""
    for zip in "$PWD"/Build/Release-*/BarFold-[0-9]*.zip; do
        [[ -f "$zip" ]] || continue
        v=$(basename "$zip" .zip); v=${v#BarFold-}
        [[ "$v" != "$version" && $(printf '%s\n%s\n' "$v" "$version" | sort -V | head -1) == "$v" ]] || continue
        if [[ -z "$previous" ]]; then previous="$zip"; continue; fi
        p=$(basename "$previous" .zip); p=${p#BarFold-}
        [[ $(printf '%s\n%s\n' "$p" "$v" | sort -V | tail -1) == "$v" ]] && previous="$zip"
    done
fi
# Paths, permissions, symlink targets and file contents of a bundle, as one hash.
tree_digest() {
    (cd "$1" && { find . -print0 | sort -z | xargs -0 stat -f '%N %Lp %HT %Y'
                  find . -type f -print0 | sort -z | xargs -0 shasum -a 256; } | shasum -a 256)
}
delta="" delta_sig="" old_build="" old_version="" sparkle_size="" sparkle_locales=""
if [[ -z "$previous" ]]; then
    echo "没有上一个版本的完整包，只出完整包。"
elif [[ ! -x "$delta_tool" ]]; then
    echo "找不到 Sparkle 的 BinaryDelta，只出完整包。" >&2
else
    work=$(mktemp -d "${TMPDIR:-/tmp}/barfold-delta.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    # Both sides come from the archives, exactly as users install them.
    ditto -x -k "$previous" "$work/old"
    ditto -x -k "$out/$name" "$work/new"
    old_app="$work/old/BarFold.app"
    old_build=$(plutil -extract CFBundleVersion raw "$old_app/Contents/Info.plist")
    [[ "$old_build" -lt "$build" ]] || { echo "构建号必须递增"; exit 1; }
    old_version=$(plutil -extract CFBundleShortVersionString raw "$old_app/Contents/Info.plist")
    delta="BarFold-${version}-from-${old_version}.delta"
    rm -f "$out/$delta"
    "$delta_tool" create "$old_app" "$work/new/BarFold.app" "$out/$delta"
    # Prove the delta rebuilds the new app from the old one before publishing it.
    "$delta_tool" apply "$old_app" "$work/applied.app" "$out/$delta"
    [[ $(tree_digest "$work/new/BarFold.app") == $(tree_digest "$work/applied.app") ]] || { echo "增量包还原出的 app 与新版本不一致" >&2; exit 1; }
    codesign --verify --deep --strict "$work/applied.app"
    delta_sig=$("$signer" --account Conlin-BarFold -p "$out/$delta")
    "$signer" --account Conlin-BarFold --verify "$out/$delta" "$delta_sig"
    # Sparkle skips the delta when the installed Sparkle framework differs from the one it was made against.
    sparkle="$old_app/Contents/Frameworks/Sparkle.framework"
    sparkle_size=$(stat -f %z "$sparkle/Versions/Current/Sparkle")
    sparkle_locales=$(cd "$sparkle/Versions/Current/Resources" && ls -d *.lproj 2>/dev/null | sed 's/\.lproj$//' | grep -vx -e en -e Base | head -7 | paste -sd, - || true)
    echo "增量包 ${delta}，$(stat -f %z "$out/$delta") 字节（完整包 $(stat -f %z "$out/$name") 字节），从 ${old_version}（build ${old_build}）升级"
    echo "$out/$delta" >> "$out/release-assets.txt"
fi

python3 - "$out" "$name" "$base" "$build" "$version" "$sig" "$notes" "$delta" "$delta_sig" "$old_build" "$sparkle_size" "$sparkle_locales" <<'PY'
import sys,pathlib,xml.etree.ElementTree as X
out,name,base,build,version,signature,notes,delta,delta_sig,old_build,sparkle_size,sparkle_locales=sys.argv[1:]
out=pathlib.Path(out)
ns='http://www.andymatuschak.org/xml-namespaces/sparkle'
X.register_namespace('sparkle',ns)
rss=X.Element('rss',version='2.0');channel=X.SubElement(rss,'channel')
X.SubElement(channel,'title').text='BarFold';item=X.SubElement(channel,'item')
X.SubElement(item,'title').text='BarFold '+version
X.SubElement(item,'description',{'{'+ns+'}format':'plain-text'}).text=notes.strip()
for key,value in [('version',build),('shortVersionString',version),('minimumSystemVersion','26.0')]:
    X.SubElement(item,'{'+ns+'}'+key).text=value
X.SubElement(item,'enclosure',{'url':base+'/'+name,'type':'application/octet-stream','length':str((out/name).stat().st_size),'{'+ns+'}edSignature':signature})
if delta:
    attributes={'url':base+'/'+delta,'{'+ns+'}deltaFrom':old_build,'length':str((out/delta).stat().st_size),
                'type':'application/octet-stream','{'+ns+'}edSignature':delta_sig}
    if sparkle_size: attributes['{'+ns+'}deltaFromSparkleExecutableSize']=sparkle_size
    if sparkle_locales: attributes['{'+ns+'}deltaFromSparkleLocales']=sparkle_locales
    X.SubElement(X.SubElement(item,'{'+ns+'}deltas'),'enclosure',attributes)
X.indent(rss)
X.ElementTree(rss).write(out/'appcast.xml',encoding='utf-8',xml_declaration=True)
PY

"$signer" --account Conlin-BarFold "$out/appcast.xml"
"$signer" --account Conlin-BarFold --verify "$out/appcast.xml"
kit=$(mktemp -d "$PWD/Build/kit.XXXXXX")
mkdir -p "$kit/BarFold-Updates"
while IFS= read -r file; do cp "$file" "$kit/BarFold-Updates/"; done < "$out/release-assets.txt"
ditto -c -k --keepParent "$kit/BarFold-Updates" "$out/BarFold-Updates-$version.zip"
echo "本地分发文件已生成 $out"
