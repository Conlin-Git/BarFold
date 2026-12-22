#!/bin/bash
# 默认仅在本机生成并检查发版文件。只有 publish 访问 GitHub。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.conf

fail() { echo "$*" >&2; exit 1; }
action=${1:-package}
notes=${2:-Notes.md}
[[ $# -le 2 ]] || fail '用法：scripts/release.sh [package|verify|publish] [说明文件]'
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] ||
    fail '版本或代码签名指纹无效。'
case "$action" in
    package) exec Tools/release.sh "$version" "$notes" ;;
    verify|publish) ;;
    *) fail '用法：scripts/release.sh [package|verify|publish] [说明文件]' ;;
esac

tag="v$version"
out="$PWD/${out//VERSION/$version}"
archive=${zip//VERSION/$version}
base="https://github.com/$repo/releases/download/$tag"
if [[ "$action" == publish ]]; then
    [[ -s "$notes" && -z "$(git status --porcelain)" ]] ||
        fail '请先准备发版说明并提交全部改动。'
    head=$(git rev-parse --verify HEAD)
    branch=$(git symbolic-ref --short HEAD)
    remote=$(gh api "repos/$repo/git/ref/heads/$branch" --jq '.object.sha')
    [[ "$remote" == "$head" ]] || fail "请先将当前提交推送到 $repo 的 $branch 分支。"
    if git show-ref --verify --quiet "refs/tags/$tag"; then
        [[ "$(git rev-parse "refs/tags/$tag^{commit}")" == "$head" ]] ||
            fail "本机 $tag 指向不同的提交。"
    fi
    releases=$(gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[].tag_name')
    if grep -Fxq "$tag" <<<"$releases"; then fail "$tag 已发布或存在草稿，停止重复发布。"; fi
    flags=(--repo "$repo" --target "$head" --title "$name $version" --notes-file "$notes")
    refs=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq '.[].ref')
    if grep -Fxq "refs/tags/$tag" <<<"$refs"; then
        [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" == "$head" ]] ||
            fail "远端 $tag 指向不同的提交。"
        flags+=(--verify-tag)
    fi
    # 打包后可以提交及推送，但参与构建的源码必须保持不变。
    shasum -a 256 "$plist" Sources/*.swift Resources/*.lproj/*.strings Resources/OtohaSettings.json Tools/{Icon.swift,build.sh,bootstrap.sh} scripts/release.conf |
        cmp - "$out/build-inputs.sha256" || fail '构建输入已变化，请重新打包。'
else
    notes=""
fi

expected=$(plutil -extract SUPublicEDKey raw "$plist")
[[ -n "$expected" && "$("$bin/generate_keys" --account "$account" -p)" == "$expected" ]] ||
    fail '更新公钥与发版钥匙串不匹配。'
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$bundle_id" ]] || fail '应用标识不匹配。'
[[ "$(plutil -extract SUFeedURL raw "$plist")" == "https://github.com/$repo/releases/latest/download/appcast.xml" ]] ||
    fail '应用更新地址与发布仓库不一致。'
work=$(mktemp -d "$out/.verify.XXXXXX")
trap 'rm -rf "$work"' EXIT
signer="$bin/sign_update"
"$signer" --account "$account" --verify "$out/appcast.xml"

# 仅按签名清单中允许的文件名构造上传列表，避免上传离线套件、调试符号和日志。
python3 - "$out" "$archive" "$base" "$version" "$build" "$signer" "$account" "$notes" > "$work/assets" <<'PY'
import re, subprocess, sys, xml.etree.ElementTree as ET
from pathlib import Path

directory, archive, base, version, build, signer, account, notes = sys.argv[1:]
out = Path(directory)
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
def require(condition, message):
    if not condition:
        raise SystemExit(message)

feed = ET.parse(out/'appcast.xml')
items = feed.findall('channel/item')
require(len(items) == 1, '清单需要且仅允许一个版本')
item = items[0]
require(item.findtext(ns+'shortVersionString') == version and item.findtext(ns+'version') == build,
        '清单与 Info.plist 版本不匹配')
require(item.findtext(ns+'minimumSystemVersion') == '13.0', '清单最低系统版本错误')
if notes:
    require(item.findtext('description') == Path(notes).read_text().strip(), '说明文件与已签名的清单不一致')
full, delta = item.findall('enclosure'), item.findall(ns+'deltas/enclosure')
require(len(full) == 1 and len(delta) <= 1 and len(list(feed.iter('enclosure'))) == 1 + len(delta),
        '清单归档数量异常')
assets = [archive, archive+'.sig', 'appcast.xml']
for entry in full + delta:
    url = entry.get('url', '')
    filename = url.rsplit('/', 1)[-1]
    require(url == base + '/' + filename, '归档地址必须指向当前版本的 GitHub Release')
    signature = entry.get(ns+'edSignature', '')
    require(re.fullmatch(r'[A-Za-z0-9+/]{86}==', signature), '无效的 Ed25519 签名')
    if entry is full[0]:
        require(filename == archive, '安装包名称不匹配')
        require(signature == (out/(archive+'.sig')).read_text().strip(), 'ZIP 签名附件与清单不一致')
    else:
        require(re.fullmatch(re.escape('BarFold-'+version)+r'-from-\d+\.\d+\.\d+\.delta', filename),
                '增量包名称不匹配')
        require(0 < int(entry.get(ns+'deltaFrom', '0')) < int(build), '增量起始构建号无效')
        assets.append(filename)
    path = out/filename
    require(path.stat().st_size == int(entry.get('length', '-1')), '归档长度不匹配')
    subprocess.run([signer, '--account', account, '--verify', str(path), signature],
                   check=True, stdout=sys.stderr)
for filename in assets:
    path = out/filename
    require(path.is_file() and not path.is_symlink(), '发版附件必须是普通文件')
    print(path)
PY
cmp "$work/assets" "$out/release-assets.txt" || fail '附件列表与签名清单不匹配。'
assets=()
while IFS= read -r asset; do assets+=("$asset"); done < "$work/assets"
source scripts/hosted.sh
hosted_archive verify
assets+=("$out/Otoha-$name-$version.zip" "$out/Otoha-$name-$version.zip.sig")

ditto -x -k "$out/$archive" "$work/extracted"
target="$work/extracted/$name.app"
codesign --verify --deep --strict "-R=$requirement" "$target"
cmp "$plist" "$target/Contents/Info.plist"
python3 - "$target" "$PWD" <<'PY'
from pathlib import Path
import sys
markers = [(str(Path.home())+'/').encode(), (sys.argv[2]+'/').encode(),
           b'-----BEGIN PRIVATE KEY-----', b'-----BEGIN RSA PRIVATE KEY-----']
for item in Path(sys.argv[1]).rglob('*'):
    if not item.is_symlink() and item.is_file():
        data = item.read_bytes()
        if any(marker in data for marker in markers):
            raise SystemExit(f'{item.name} 含本机路径或私钥标记，停止发版。')
PY
printf '已验证 %s\n' "${assets[@]}"

if [[ "$action" == publish ]]; then
    cmp "$target/Contents/MacOS/$name" "$app/Contents/MacOS/$name" ||
        fail '本机构建与待发布 ZIP 中的程序不一致，请重新打包。'
    cmp "$target/Contents/Resources/$name.icns" "$app/Contents/Resources/$name.icns" ||
        fail '本机构建与待发布 ZIP 中的图标不一致，请重新打包。'
    [[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$head" ]] ||
        fail '验证期间提交或工作区已变化。'
    gh release create "$tag" "${assets[@]}" "${flags[@]}"
    gh release download "$tag" --repo "$repo" --pattern appcast.xml --dir "$work/remote"
    cmp "$out/appcast.xml" "$work/remote/appcast.xml" ||
        fail '已创建 Release，线上清单与本地文件不一致，请核查。'
    echo "已核验 $tag 的线上签名清单。"
fi
