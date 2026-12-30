#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Recapult"
BUNDLE_ID="com.recapult.Recapult"
MIN_SYSTEM_VERSION="14.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"
PKGINFO="$APP_CONTENTS/PkgInfo"

pkill -x "$APP_NAME" >/dev/null 2>&1 || true

swift build
BUILD_BINARY="$(swift build --show-bin-path)/$APP_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"
cp "$BUILD_BINARY" "$APP_BINARY"
chmod +x "$APP_BINARY"

# Build .icns from the source icon PNG
ICON_SRC="$ROOT_DIR/Sources/Recapult/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
ICONSET_TMP="$(mktemp -d)/Recapult.iconset"
mkdir -p "$ICONSET_TMP"
sips -z 16   16   "$ICON_SRC" --out "$ICONSET_TMP/icon_16x16.png"       >/dev/null
sips -z 32   32   "$ICON_SRC" --out "$ICONSET_TMP/icon_16x16@2x.png"    >/dev/null
sips -z 32   32   "$ICON_SRC" --out "$ICONSET_TMP/icon_32x32.png"       >/dev/null
sips -z 64   64   "$ICON_SRC" --out "$ICONSET_TMP/icon_32x32@2x.png"    >/dev/null
sips -z 128  128  "$ICON_SRC" --out "$ICONSET_TMP/icon_128x128.png"     >/dev/null
sips -z 256  256  "$ICON_SRC" --out "$ICONSET_TMP/icon_128x128@2x.png"  >/dev/null
sips -z 256  256  "$ICON_SRC" --out "$ICONSET_TMP/icon_256x256.png"     >/dev/null
sips -z 512  512  "$ICON_SRC" --out "$ICONSET_TMP/icon_256x256@2x.png"  >/dev/null
sips -z 512  512  "$ICON_SRC" --out "$ICONSET_TMP/icon_512x512.png"     >/dev/null
sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET_TMP/icon_512x512@2x.png"  >/dev/null
iconutil -c icns "$ICONSET_TMP" -o "$APP_RESOURCES/AppIcon.icns"

cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Recapult needs microphone access to transcribe your voice locally on this Mac.</string>
</dict>
</plist>
PLIST

printf 'APPL????' >"$PKGINFO"

# Bundle Python inference scripts for local `swift run` dev fallback
mkdir -p "$APP_RESOURCES/scripts"
cp "$ROOT_DIR/scripts/qwen_server.py"  "$APP_RESOURCES/scripts/"
cp "$ROOT_DIR/scripts/gemma_server.py" "$APP_RESOURCES/scripts/"

# Bundle frozen qwen_server binary if available (production — no Python needed).
# Place it under Resources/ so codesign doesn't try to sign every .py/.dist-info file.
# A thin shell wrapper in MacOS/ delegates to it.
FROZEN_BINARY="/tmp/dist/qwen_server/qwen_server"
FROZEN_INTERNAL="/tmp/dist/qwen_server/_internal"
if [ -f "$FROZEN_BINARY" ]; then
  echo "Bundling frozen qwen_server binary…"
  QWEN_RUNTIME="$APP_RESOURCES/qwen_server_dist"
  mkdir -p "$QWEN_RUNTIME"
  cp "$FROZEN_BINARY" "$QWEN_RUNTIME/qwen_server"
  chmod +x "$QWEN_RUNTIME/qwen_server"
  cp -R "$FROZEN_INTERNAL" "$QWEN_RUNTIME/_internal"

  # Shell wrapper in MacOS/ — codesign doesn't validate shell scripts as Mach-O
  WRAPPER="$APP_MACOS/qwen_server"
  cat > "$WRAPPER" <<'SH'
#!/bin/bash
DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$DIR/../Resources/qwen_server_dist/qwen_server" "$@"
SH
  chmod +x "$WRAPPER"
fi

/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

make_dmg() {
  VERSION="$(date +%Y%m%d)"
  DMG_NAME="${APP_NAME}-${VERSION}.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  DMG_TMP="$(mktemp -d)/dmg-staging"

  mkdir -p "$DMG_TMP"
  cp -R "$APP_BUNDLE" "$DMG_TMP/"
  ln -s /Applications "$DMG_TMP/Applications"

  rm -f "$DMG_PATH"
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_TMP" \
    -ov -format UDZO \
    "$DMG_PATH" >/dev/null

  rm -rf "$DMG_TMP"
  echo "DMG ready: $DMG_PATH"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 1
    pgrep -x "$APP_NAME" >/dev/null
    ;;
  --dmg|dmg)
    make_dmg
    ;;
  *)
    echo "usage: $0 [run|dmg|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac
