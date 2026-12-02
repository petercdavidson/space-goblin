#!/bin/bash
# Builds "Space Goblin.app" using only the Xcode Command Line Tools.
# The app is assembled in ./build, then copied to $OUTPUT_DIR (a Dropbox folder by default,
# so it syncs to other Macs). Override with: OUTPUT_DIR=/some/folder ./build.sh
#   ./build.sh            release build
#   ./build.sh --install  also copy the app to /Applications
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Space Goblin"
APP="build/$APP_NAME.app"
OUTPUT_DIR="${OUTPUT_DIR-$HOME/Library/CloudStorage/Dropbox-Personal/My Scripts and Utilities}"

echo "▸ Compiling (release)…"
BIN="$(swift build -c release --show-bin-path)/SpaceGoblin"
# Info.plist is embedded at link time, but SwiftPM doesn't relink when only the plist changes,
# so remove the old executable to make sure a version bump always lands in the binary.
rm -f "$BIN"
swift build -c release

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

if [ -n "$OUTPUT_DIR" ]; then
    if [ -d "$OUTPUT_DIR" ]; then
        echo "▸ Copying to $OUTPUT_DIR…"
        # Copy beside the old app first, then swap, so Dropbox never syncs a half-written app.
        STAGE="$OUTPUT_DIR/.$APP_NAME.app.new"
        rm -rf "$STAGE"
        ditto "$APP" "$STAGE"
        rm -rf "$OUTPUT_DIR/$APP_NAME.app"
        mv "$STAGE" "$OUTPUT_DIR/$APP_NAME.app"
        echo "✓ Built $OUTPUT_DIR/$APP_NAME.app"
    else
        echo "⚠ $OUTPUT_DIR not found; the app is only in $APP" >&2
    fi
fi

if [ "${1:-}" = "--install" ]; then
    echo "▸ Installing to /Applications…"
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" /Applications/
    echo "✓ Installed /Applications/$APP_NAME.app"
elif [ -z "$OUTPUT_DIR" ]; then
    echo "✓ Built $APP"
fi
