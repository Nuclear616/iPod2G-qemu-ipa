#!/usr/bin/env bash
# Make a framework for iOS from the library of an engine.
# Usage: engine/make-framework.sh <library> <minimum-ios-version> <output-directory>
set -euo pipefail

LIBRARY="${1:?Pass the library}"
MINIMUM="${2:?Pass the minimum version of iOS}"
OUTPUT="${3:?Pass an output directory}"
NAME="$(basename "$LIBRARY")"

FRAMEWORK="$OUTPUT/$NAME.framework"
rm -rf "$FRAMEWORK"
mkdir -p "$FRAMEWORK"
cp "$LIBRARY" "$FRAMEWORK/$NAME"
xcrun strip -x "$FRAMEWORK/$NAME" 2> /dev/null
codesign -f -s - "$FRAMEWORK/$NAME"  # Whoever installs the app signs it again.
cat > "$FRAMEWORK/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>$NAME</string>
	<key>CFBundleIdentifier</key><string>com.nuclear616.ipod2gqemu.$NAME</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>$NAME</string>
	<key>CFBundlePackageType</key><string>FMWK</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
	<key>CFBundleVersion</key><string>1</string>
	<key>MinimumOSVersion</key><string>$MINIMUM</string>
</dict>
</plist>
PLIST
plutil -lint "$FRAMEWORK/Info.plist"
xcrun lipo "$FRAMEWORK/$NAME" -verify_arch arm64
xcrun otool -L "$FRAMEWORK/$NAME"
xcrun otool -l "$FRAMEWORK/$NAME" | grep -A4 LC_BUILD_VERSION
xcrun nm -gU "$FRAMEWORK/$NAME"
ls -l "$FRAMEWORK"
