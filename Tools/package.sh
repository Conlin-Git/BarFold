#!/bin/bash
# Package a built application and write the signed appcast for the selected release.
# Usage: package.sh [app] [output folder] <release notes file, or the notes as text>
# Only use the latest earlier archive for a delta if the app identity is unchanged.
# BARFOLD_DELTA_FROM=<zip> picks another base, BARFOLD_DELTA_FROM= (empty) turns deltas off.
# release-assets.txt lists GitHub assets only. The local kit has its own signed feed.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.conf
app="${1:-$PWD/$app}"
notes_arg="${3:-}"
if [[ -f "$notes_arg" ]]; then notes=$(cat "$notes_arg"); else notes="$notes_arg"; fi
if [[ -z "${notes//[[:space:]]/}" ]]; then
    echo "缺少发版说明：package.sh <app> <输出目录> <说明文件或文字>" >&2
    exit 1
fi
signer="$bin/sign_update"
delta_tool="$bin/BinaryDelta"
[[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || exit 1
codesign --verify --deep --strict "-R=$requirement" "$app"
key=$("$bin/generate_keys" --account "$account" -p)
[[ -n "$key" && "$key" == "$(plutil -extract SUPublicEDKey raw "$app/Contents/Info.plist")" ]] || { echo "公钥与本机发布身份不匹配"; exit 1; }
cmp "$plist" "$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || exit 1
name=${zip//VERSION/$version}
base="https://github.com/$repo/releases/download/v$version"
out="${2:-$PWD/${out//VERSION/$version}}"
mkdir -p "$out"
work=$(mktemp -d "$out/.package.XXXXXX")
trap 'rm -rf "$work"' EXIT
kit="$work/BarFold-Updates"
mkdir "$kit"
ditto -c -k --norsrc --keepParent "$app" "$kit/$name"
sig=$("$signer" --account "$account" -p "$kit/$name")
"$signer" --account "$account" --verify "$kit/$name" "$sig"
printf '%s\n' "$sig" > "$work/$name.sig"
printf '%s\n' "$out/$name" "$out/$name.sig" "$out/appcast.xml" > "$work/release-assets.txt"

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
    ditto -x -k "$previous" "$work/old"
    old_app="$work/old/BarFold.app"
    if ! codesign --verify --deep --strict "-R=$requirement" "$old_app" 2>/dev/null ||
        [[ "$(plutil -extract SUPublicEDKey raw "$old_app/Contents/Info.plist")" != "$key" ]]; then
        echo "旧包的代码签名或更新公钥不匹配，本版只生成完整包。"
        previous=""
    fi
fi
if [[ -n "$previous" && -x "$delta_tool" ]]; then
    ditto -x -k "$kit/$name" "$work/new"
    old_build=$(plutil -extract CFBundleVersion raw "$old_app/Contents/Info.plist")
    old_version=$(plutil -extract CFBundleShortVersionString raw "$old_app/Contents/Info.plist")
    [[ "$old_build" =~ ^[1-9][0-9]*$ && "$old_build" -lt "$build" &&
       "$old_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$old_version" != "$version" &&
       "$(printf '%s\n%s\n' "$old_version" "$version" | sort -V | head -1)" == "$old_version" ]] ||
        { echo "版本号和构建号必须递增。"; exit 1; }
    delta="BarFold-${version}-from-${old_version}.delta"
    "$delta_tool" create "$old_app" "$work/new/BarFold.app" "$kit/$delta"
    # Prove the delta rebuilds the new app from the old one before publishing it.
    "$delta_tool" apply "$old_app" "$work/applied.app" "$kit/$delta"
    [[ $(tree_digest "$work/new/BarFold.app") == $(tree_digest "$work/applied.app") ]] || { echo "增量包还原出的 app 与新版本不一致" >&2; exit 1; }
    codesign --verify --deep --strict "-R=$requirement" "$work/applied.app"
    delta_sig=$("$signer" --account "$account" -p "$kit/$delta")
    "$signer" --account "$account" --verify "$kit/$delta" "$delta_sig"
    # Sparkle skips the delta when the installed Sparkle framework differs from the one it was made against.
    sparkle="$old_app/Contents/Frameworks/Sparkle.framework"
    sparkle_size=$(stat -f %z "$sparkle/Versions/Current/Sparkle")
    sparkle_locales=$(cd "$sparkle/Versions/Current/Resources" && ls -d *.lproj 2>/dev/null | sed 's/\.lproj$//' | grep -vx -e en -e Base | head -7 | paste -sd, - || true)
    echo "增量包 ${delta}，$(stat -f %z "$kit/$delta") 字节（完整包 $(stat -f %z "$kit/$name") 字节），从 ${old_version}（build ${old_build}）升级"
    echo "$out/$delta" >> "$work/release-assets.txt"
fi

python3 - "$kit" "$name" "$base" "$build" "$version" "$sig" "$notes" "$delta" "$delta_sig" "$old_build" "$sparkle_size" "$sparkle_locales" <<'PY'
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
X.ElementTree(rss).write(out.parent/'appcast.xml',encoding='utf-8',xml_declaration=True)
for e in item.iter('enclosure'):
    e.set('url', './'+e.get('url').rsplit('/',1)[1])
X.ElementTree(rss).write(out/'appcast.xml',encoding='utf-8',xml_declaration=True)
PY

for feed in "$work/appcast.xml" "$kit/appcast.xml"; do
    "$signer" --account "$account" "$feed"
    "$signer" --account "$account" --verify "$feed"
done
local_zip="BarFold-Updates-$version.zip"
ditto -c -k --norsrc --keepParent "$kit" "$work/$local_zip"
mv -f "$kit/$name" "$work/$name.sig" "$work/$local_zip" "$out/"
if [[ -n "$delta" ]]; then mv -f "$kit/$delta" "$out/"; fi
mv -f "$work/appcast.xml" "$work/release-assets.txt" "$out/"
echo "发版附件和离线升级套件已生成 $out"
