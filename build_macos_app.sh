#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Microsoft Mail Reader"
SRC_FILE="$ROOT_DIR/NativeMailReaderApp.swift"
BUILD_DIR="$ROOT_DIR/native-build"
DIST_DIR="$ROOT_DIR/dist-native"
APP_PATH="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
EXECUTABLE="$MACOS_DIR/$APP_NAME"
INSTALL_PATH="/Applications/$APP_NAME.app"
INSTALL_APP="${INSTALL_APP:-1}"

cd "$ROOT_DIR"

echo "备份判定: 不需要备份；本脚本只写入 native-build、dist-native。INSTALL_APP=1 时会覆盖安装 /Applications/$APP_NAME.app；用户配置目录不改。"

SWIFTC="$(xcrun --find swiftc)"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
rm -rf "$BUILD_DIR" "$APP_PATH"
mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

"$SWIFTC" \
  -swift-version 5 \
  -O \
  -parse-as-library \
  -sdk "$MACOS_SDK" \
  -target arm64-apple-macosx15.0 \
  "$SRC_FILE" \
  -o "$EXECUTABLE"

cp "$ROOT_DIR/.env.example" "$RESOURCES_DIR/.env.example"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>com.evans.microsoft-mail-reader.native</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.1.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

chmod +x "$EXECUTABLE"
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
codesign --force --deep --sign - "$APP_PATH" >/dev/null
codesign --verify --deep --strict "$APP_PATH"

if [ "$INSTALL_APP" = "1" ]; then
  if pgrep -f "^$INSTALL_PATH/Contents/MacOS/$APP_NAME" >/dev/null 2>&1; then
    pkill -f "^$INSTALL_PATH/Contents/MacOS/$APP_NAME" || true
    sleep 1
  fi

  /usr/bin/rsync -a --delete "$APP_PATH/" "$INSTALL_PATH/"
  codesign --verify --deep --strict "$INSTALL_PATH"
  echo "已安装: $INSTALL_PATH"
else
  echo "跳过安装: INSTALL_APP=0"
fi

echo "构建完成: $APP_PATH"
echo "验收通过: 原生 SwiftUI .app bundle 存在，入口可执行，Info.plist 有效，签名校验通过。"
