#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

APP_NAME="${APP_NAME:-NTFS Kit Pro}"
DMG_NAME="${DMG_NAME:-NTFSKitPro}"
APP_VERSION="${APP_VERSION:-1.0.1}"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
DMG_PATH="$BUILD_DIR/$DMG_NAME-$APP_VERSION.dmg"

if [ ! -d "$APP_BUNDLE" ]; then
  echo "错误：未找到 $APP_BUNDLE，请先执行 make app"
  exit 1
fi

STAGING_ROOT="$(mktemp -d /tmp/ntfskit_dmg.XXXXXX)"
trap 'rm -rf "$STAGING_ROOT"' EXIT

DMG_STAGING="$STAGING_ROOT/dmg_staging"
mkdir -p "$DMG_STAGING/.background"

cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
if [ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$DMG_STAGING/.VolumeIcon.icns"
fi

echo "[1/3] 生成 Retina DMG 安装界面背景图..."
swift "$PROJECT_DIR/Scripts/generate-dmg-bg.swift" \
  "$DMG_STAGING/.background/background.png" \
  "$BUILD_DIR/dmg_bg_preview.png"

echo "[2/3] 生成 Finder 窗口布局 (.DS_Store)..."
python3 "$PROJECT_DIR/Scripts/make-ds-store.py" \
  "$DMG_STAGING/.DS_Store" \
  "$APP_NAME" \
  "$APP_NAME.app"

echo "[3/3] 打包 $DMG_PATH..."
rm -f "$DMG_PATH"
RW_DMG="$STAGING_ROOT/rw.dmg"

for vol in /Volumes/"$APP_NAME"*; do
  [ -d "$vol" ] && hdiutil detach "$vol" -force >/dev/null 2>&1 || true
done

if hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGING" -ov -format UDRW -fs HFS+ "$RW_DMG" >/dev/null 2>&1; then
  MOUNT_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" 2>/dev/null || true)"
  MOUNT_POINT="$(echo "$MOUNT_OUTPUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
  if [ -n "$MOUNT_POINT" ] && [ -d "$MOUNT_POINT" ]; then
    osascript <<APPLESCRIPT >/dev/null 2>&1 || true
tell application "Finder"
    tell disk "$APP_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        set sidebar width of container window to 0
        set the bounds of container window to {200, 140, 860, 580}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 13
        set background picture of viewOptions to POSIX file "$MOUNT_POINT/.background/background.png"
        set position of item "$APP_NAME.app" of container window to {205, 196}
        set position of item "Applications" of container window to {455, 196}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
    sync
    hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" >/dev/null 2>&1 || true
  fi
  hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null 2>&1
  echo "DMG 打包完成（原生 hdiutil + Finder 定制界面）: $DMG_PATH"
else
  python3 "$PROJECT_DIR/Scripts/make-dmg.py" "$DMG_STAGING" "$DMG_PATH" "$APP_NAME"
  echo "DMG 打包完成（内置 UDZO 生成器 + .DS_Store 定制界面）: $DMG_PATH"
fi
