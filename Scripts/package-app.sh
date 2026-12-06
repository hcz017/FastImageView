#!/bin/bash
# 打包 FastImageView.app 并安装到 /Applications（或自定义目标目录）。
# 用法：
#   Scripts/package-app.sh [目标目录]          安装到目标目录，不生成 zip（默认）
#   Scripts/package-app.sh --zip [目标目录]   同时生成 zip 到目标目录
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# --- 参数解析 ---
PACKAGE_ZIP=false
POSITIONAL=()
for arg in "$@"; do
    case "$arg" in
        -z|--zip) PACKAGE_ZIP=true ;;
        -h|--help)
            sed -n '2,4p' "$0"; exit 0 ;;
        *) POSITIONAL+=("$arg") ;;
    esac
done
DEST_DIR="${POSITIONAL[0]:-/Applications}"

APP_NAME="FastImageView"
BUNDLE="$ROOT/$APP_NAME.app"
ICON="$ROOT/AppIcon.icns"
PLIST_SRC="$ROOT/Support/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST_SRC")
ZIP_NAME="$APP_NAME-v${VERSION}-macos.zip"

cd "$ROOT"

echo "==> 构建 release"
swift build -c release

echo "==> 组装 $APP_NAME.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp ".build/release/$APP_NAME" "$BUNDLE/Contents/MacOS/$APP_NAME"

echo "==> strip 调试符号"
strip "$BUNDLE/Contents/MacOS/$APP_NAME"

# Always take Support/Info.plist so CFBundleDocumentTypes stay registered for Finder “Open With”.
if [ ! -f "$PLIST_SRC" ]; then
    echo "缺少 $PLIST_SRC" >&2
    exit 1
fi
cp "$PLIST_SRC" "$BUNDLE/Contents/Info.plist"

if [ -f "$ICON" ]; then
    cp "$ICON" "$BUNDLE/Contents/Resources/AppIcon.icns"
    plutil -replace CFBundleIconFile -string AppIcon "$BUNDLE/Contents/Info.plist"
fi

echo "==> ad-hoc 签名"
codesign --force --deep --sign - "$BUNDLE"
codesign --verify "$BUNDLE"

echo "==> 安装到 $DEST_DIR"
ditto "$BUNDLE" "$DEST_DIR/$APP_NAME.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST_DIR/$APP_NAME.app"

if [ "$PACKAGE_ZIP" = true ]; then
    echo "==> 压缩 zip -> $DEST_DIR/$ZIP_NAME"
    rm -f "$DEST_DIR/$ZIP_NAME"
    ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "$DEST_DIR/$ZIP_NAME"
    echo "完成：$DEST_DIR/$APP_NAME.app + $DEST_DIR/$ZIP_NAME"
else
    echo "完成：$DEST_DIR/$APP_NAME.app"
fi
