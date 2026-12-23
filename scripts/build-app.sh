#!/bin/sh
# 构建懒喵 LANMeow.app：编译 App 包（Release），组装成 .app，再做 ad-hoc 签名。
# 用法：scripts/build-app.sh [--debug] [--open]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONFIG=release
OPEN=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --open) OPEN=1 ;;
  esac
done

cd "$ROOT/App"
if [ "$CONFIG" = release ]; then
  # 避免依赖库的 __FILE__ 将开发机用户名和绝对路径写入发布包。
  swift build -c release -Xcc "-fmacro-prefix-map=$ROOT=." -Xcxx "-fmacro-prefix-map=$ROOT=."
else
  swift build -c "$CONFIG"
fi
BIN=$(swift build -c "$CONFIG" --show-bin-path)

PLIST="$ROOT/App/Support/Info.plist"
APP_NAME=$(plutil -extract CFBundleDisplayName raw "$PLIST")
EXECUTABLE=$(plutil -extract CFBundleExecutable raw "$PLIST")
case "$APP_NAME" in ''|*/*) echo "应用名称无效" >&2; exit 1 ;; esac
case "$EXECUTABLE" in ''|*/*) echo "可执行文件名无效" >&2; exit 1 ;; esac
# 在系统临时目录完成签名，避免项目所在的同步目录给 .app 和 .bundle 重新加上 FinderInfo。
STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
if [ "$CONFIG" = release ]; then
  # 只清理交付副本的调试符号，保留 SwiftPM 构建目录里的调试信息。
  strip -S -x "$APP/Contents/MacOS/$EXECUTABLE"
fi
cp "$PLIST" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Frameworks"
# 保留 Sparkle 的版本链接、安装助手和 XPC 服务及其原签名。
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$ROOT/App/.build/artifacts/sparkle/Sparkle/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
# Core 的资源包括脚本模板、落地页、客户端清单和图标。
cp -R "$BIN/ProxyBeamCore_ProxyBeamCore.bundle" "$APP/Contents/Resources/"
# 应用图标：有 Xcode 时把 AppIcon.icon 编译成 Assets.car 和 AppIcon.icns；
# 没有 Xcode 就用仓库里预先导出的 AppIcon.icns。
ICON_SRC="$ROOT/App/Support/AppIcon.icon"
if [ -d "$ICON_SRC" ] && xcrun --find actool >/dev/null 2>&1; then
  xcrun actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 27.0 \
    --app-icon AppIcon --output-partial-info-plist "$STAGING/partial.plist" "$ICON_SRC" >/dev/null
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
elif [ -f "$ROOT/App/Support/AppIcon.icns" ]; then
  cp "$ROOT/App/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
else
  echo "找不到应用图标，请检查 App/Support 下的 AppIcon.icon 和 AppIcon.icns" >&2
  exit 1
fi

# actool 输出和下载来的素材带扩展属性，不清掉 codesign 会报 “resource fork ... not allowed”
xattr -cr "$APP"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
OUTPUT="$ROOT/build/$APP_NAME.app"
mkdir -p "$ROOT/build"
rm -rf "$OUTPUT"
mv "$APP" "$OUTPUT"
echo "已生成：$OUTPUT"

if [ "$OPEN" = 1 ]; then
  open "$OUTPUT"
fi
