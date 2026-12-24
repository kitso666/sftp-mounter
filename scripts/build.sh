#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
APP_NAME="SFTP Mounter.app"
APP_PATH="$INSTALL_DIR/$APP_NAME"
ICONSET_DIR="$ROOT_DIR/.build/AppIcon.iconset"

mkdir -p "$ROOT_DIR/.build"

# Gracefully stop running GUI instance before replacing the app bundle
pkill -x SFTPMounter 2>/dev/null || true
sleep 0.3

mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"

swiftc -Osize -parse-as-library \
  -framework SwiftUI -framework AppKit \
  "$ROOT_DIR/src/SFTPMounter.swift" \
  -o "$APP_PATH/Contents/MacOS/SFTPMounter"

strip -x "$APP_PATH/Contents/MacOS/SFTPMounter"

rm -rf "$ICONSET_DIR"
swift "$ROOT_DIR/scripts/make-icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_PATH/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

cp "$ROOT_DIR/resources/Info.plist" "$APP_PATH/Contents/Info.plist"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

echo "BUILD_OK: $APP_PATH"
du -sh "$APP_PATH" "$APP_PATH/Contents/MacOS/SFTPMounter" "$APP_PATH/Contents/Resources/AppIcon.icns"
