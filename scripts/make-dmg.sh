#!/bin/bash
# Builds Overhead.dmg with a styled window: our background, Overhead on the left, an arrow, and
# the Applications link on the right.
#
#   scripts/make-dmg.sh <path/to/Overhead.app> <out/Overhead.dmg>
#
# Needs create-dmg (brew install create-dmg). It arranges the window through Finder, so the first
# run asks once to let the terminal control Finder. The background comes from scripts/dmg/
# (background.html, rendered by render.cjs to 1x and 2x PNGs and combined into background.tiff).

set -euo pipefail

APP=${1:?usage: make-dmg.sh <Overhead.app> <out.dmg>}
OUT=${2:?usage: make-dmg.sh <Overhead.app> <out.dmg>}
HERE=$(cd "$(dirname "$0")" && pwd)
command -v create-dmg >/dev/null || { echo "create-dmg is missing: brew install create-dmg" >&2; exit 1; }
[ -d "$APP" ] || { echo "no app at $APP" >&2; exit 1; }

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/overhead-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Overhead.app"
rm -f "$OUT"

# Window 660x400 pt; the background's arrow runs from x 258 to 402 at y 190, so the two icons
# sit centred on either side of it.
create-dmg \
    --volname "Overhead" \
    --background "$HERE/dmg/background.tiff" \
    --window-pos 200 160 \
    --window-size 660 400 \
    --icon-size 112 \
    --text-size 13 \
    --icon "Overhead.app" 165 190 \
    --hide-extension "Overhead.app" \
    --app-drop-link 495 190 \
    --no-internet-enable \
    --hdiutil-quiet \
    "$OUT" "$STAGE"

echo "Built $OUT"
