#!/bin/zsh
# Builds Tackroom.app into ./build.
#
# By default it runs on Apple silicon and Intel Macs and is signed locally
# (no Apple account needed). Optional settings:
#   TACKROOM_ARCHS="arm64"        build for one chip only (faster while developing)
#   TACKROOM_SIGN_ID="Developer ID Application: Name (TEAMID)"
#                                 sign for distribution (then run scripts/notarize.sh)
#   TACKROOM_BUNDLE_ID="…"        app identifier (default local.tackroom.app; changing it
#                                 starts the app's own settings fresh)
set -e
cd "$(dirname "$0")/.."
ARCHS=(${=TACKROOM_ARCHS:-arm64 x86_64})
# Build against one SDK and record that same SDK's version below.
export SDKROOT=${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}
SDK_OS=$(/usr/libexec/PlistBuddy -c "Print :Version" "$SDKROOT/SDKSettings.plist")
ARCH_FLAGS=()
for a in $ARCHS; do ARCH_FLAGS+=(--arch $a); done
swift build -c release $ARCH_FLAGS --product TackroomApp
swift build -c release $ARCH_FLAGS --product tackroom
BIN=$(swift build -c release $ARCH_FLAGS --show-bin-path)
BUNDLE_ID=${TACKROOM_BUNDLE_ID:-local.tackroom.app}
APP=build/Tackroom.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/TackroomApp" "$APP/Contents/MacOS/Tackroom"
# The agent command line and its how-to skill ship inside the app.
cp "$BIN/tackroom" "$APP/Contents/Resources/tackroom"
# SwiftPM's default build system records the deployment target (14.0) as the
# SDK the binary was built with, so macOS treats Tackroom as an old app and
# keeps old-style window controls (no macOS 27 traffic lights). Record the
# SDK it was really built with. Signing below replaces the old signature.
MIN_OS=$(sed -n 's/.*\.macOS(\.v\([0-9]*\)).*/\1/p' Package.swift).0
for f in "$APP/Contents/MacOS/Tackroom" "$APP/Contents/Resources/tackroom"; do
    xcrun vtool -set-build-version macos "$MIN_OS" "$SDK_OS" -replace -output "$f.tmp" "$f" 2>/dev/null
    # Remove the linker's debug map, which includes absolute paths on the build Mac.
    xcrun strip -S -o "$f" "$f.tmp"
    rm "$f.tmp"
done
cp -R skills/tackroom "$APP/Contents/Resources/tackroom-skill"
# Text in 繁體中文 (the source), 简体中文 and English.
cp -R Localization/*.lproj "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Each agent's icon, for Macs without the agent's app (see Resources/AgentIcons/SOURCES.md).
mkdir -p "$APP/Contents/Resources/AgentIcons"
cp Resources/AgentIcons/*.png "$APP/Contents/Resources/AgentIcons/"
VERSION=$(git describe --tags --always 2>/dev/null || echo dev)
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Tackroom</string>
  <key>CFBundleDisplayName</key><string>Tackroom</string>
  <key>CFBundleExecutable</key><string>Tackroom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.3</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hant</string>
  <key>CFBundleLocalizations</key><array><string>zh-Hant</string><string>zh-Hans</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
if [[ -n "${TACKROOM_SIGN_ID:-}" ]]; then
    # Distribution: hardened runtime and a secure timestamp, as notarization requires.
    SIGN=(--force --options runtime --timestamp --sign "$TACKROOM_SIGN_ID")
else
    SIGN=(--force --options runtime --sign -)
fi
codesign $SIGN "$APP/Contents/Resources/tackroom"
codesign $SIGN "$APP"
codesign --verify --strict "$APP"
echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/Tackroom"))"
