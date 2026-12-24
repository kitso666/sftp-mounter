#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT_DIR/.build/dist"
VERSION="${VERSION:-$(plutil -extract CFBundleShortVersionString raw "$ROOT_DIR/resources/Info.plist")}"
if [[ ! "$VERSION" =~ ^[0-9][0-9A-Za-z.+-]*$ ]]; then
  echo "Invalid VERSION: $VERSION" >&2
  exit 1
fi

mkdir -p "$DIST"
WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/package-XXXXXX")"
STAGE="$WORK_DIR/stage"
MOUNT="$WORK_DIR/mount"
APP="SFTP Mounter.app"
MOUNTED=false
cleanup() {
  if [[ "$MOUNTED" == true ]]; then
    hdiutil detach "$MOUNT" || return 1
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
export TMPDIR="$WORK_DIR/"

INSTALL_DIR="$STAGE" "$ROOT_DIR/scripts/build.sh" --universal
ln -s /Applications "$STAGE/Applications"
BINARY="$STAGE/$APP/Contents/MacOS/SFTPMounter"
if command -v lipo >/dev/null; then
  ARCH="$(lipo -archs "$BINARY")"
  case "$ARCH" in
    "arm64 x86_64"|"x86_64 arm64") ARCH=universal ;;
    arm64|x86_64) ;;
    *) echo "Unexpected binary architecture" >&2; exit 1 ;;
  esac
else
  ARCH="$(uname -m)"
fi

NAME="SFTP-Mounter-v$VERSION-macos-$ARCH.dmg"
IMAGE="$WORK_DIR/$NAME"
hdiutil create -volname "SFTP Mounter" -srcfolder "$STAGE" -ov -format UDZO "$IMAGE"
codesign --force --sign - "$IMAGE"
codesign --verify --strict "$IMAGE"
hdiutil verify "$IMAGE"
(cd "$WORK_DIR" && shasum -a 256 "$NAME" > SHA256SUMS.txt)
mv -f "$IMAGE" "$WORK_DIR/SHA256SUMS.txt" "$DIST/"

mkdir "$MOUNT"
if ! hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DIST/$NAME"; then
  echo "Could not mount $NAME. Verify it on a Mac that allows disk image mounting before release." >&2
  exit 1
fi
MOUNTED=true
test -d "$MOUNT/$APP"
test -L "$MOUNT/Applications"
test "$(readlink "$MOUNT/Applications")" = /Applications
test -d "$MOUNT/Applications"
codesign --verify --deep --strict "$MOUNT/$APP"
hdiutil detach "$MOUNT"
MOUNTED=false

echo "DMG_OK: $DIST/$NAME"
