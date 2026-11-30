#!/bin/zsh
# Screen check: opens the main screens in light and dark, in 繁體中文, 简体中文
# and English, against a stand-in home, and compares them with the last run.
# Baselines require the normal window path with a display. The borderless
# no-display path omits the traffic lights and is only for headless checks.
#   ./scripts/screens.sh            build, shoot, compare
#   ./scripts/screens.sh --accept   make this run the one to compare against
# Results: build/screens/latest/*.png, build/screens/diff/*.png, build/screens/report.txt
set -e
cd "$(dirname "$0")/.."
ROOT=build/screens
EXPECTED=42
if [[ "$1" == "--accept" ]]; then
    # Only a complete, readable run replaces the baseline.
    shots=($ROOT/latest/*.png(N))
    count=${#shots}
    if [[ "$count" != "$EXPECTED" ]] || ! [[ -f $ROOT/latest/.window-complete ]]; then
        echo "latest run needs $EXPECTED verified window captures ($count found); baseline kept" >&2; exit 1
    fi
    rm -rf $ROOT/baseline.new && cp -R $ROOT/latest $ROOT/baseline.new && rm -rf $ROOT/baseline && mv $ROOT/baseline.new $ROOT/baseline
    echo "accepted $ROOT/latest as the baseline"; exit 0
fi
# Built for this Mac's own chip, so it starts on Intel as well.
[[ -n "$SKIP_BUILD" ]] || TACKROOM_ARCHS=$(uname -m) ./scripts/build-app.sh >/dev/null
APP=$PWD/build/Tackroom.app/Contents/MacOS/Tackroom
HOME_DIR=$(mktemp -d)
trap 'rm -rf "$HOME_DIR"' EXIT
python3 -I scripts/screens/make-home.py "$HOME_DIR"
rm -rf $ROOT/latest $ROOT/diff; mkdir -p $ROOT/latest

# name | launch arguments
SCREENS=(
  "overview|-welcomeSeen YES"
  "welcome|-welcomeSeen NO"
  "attention|-welcomeSeen YES -showAttention YES"
  "broken-link|-welcomeSeen YES -selectSkill old-helper"
  "differing|-welcomeSeen YES -selectSkill pdf-tools"
  "activity|-welcomeSeen YES -selectActivity YES"
  "mcp|-welcomeSeen YES -selectMCP YES"
)
shoot() {  # name, language, appearance, args...
    local name=$1 lang=$2 look=$3; shift 3
    local file=$PWD/$ROOT/latest/$name-$lang-$look.png
    # Position the normal window away from the pointer for consistent hover states.
    TACKROOM_HOME=$HOME_DIR "$APP" -snapshot "$file" -snapshotRequireDisplay YES -snapshotDelay 6 \
        -AppleLanguages "($lang)" -appearance $look -usageCounting NO -menuBarIcon NO -offscreen YES "$@" \
        >"$HOME_DIR/$name-$lang-$look.log" 2>&1 &
    local pid=$! finished=0
    for i in {1..80}; do
        if ! kill -0 "$pid" 2>/dev/null; then
            finished=1
            break
        fi
        sleep 0.5
    done
    (( finished )) || kill "$pid" 2>/dev/null || true
    if ! wait "$pid" || [[ ! -s "$file" ]]; then
        rm -f "$file"
        echo "capture failed: $name-$lang-$look" >&2
        cat "$HOME_DIR/$name-$lang-$look.log" >&2
    fi
}
n=0
for lang in zh-Hant zh-Hans en; do
    for look in light dark; do
        for entry in $SCREENS; do
            shoot ${entry%%|*} $lang $look ${=entry#*|} &
            (( ++n % 4 == 0 )) && wait
        done
    done
done
wait
shots=($ROOT/latest/*.png(N))
count=${#shots}
echo "$count of $EXPECTED screens in $ROOT/latest"
[[ "$count" == "$EXPECTED" ]] || exit 1
touch $ROOT/latest/.window-complete
if [[ -d $ROOT/baseline ]]; then
    set +e
    swift scripts/screens/compare.swift $ROOT/baseline $ROOT/latest $ROOT/diff > $ROOT/report.txt
    result=$?
    set -e
    grep -v "^SAME" $ROOT/report.txt || true
    echo "diff images: $ROOT/diff (red = changed pixels). Accept with --accept."
    exit $result
else
    echo "No baseline yet: run ./scripts/screens.sh --accept to keep this run as the baseline."
fi
