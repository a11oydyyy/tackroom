#!/bin/zsh
# Rebuild the white Tackroom icon from its transparent 2048 px master.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if python3 -c 'from PIL.Image import Resampling' 2>/dev/null; then
    runner=(python3)
elif command -v uv >/dev/null; then
    runner=(uv run)
else
    echo 'Icon generation requires Python 3 with Pillow or uv.' >&2
    exit 1
fi

"${runner[@]}" scripts/icon/iconset.py scripts/icon/master.png "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$work/AppIcon.icns"
cp "$work/AppIcon.icns" Resources/AppIcon.icns
echo 'wrote Resources/AppIcon.icns'
