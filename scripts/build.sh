#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
APP_PATH="$INSTALL_DIR/SFTP Mounter.app"
BINARY="$APP_PATH/Contents/MacOS/SFTPMounter"
PLIST="$ROOT_DIR/resources/Info.plist"
MIN_OS="$(plutil -extract LSMinimumSystemVersion raw "$PLIST")"
HOST_ARCH="$(uname -m)"

mkdir -p "$ROOT_DIR/.build"
WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/build-XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
export TMPDIR="$WORK_DIR/"
ICONSET_DIR="$WORK_DIR/AppIcon.iconset"

compile_arch() {
  swiftc -Osize -parse-as-library -target "$1-apple-macos$MIN_OS" \
    -module-name SFTPMounter -module-cache-path "$ROOT_DIR/.build/module-cache" \
    -framework SwiftUI -framework AppKit \
    "$ROOT_DIR/src/SFTPMounter.swift" -o "$WORK_DIR/$1"
}

compile_arch "$HOST_ARCH"
OUTPUT="$WORK_DIR/$HOST_ARCH"
if [[ "${1:-}" == --universal ]]; then
  case "$HOST_ARCH" in
    arm64) OTHER_ARCH=x86_64 ;;
    x86_64) OTHER_ARCH=arm64 ;;
    *) echo "Unsupported architecture: $HOST_ARCH" >&2; exit 1 ;;
  esac
  if command -v lipo >/dev/null && compile_arch "$OTHER_ARCH"; then
    lipo -create "$OUTPUT" "$WORK_DIR/$OTHER_ARCH" -output "$WORK_DIR/universal"
    lipo "$WORK_DIR/universal" -verify_arch arm64 x86_64
    OUTPUT="$WORK_DIR/universal"
  else
    echo "Cannot build for $OTHER_ARCH or lipo unavailable. Building for $HOST_ARCH only." >&2
  fi
fi

strip -x "$OUTPUT"
swift -module-cache-path "$ROOT_DIR/.build/module-cache" "$ROOT_DIR/scripts/make-icon.swift" "$ICONSET_DIR"

if [[ "$INSTALL_DIR" == /Applications ]]; then
  pkill -x SFTPMounter 2>/dev/null || true
  sleep 0.3
fi

mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
mv -f "$OUTPUT" "$BINARY"
ICON="$APP_PATH/Contents/Resources/AppIcon.icns"
if ! iconutil -c icns "$ICONSET_DIR" -o "$ICON"; then
  echo "iconutil failed. Using the 512 px icon via sips." >&2
  sips -s format icns "$ICONSET_DIR/icon_256x256@2x.png" --out "$ICON"
fi
cp "$PLIST" "$APP_PATH/Contents/Info.plist"
xattr -cr "$APP_PATH"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

echo "BUILD_OK: $APP_PATH"
du -sh "$APP_PATH" "$BINARY" "$APP_PATH/Contents/Resources/AppIcon.icns"
