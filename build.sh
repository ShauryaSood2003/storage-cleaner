#!/bin/bash
# Builds Storage Cleaner and installs it in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
WORK="$(mktemp -d)"            # build files go here so they don't use up storage
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Storage Cleaner.app"
DEST="$HOME/Applications/Storage Cleaner.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
( swift Scripts/make-icon.swift "$WORK/AppIcon.iconset" && iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" ) &
ICON=$!
swift build -c release --product StorageCleaner --scratch-path "$WORK/build"
wait $ICON
cp "$WORK/build/release/StorageCleaner" "$APP/Contents/MacOS/StorageCleaner"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.storagecleaner</string>
<key>CFBundleName</key><string>Storage Cleaner</string>
<key>CFBundleExecutable</key><string>StorageCleaner</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDownloadsFolderUsageDescription</key><string>Storage Cleaner looks for large files here. Nothing is moved unless you choose it.</string>
<key>NSDesktopFolderUsageDescription</key><string>Storage Cleaner looks for large files here. Nothing is moved unless you choose it.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Storage Cleaner looks for large files here. Nothing is moved unless you choose it.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
if pgrep -f "$DEST/Contents/MacOS/StorageCleaner" >/dev/null; then echo "Quit Storage Cleaner first, then run this again."; exit 1; fi
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "Installed: $DEST"
