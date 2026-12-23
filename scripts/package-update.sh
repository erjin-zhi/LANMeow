#!/bin/sh
# 构建并签名同一份 GitHub Release 的三个附件，不上传。
set -eu
cd "$(dirname "$0")/.."
./scripts/build-app.sh

tools=App/.build/artifacts/sparkle/Sparkle/bin
plist=App/Support/Info.plist
name=$(plutil -extract CFBundleDisplayName raw "$plist")
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
account=$(plutil -extract CFBundleIdentifier raw "$plist")
key=$("$tools/generate_keys" --account "$account" -p)
if [ "$key" != "$(plutil -extract SUPublicEDKey raw "$plist")" ]; then
  echo "钥匙串里的更新签名密钥与懒喵公钥不匹配。" >&2
  exit 1
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
zip="LANMeow-v$version-macOS-$(lipo -archs "build/$name.app/Contents/MacOS/LANMeow").zip"
ditto -c -k --norsrc --noextattr --keepParent "build/$name.app" "$stage/$zip"
ditto -x -k "$stage/$zip" "$stage/check"
codesign --verify --deep --strict "$stage/check/$name.app"

repo=https://github.com/erjin-zhi/LANMeow
prefix="$repo/releases/download/v$version/"
"$tools/generate_appcast" --account "$account" --download-url-prefix "$prefix" \
  --link "$repo/releases/tag/v$version" --maximum-deltas 0 "$stage"
feed="$stage/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
test "$(xmllint --xpath 'string(/rss/channel/item/enclosure/@url)' "$feed")" = "$prefix$zip"
signature=$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --account "$account" --verify "$stage/$zip" "$signature"
(cd "$stage" && shasum -a 256 "$zip" > "$zip.sha256")

out="build/releases/v$version"
mkdir -p "$out"
cp "$stage/$zip" "$stage/$zip.sha256" "$feed" "$out/"
echo "已验证发布附件，发布 v$version 时请一起上传以下文件："
printf '%s\n' "$out/$zip" "$out/$zip.sha256" "$out/appcast.xml"
