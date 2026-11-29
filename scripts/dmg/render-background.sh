#!/bin/bash
# Makes the disk image's background pictures from background.html: background.png (640 × 400) and
# background@2x.png (1280 × 800) for Retina screens. Uses Google Chrome with a profile of its own,
# thrown away afterwards. Run it after changing background.html, and commit the two pictures.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[ -x "$CHROME" ] || { echo "render-background: Google Chrome not found (set CHROME=<path to its binary>)"; exit 1; }

PROFILE="$(mktemp -d)"
trap 'rm -rf "$PROFILE"' EXIT

render() { # <scale> <output>
    "$CHROME" --headless --user-data-dir="$PROFILE" --no-first-run --hide-scrollbars \
        --window-size=640,400 --force-device-scale-factor="$1" --screenshot="$2" \
        "file://$HERE/background.html" 2>/dev/null
    echo "Made $2 ($(sips -g pixelWidth -g pixelHeight "$2" | awk '/pixel/ {print $2}' | paste -sd x -))"
}
render 1 "$HERE/background.png"
render 2 "$HERE/background@2x.png"
