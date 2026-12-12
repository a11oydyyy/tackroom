#!/bin/zsh
# Sign the final, immutable release archive and its embedded notes.
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: scripts/appcast.sh <release.zip> <notes.html>" >&2; exit 1; }
archive="${1:A}"
notes="${2:A}"
cd "${0:A:h:h}"
tools=(.build/artifacts/*/Sparkle/bin(N))
[[ ${#tools} == 1 ]] || { echo "Build the app first" >&2; exit 1; }
account=local.tackroom.app
work=$(mktemp -d .build/appcast.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
unzip -p "$archive" Tackroom.app/Contents/Info.plist > "$work/Info.plist"
read_key() { plutil -extract "$1" raw "$work/Info.plist"; }
version=$(read_key CFBundleVersion)
[[ "$version" == <->.<->.<-> && "$version" == "$(read_key CFBundleShortVersionString)" &&
   "${archive:t}" == "Tackroom-$version-macOS.zip" && "$(read_key CFBundleIdentifier)" == "$account" &&
   "$(read_key SUPublicEDKey)" == "$("$tools/generate_keys" --account "$account" -p)" ]] ||
    { echo "Unexpected version, archive name, bundle ID or public key" >&2; exit 1; }
cp "$archive" "$work/"
cp "$notes" "$work/${archive:t:r}.html"
prefix="https://github.com/a11oydyyy/tackroom/releases/download/v$version/"
CFFIXED_USER_HOME="${work:A}/cache" "$tools/generate_appcast" --account "$account" --download-url-prefix "$prefix" \
    --embed-release-notes --maximum-deltas 0 --maximum-versions 1 "$work"
feed="$work/appcast.xml"
# Verification only needs the public key embedded in the shipped app.
python3 - "$feed" "$prefix${archive:t}" "$version" "$archive" "$(read_key SUPublicEDKey)" <<'PY'
import pathlib, re, subprocess, sys, xml.etree.ElementTree as ET
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
item, = ET.parse(sys.argv[1]).findall("channel/item")
assert item.findtext(ns + "version") == sys.argv[3] and item.findtext("description")
entry = item.find("enclosure")
assert entry.get("url") == sys.argv[2]
feed, _, _, archive, key = sys.argv[1:]
xml = pathlib.Path(feed).read_bytes()
footer = re.search(rb'<!-- sparkle-signatures:\s+edSignature: (\S+)\s+length: (\d+)\s+-->\s*$', xml)
assert footer and int(footer[2]) == footer.start()
assert int(entry.get("length")) == pathlib.Path(archive).stat().st_size
subprocess.run(["swift", "-", key, feed, footer[1], footer[2], archive, entry.attrib[ns+"edSignature"]],
               check=True, text=True, input="""
import CryptoKit
import Foundation
let a = CommandLine.arguments
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: a[1])!)
let xml = try Data(contentsOf: URL(fileURLWithPath: a[2]))
let zip = try Data(contentsOf: URL(fileURLWithPath: a[5]))
guard key.isValidSignature(Data(base64Encoded: a[3])!, for: xml.prefix(Int(a[4])!)),
      key.isValidSignature(Data(base64Encoded: a[6])!, for: zip) else { exit(1) }
""")
PY
mv "$feed" appcast.xml
