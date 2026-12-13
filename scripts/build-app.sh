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
VERSION=0.2.5
SPARKLE=(.build/artifacts/*/Sparkle/Sparkle.xcframework(N))
[[ ${#SPARKLE} -eq 1 ]] || { echo "Expected one SwiftPM Sparkle artifact" >&2; exit 1; }
APP=build/Tackroom.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
ditto "$SPARKLE/macos-arm64_x86_64/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "${SPARKLE:h}/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
cp "$BIN/TackroomApp" "$APP/Contents/MacOS/Tackroom"
# The agent command line and its how-to skill ship inside the app.
cp "$BIN/tackroom" "$APP/Contents/Resources/tackroom"
# SwiftPM's default build system records the deployment target as the
# SDK the binary was built with, so macOS treats Tackroom as an old app and
# keeps old-style window controls (no macOS 27 traffic lights). Record the
# SDK it was really built with. Signing below replaces the old signature.
MIN_OS=$(sed -n 's/.*\.macOS(\.v\([0-9]*\)).*/\1/p' Package.swift).0
[[ "$MIN_OS" == <->.0 ]] || { echo "Missing macOS deployment target" >&2; exit 1; }
for f in "$APP/Contents/MacOS/Tackroom" "$APP/Contents/Resources/tackroom"; do
    # Never advertise a lower minimum than the binary was actually compiled for.
    for a in $ARCHS; do
        actual=$(xcrun vtool -arch "$a" -show-build "$f" | awk '/minos/ {print $2}')
        [[ "$actual" == "$MIN_OS" ]] || { echo "$f ($a) targets $actual, expected $MIN_OS" >&2; exit 1; }
    done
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>SUFeedURL</key><string>https://raw.githubusercontent.com/a11oydyyy/tackroom/main/appcast.xml</string>
  <key>SUPublicEDKey</key><string>McRrAhZ8wbyqoctXPanxitjwz9RTBvG1YEea4VxIOwM=</string>
  <key>SURequireSignedFeed</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>SUEnableSystemProfiling</key><false/>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hant</string>
  <key>CFBundleLocalizations</key><array><string>zh-Hant</string><string>zh-Hans</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
if [[ -n "${TACKROOM_SIGN_ID:-}" ]]; then
    # Distribution: hardened runtime and a secure timestamp, as notarization requires.
    SIGN=(--force --options runtime --timestamp --sign "$TACKROOM_SIGN_ID")
    framework="$APP/Contents/Frameworks/Sparkle.framework"
    for component in "$framework"/Versions/B/{XPCServices/*.xpc,Autoupdate,Updater.app}; do
        codesign $SIGN "$component"
    done
    codesign $SIGN "$framework"
else
    SIGN=(--force --options runtime --sign -)
fi
codesign $SIGN "$APP/Contents/Resources/tackroom"
# Ad-hoc signatures have no Team ID for macOS to match against Sparkle.
# Keep the exception limited to the locally signed GUI, never the CLI or Developer ID build.
if [[ -z "${TACKROOM_SIGN_ID:-}" ]]; then
    entitlements=$(mktemp build/adhoc.XXXXXX)
    trap 'unlink "$entitlements"' EXIT
    cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
    SIGN+=(--entitlements "$entitlements")
fi
codesign $SIGN "$APP"
codesign --verify --strict --deep "$APP"
echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/Tackroom"))"
