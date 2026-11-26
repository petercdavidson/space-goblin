#!/bin/bash
# Builds "Space Goblin.app" into ./build using only the Xcode Command Line Tools.
#   ./build.sh            release build
#   ./build.sh --install  also copy the app to /Applications
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Space Goblin"
APP="build/$APP_NAME.app"

echo "▸ Compiling (release)…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SpaceGoblin"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "▸ Generating app icon…"
    TMP="$(mktemp -d)"
    swift scripts/make_icon.swift "$TMP/icon_1024.png" >/dev/null
    ICONSET="$TMP/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        d=$((s * 2))
        sips -z $d $d "$TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
    rm -rf "$TMP"
fi

echo "▸ Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SpaceGoblin"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing (ad hoc)…"
codesign --force --sign - --timestamp=none "$APP" >/dev/null

if [ "${1:-}" = "--install" ]; then
    echo "▸ Installing to /Applications…"
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" /Applications/
    echo "✓ Installed /Applications/$APP_NAME.app"
else
    echo "✓ Built $APP"
fi
