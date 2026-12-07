#!/usr/bin/env bash
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "用法: bash Scripts/png-to-icns.sh <1024x1024图片路径.png|jpg>"
  exit 1
fi

SRC_IMG="$1"
ICONSET="Assets/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

for SIZE in 16 32 128 256 512; do
  DOUBLE=$((SIZE * 2))
  sips -z "$SIZE" "$SIZE" -s format png "$SRC_IMG" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
  sips -z "$DOUBLE" "$DOUBLE" -s format png "$SRC_IMG" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o Assets/AppIcon.icns
rm -rf "$ICONSET"
echo "已将 $SRC_IMG 转换为 Assets/AppIcon.icns"
