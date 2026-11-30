#!/bin/zsh
# Draws the app icon (scripts/AppIcon.swift) at every size macOS asks for and
# packs them into Resources/AppIcon.icns.
set -e
cd "$(dirname "$0")/.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
swiftc -O scripts/AppIcon.swift -o "$TMP/draw"
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  "$TMP/draw" "$SET/icon_${s}x${s}.png" $s
  "$TMP/draw" "$SET/icon_${s}x${s}@2x.png" $((s * 2))
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "wrote Resources/AppIcon.icns"
