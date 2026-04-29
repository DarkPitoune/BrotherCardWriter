#!/bin/bash
# Dev build & launch. Builds debug, assembles app bundle in /tmp, opens it.
# For distributable DMGs, see package.sh.
set -e
cd "$(dirname "$0")"

ICNS="Sources/BrotherCardWriter/Resources/AppIcon.icns"
[ -f "$ICNS" ] || { echo "missing $ICNS — see tools/mask_squircle.swift to rebuild"; exit 1; }

swift build 2>&1

BIN=.build/arm64-apple-macosx/debug/BrotherCardWriter
APP=/tmp/BrotherCardWriter.app
MACOS=$APP/Contents/MacOS
RES=$APP/Contents/Resources

rm -rf "$APP"
mkdir -p "$MACOS" "$RES"

cp "$BIN" "$MACOS/BrotherCardWriter"
cp "$ICNS" "$RES/AppIcon.icns"

# Resource bundle (card_template.bin) sits next to the binary so Bundle.module finds it
if [ -d ".build/arm64-apple-macosx/debug/BrotherCardWriter_BrotherCardWriter.bundle" ]; then
    cp -r ".build/arm64-apple-macosx/debug/BrotherCardWriter_BrotherCardWriter.bundle" "$MACOS/"
fi

cp Sources/BrotherCardWriter/Info.plist "$APP/Contents/Info.plist"

# Refresh Finder's cached icon so the new one shows up
touch "$APP"

open "$APP"
