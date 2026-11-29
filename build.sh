#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="四叶草双开器"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

xcrun swiftc -swift-version 5 -O \
  -target "arm64-apple-macos12.0" \
  -sdk "$SDK_PATH" \
  Sources/Duplicator.swift Sources/ContentView.swift Sources/AppMain.swift \
  -o "$APP_DIR/Contents/MacOS/AppDuplicator" \
  -framework SwiftUI -framework AppKit

cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

# 编译启动器组件（供 QQ 等改签名后会自校验崩溃的 App 使用）
xcrun swiftc -swift-version 5 -O \
  -target "arm64-apple-macos12.0" \
  -sdk "$SDK_PATH" \
  Sources/Launcher.swift \
  -o "$APP_DIR/Contents/Resources/Launcher" \
  -framework AppKit
chmod +x "$APP_DIR/Contents/Resources/Launcher"

# 生成图标
xcrun swift scripts/make_icon.swift "$BUILD_DIR/icon_1024.png"
ICONSET="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for SIZE in 16 32 128 256 512; do
  sips -z $SIZE $SIZE "$BUILD_DIR/icon_1024.png" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
  sips -z $((SIZE * 2)) $((SIZE * 2)) "$BUILD_DIR/icon_1024.png" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET" "$BUILD_DIR/icon_1024.png"

xattr -cr "$APP_DIR"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep "$APP_DIR"

echo "构建完成：$(pwd)/$APP_DIR"
