#!/bin/bash
# Build a release-mode .app, codesign ad-hoc, package as DMG.
# Output:
#   dist/Brother Card Writer.app
#   dist/BrotherCardWriter-<version>.dmg
#
# Usage:  ./package.sh
# Friends/family install: drag the app from the DMG into /Applications.
# First launch: right-click → Open → Open (because we're not notarised).

set -euo pipefail
cd "$(dirname "$0")"

# Allow CI to inject a version (e.g. derived from a git tag); fall back to the plist.
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Sources/BrotherCardWriter/Info.plist)}"
APP_NAME="Brother Card Writer"
DIST=dist
APP="$DIST/$APP_NAME.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"
DMG="$DIST/BrotherCardWriter-$VERSION.dmg"

echo "→ Building Brother Card Writer $VERSION"

# 1. Verify icon
ICNS_SRC=Sources/BrotherCardWriter/Resources/AppIcon.icns
[ -f "$ICNS_SRC" ] || { echo "missing $ICNS_SRC — see tools/mask_squircle.swift to rebuild"; exit 1; }

# 2. Release build
echo "  · swift build --configuration release"
swift build --configuration release --product BrotherCardWriter

BIN=$(swift build --configuration release --show-bin-path)/BrotherCardWriter
[ -f "$BIN" ] || { echo "binary not found: $BIN"; exit 1; }

# 3. Assemble app bundle
echo "  · assembling app bundle: $APP"
rm -rf "$DIST"
mkdir -p "$MACOS" "$RES"

cp "$BIN" "$MACOS/BrotherCardWriter"
cp Sources/BrotherCardWriter/Resources/AppIcon.icns "$RES/AppIcon.icns"
cp Sources/BrotherCardWriter/Info.plist "$APP/Contents/Info.plist"
# Stamp the resolved version into the bundle's plist so DMG and app agree.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
# Ship the format / protocol reference inside the bundle so the docs travel with the app.
cp docs/CARD_FORMAT.md "$RES/CARD_FORMAT.md"

# Resource bundle (card_template.bin). SwiftPM emits this as a loose bundle
# without an Info.plist; codesign refuses to sign that, so we add a minimal
# plist before bundling.
RESBUNDLE_SRC=$(swift build --configuration release --show-bin-path)/BrotherCardWriter_BrotherCardWriter.bundle
if [ -d "$RESBUNDLE_SRC" ]; then
    cp -r "$RESBUNDLE_SRC" "$MACOS/"
    cat > "$MACOS/BrotherCardWriter_BrotherCardWriter.bundle/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>fr.dhebrail.BrotherCardWriter.resources</string>
    <key>CFBundleName</key>
    <string>Resources</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
EOF
fi

# 4. Ad-hoc codesign so Gatekeeper doesn't reject outright on first run.
# Sign inner bundles first, then the outer app, so the outer signature covers them.
# (Without a Developer ID, friends will still need to right-click → Open the first time.)
echo "  · codesigning (ad-hoc)"
if [ -d "$MACOS/BrotherCardWriter_BrotherCardWriter.bundle" ]; then
    codesign --force --sign - "$MACOS/BrotherCardWriter_BrotherCardWriter.bundle"
fi
codesign --force --sign - "$APP"

# 5. Build a styled DMG: branded background, positioned icons, /Applications symlink.
echo "  · building DMG: $DMG"

# 5a. Render the installer background. The PNG is 1320×800 px tagged at
#     144 DPI, so Finder treats it as 660×400 points (matching the window)
#     and gets retina-sharp pixels at the same time.
BG_PNG="$DIST/dmg_background.png"
swift tools/build_dmg_background.swift "$BG_PNG" >/dev/null
# Belt-and-braces: ensure the PNG carries the 144 DPI metadata even if
# NSBitmapImageRep's PNG encoder skipped the pHYs chunk.
sips -s dpiHeight 144 -s dpiWidth 144 "$BG_PNG" >/dev/null

# 5b. Stage the volume contents.
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp "$BG_PNG" "$STAGE/.background/background.png"

# 5c. Build a writable DMG, mount it, run AppleScript to set the window
#     bounds, view options, background image, and icon positions, then unmount
#     and convert to a compressed read-only DMG.
RW_DMG="$DIST/_rw.dmg"
VOL_NAME="$APP_NAME $VERSION"
rm -f "$RW_DMG"

# Detach any stale mount of the same volume name so the new mount gets the
# expected name (otherwise macOS appends " 1" to disambiguate, and our
# AppleScript ends up addressing a non-existent disk).
if [ -d "/Volumes/$VOL_NAME" ]; then
    hdiutil detach "/Volumes/$VOL_NAME" -force >/dev/null 2>&1 || true
fi

hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE" \
    -ov -format UDRW \
    -fs HFS+ \
    "$RW_DMG" >/dev/null

# Mount and capture the actual mount point (volume name may be sanitized).
# hdiutil prints multiple /dev/ lines (one per partition); we want:
#   - MOUNT_DEV = the parent device (first /dev/ entry), since `hdiutil detach`
#     on the parent works for any partition layout.
#   - MOUNT_POINT = the line that actually contains /Volumes/, matched
#     directly so we don't pick up the GPT-only line that has no mount path.
#   - ACTUAL_VOL = the volume name as macOS actually mounted it (may differ
#     from $VOL_NAME if there was a name collision).
MOUNT_INFO=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")
MOUNT_DEV=$(echo "$MOUNT_INFO" | egrep '^/dev/' | head -n1 | awk '{print $1}')
MOUNT_POINT=$(echo "$MOUNT_INFO" | grep -oE '/Volumes/.+' | head -n1)
ACTUAL_VOL=$(basename "$MOUNT_POINT")

# Give Finder a moment to register the volume before we drive it.
sleep 1

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$ACTUAL_VOL"
        open
        delay 2
        tell container window
            set current view to icon view
            set toolbar visible to false
            set statusbar visible to false
            -- Window: outer bounds 660 wide × 422 tall (400 content + ~22 title bar).
            set the bounds to {200, 160, 860, 582}
        end tell
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 96
        set text size of theViewOptions to 12
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "$APP_NAME.app" of container window to {170, 200}
        set position of item "Applications" of container window to {490, 200}
        update without registering applications
        delay 2
        close
        delay 1
        -- Reopen so Finder writes the freshly-set bounds + view options into the
        -- volume's .DS_Store; otherwise the window may pop back to a stale size
        -- the next time someone opens the DMG.
        open
        delay 2
        set the bounds of container window to {200, 160, 860, 582}
        update without registering applications
        delay 2
        close
        delay 1
    end tell
end tell
APPLESCRIPT

# Persist the .DS_Store, then detach.
sync
sleep 2
hdiutil detach "$MOUNT_DEV" -quiet || hdiutil detach "$MOUNT_DEV" -force

# 5d. Convert to compressed read-only.
rm -f "$DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW_DMG"
rm -rf "$STAGE"

# 6. Sign the DMG too (some tooling expects this).
codesign --force --sign - "$DMG"

SIZE=$(du -h "$DMG" | cut -f1)
echo
echo "✓ Done."
echo "  App: $APP"
echo "  DMG: $DMG  ($SIZE)"
echo
echo "First-launch instructions for friends:"
echo "  1. Open the DMG, drag Brother Card Writer into Applications."
echo "  2. Right-click the app → Open → Open. (Required only the first time, since the app isn't notarised.)"
