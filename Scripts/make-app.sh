#!/bin/sh
# Assembles MacCopy.app from the release build: a plain bundle with an Info.plist, signed
# ad hoc so it runs on this Mac. Distributing it needs proper signing; this script doesn't.
#
# The app carries Google's adb command in Contents/Resources/platform-tools, so the screen
# fallback works on a Mac with nothing installed. The zip is fetched once and cached under
# .build/, so repeat builds don't re-download it.
#
# Usage: Scripts/make-app.sh [OUTPUT-DIRECTORY]
#
# The bundle lands in OUTPUT-DIRECTORY, the repository's root folder unless said, so a copy to
# ship can be built without touching the one already running from there.

set -eu
cd "$(dirname "$0")/.."

APP_NAME="MacCopy"
# The name of what gets built, which isn't the app's name: two products called "MacCopy" and
# "maccopy" would share a folder on a case-insensitive disk. See the note in Package.swift.
PRODUCT="${APP_NAME}App"
BUNDLE_ID="com.dparksports.maccopy"
VERSION="2027.01.01.13"
BUILD_DATE="2027-01-01"   # set when a release is cut; shown as the build number, and by the app
OUT_DIR="${1:-.}"

# The icon is committed, so this only draws it again if it has been thrown away.
if [ ! -f Resources/MacCopy.icns ]; then
    swift Scripts/make-icon.swift
fi

swift build -c release --product "$PRODUCT"
BIN=".build/release/$PRODUCT"

rm -rf "$OUT_DIR/$APP_NAME.app"
mkdir -p "$OUT_DIR/$APP_NAME.app/Contents/MacOS" "$OUT_DIR/$APP_NAME.app/Contents/Resources"
cp "$BIN" "$OUT_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"
cp Resources/MacCopy.icns "$OUT_DIR/$APP_NAME.app/Contents/Resources/MacCopy.icns"

# The adb command MacCopy carries, for a screen fallback that must work with nothing
# installed on the Mac. The zip is Google's own platform-tools (Apache 2.0); only the
# command, its description and the license notice are carried — adb links against system
# frameworks alone, so no dylibs come with it.
PLATFORM_TOOLS_CACHE=".build/platform-tools-cache/platform-tools-latest-darwin.zip"
if [ ! -f "$PLATFORM_TOOLS_CACHE" ]; then
    mkdir -p .build/platform-tools-cache
    echo "Fetching Google's platform-tools (about 16 MB, once)…"
    if ! curl -fsSL --max-time 300 -o "$PLATFORM_TOOLS_CACHE" \
        https://dl.google.com/android/repository/platform-tools-latest-darwin.zip; then
        echo "warning: couldn't download platform-tools; building WITHOUT the carried adb command" >&2
    fi
fi
if [ -f "$PLATFORM_TOOLS_CACHE" ]; then
    EXTRACT=".build/platform-tools-cache/extracted-make"
    rm -rf "$EXTRACT"
    ditto -x -k "$PLATFORM_TOOLS_CACHE" "$EXTRACT"
    mkdir -p "$OUT_DIR/$APP_NAME.app/Contents/Resources/platform-tools"
    PT="$EXTRACT/platform-tools"
    cp "$PT/adb" "$PT/source.properties" "$PT/NOTICE.txt" "$OUT_DIR/$APP_NAME.app/Contents/Resources/platform-tools/"
    chmod 755 "$OUT_DIR/$APP_NAME.app/Contents/Resources/platform-tools/adb"
    rm -rf "$EXTRACT"
fi

cat > "$OUT_DIR/$APP_NAME.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>MacCopy</string>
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
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_DATE</string>
    <key>CFBundleIconFile</key>
    <string>MacCopy</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Dan Park. Licensed under the Apache License, Version 2.0.</string>
    <key>NSPhotoLibraryAddUsageDescription</key>
    <string>MacCopy adds the photos you import to your photo library when you ask it to.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$OUT_DIR/$APP_NAME.app"

echo "Built $OUT_DIR/$APP_NAME.app ($(du -sh "$OUT_DIR/$APP_NAME.app" | cut -f1))"
