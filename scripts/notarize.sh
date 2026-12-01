#!/bin/zsh
# Sends build/Tackroom.app to Apple for notarization, staples the ticket and
# writes the release zip and its checksum. Needs a paid Apple Developer
# account; see docs/RELEASING.md.
#
#   TACKROOM_SIGN_ID="Developer ID Application: Name (TEAMID)" ./scripts/build-app.sh
#   TACKROOM_NOTARY_PROFILE=tackroom ./scripts/notarize.sh 0.2.1
set -e
cd "$(dirname "$0")/.."
VERSION=${1:?usage: notarize.sh <version>}
PROFILE=${TACKROOM_NOTARY_PROFILE:?set TACKROOM_NOTARY_PROFILE (made once with: xcrun notarytool store-credentials)}
APP=build/Tackroom.app
codesign -dvv "$APP" 2>&1 | grep -q "^Authority=Developer ID Application" \
    || { echo "Tackroom.app is not signed with a Developer ID. Build it with TACKROOM_SIGN_ID set." >&2; exit 1; }
UPLOAD=build/Tackroom-notarize.zip
ditto -c -k --keepParent "$APP" "$UPLOAD"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait
rm -f "$UPLOAD"
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"
OUT=build/Tackroom-$VERSION-macOS.zip
ditto -c -k --keepParent "$APP" "$OUT"
shasum -a 256 "$OUT" > "$OUT.sha256"
echo "ready: $OUT"
