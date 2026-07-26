#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Microsoft Mail Reader"
TEST_SRC_NAME="NativeMailReaderLogicTests.swift"
BUILD_DIR="$ROOT_DIR/native-build"
DIST_DIR="$ROOT_DIR/dist-native"
APP_PATH="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
EXECUTABLE="$MACOS_DIR/$APP_NAME"
INSTALL_PATH="/Applications/$APP_NAME.app"
INSTALL_APP="${INSTALL_APP:-1}"
FINAL_APP_PATH="$APP_PATH"
CODESIGN_IDENTITY="${MMR_CODESIGN_IDENTITY:-}"
ICON_NAME="MicrosoftMailReader"
ICONSET_DIR="$BUILD_DIR/$ICON_NAME.iconset"
ICON_PNG="$BUILD_DIR/$ICON_NAME-1024.png"
ICON_FILE="$RESOURCES_DIR/$ICON_NAME.icns"

cd "$ROOT_DIR"

echo "备份判定: 不需要备份；本脚本只写入 native-build、dist-native。INSTALL_APP=1 时会覆盖安装 /Applications/$APP_NAME.app；用户配置目录不改。"

SWIFTC="$(xcrun --find swiftc)"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
rm -rf "$BUILD_DIR" "$APP_PATH"
mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

SRC_FILES=()
while IFS= read -r swift_file; do
  SRC_FILES+=("$swift_file")
done < <(find "$ROOT_DIR" -maxdepth 1 -name '*.swift' ! -name "$TEST_SRC_NAME" | sort)

if [ "${#SRC_FILES[@]}" -eq 0 ]; then
  echo "未找到应用 Swift 源文件，构建中止。" >&2
  exit 1
fi

echo "编译 ${#SRC_FILES[@]} 个 Swift 源文件。"

"$SWIFTC" \
  -swift-version 5 \
  -O \
  -parse-as-library \
  -sdk "$MACOS_SDK" \
  -target arm64-apple-macosx15.0 \
  "${SRC_FILES[@]}" \
  -o "$EXECUTABLE"

cp "$ROOT_DIR/.env.example" "$RESOURCES_DIR/.env.example"

PYTHON_BIN="${PYTHON_BIN:-$(command -v python3)}"
"$PYTHON_BIN" - "$ICON_PNG" <<'PY'
from __future__ import annotations

import struct
import sys
import zlib
from pathlib import Path


SIZE = 1024
OUT = Path(sys.argv[1])
TRANSPARENT = (0, 0, 0, 0)
BACKGROUND = (247, 248, 250, 255)
BORDER = (214, 218, 224, 255)
COLORS = (
    (242, 80, 34, 255),
    (127, 186, 0, 255),
    (0, 164, 239, 255),
    (255, 185, 0, 255),
)


def in_rounded_rect(x: int, y: int, left: int, top: int, right: int, bottom: int, radius: int) -> bool:
    if x < left or x >= right or y < top or y >= bottom:
        return False
    cx = left + radius if x < left + radius else right - radius - 1 if x >= right - radius else x
    cy = top + radius if y < top + radius else bottom - radius - 1 if y >= bottom - radius else y
    return (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius


pixels = bytearray(TRANSPARENT * SIZE * SIZE)


def set_pixel(x: int, y: int, color: tuple[int, int, int, int]) -> None:
    offset = (y * SIZE + x) * 4
    pixels[offset:offset + 4] = bytes(color)


def draw_rounded_rect(left: int, top: int, right: int, bottom: int, radius: int, color: tuple[int, int, int, int]) -> None:
    for y in range(top, bottom):
        for x in range(left, right):
            if in_rounded_rect(x, y, left, top, right, bottom, radius):
                set_pixel(x, y, color)


draw_rounded_rect(80, 80, 944, 944, 184, BORDER)
draw_rounded_rect(88, 88, 936, 936, 176, BACKGROUND)

tile = 338
gap = 34
start = (SIZE - (tile * 2 + gap)) // 2
positions = (
    (start, start),
    (start + tile + gap, start),
    (start, start + tile + gap),
    (start + tile + gap, start + tile + gap),
)
for (left, top), color in zip(positions, COLORS):
    draw_rounded_rect(left, top, left + tile, top + tile, 24, color)


def chunk(kind: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


rows = []
stride = SIZE * 4
for row in range(SIZE):
    rows.append(b"\x00" + bytes(pixels[row * stride:(row + 1) * stride]))

png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(b"".join(rows), 9))
png += chunk(b"IEND", b"")
OUT.write_bytes(png)
PY

mkdir -p "$ICONSET_DIR"
sips -z 16 16 "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32 "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64 "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256 "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512 "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$ICON_PNG" "$ICONSET_DIR/icon_512x512@2x.png"
iconutil -c icns "$ICONSET_DIR" -o "$ICON_FILE"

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
  <key>CFBundleIconFile</key>
  <string>$ICON_NAME</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.3.12</string>
  <key>CFBundleVersion</key>
  <string>24</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

chmod +x "$EXECUTABLE"
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
if [ -z "$CODESIGN_IDENTITY" ]; then
  if [ "$INSTALL_APP" = "1" ]; then
    CODESIGN_IDENTITY="$("$ROOT_DIR/ensure_local_codesign_cert.sh")"
  else
    CODESIGN_IDENTITY="-"
  fi
fi
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP_PATH" >/dev/null
codesign --verify --deep --strict "$APP_PATH"

if [ "$INSTALL_APP" = "1" ]; then
  if pgrep -f "^$INSTALL_PATH/Contents/MacOS/$APP_NAME" >/dev/null 2>&1; then
    pkill -f "^$INSTALL_PATH/Contents/MacOS/$APP_NAME" || true
    sleep 1
  fi

  /usr/bin/rsync -a --delete "$APP_PATH/" "$INSTALL_PATH/"
  codesign --verify --deep --strict "$INSTALL_PATH"
  FINAL_APP_PATH="$INSTALL_PATH"
  rm -rf "$APP_PATH" "$BUILD_DIR"
  echo "已安装: $INSTALL_PATH"
  echo "已清理构建副本，仅保留 /Applications 主入口。"
else
  echo "跳过安装: INSTALL_APP=0"
fi

echo "构建完成: $FINAL_APP_PATH"
echo "验收通过: 原生 SwiftUI .app bundle 存在，入口可执行，Info.plist 有效，签名校验通过。"
