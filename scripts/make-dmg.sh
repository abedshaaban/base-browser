#!/bin/bash
# Packs a built Base.app into a disk image to install from: Base on the left, a link to Applications
# on the right, over a picture with an arrow between them (scripts/dmg/background.html). The volume
# has Base's icon. The window's layout is written by dmgbuild (scripts/dmg/requirements.txt), which
# is installed into build/dmgbuild the first time.
#   scripts/make-dmg.sh <Base.app> <output.dmg>
set -euo pipefail

APP="$1"
OUT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -d "$APP" ] || { echo "make-dmg: no app at $APP (build it with 'make release')"; exit 1; }

# dmgbuild needs Python 3.11 or newer; macOS's own python3 is older, Homebrew's is new enough.
PYTHON=""
for candidate in "${PYTHON3:-}" python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
    [ -n "$candidate" ] || continue
    if command -v "$candidate" >/dev/null && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        PYTHON="$candidate"; break
    fi
done
[ -n "$PYTHON" ] || { echo "make-dmg: needs Python 3.11 or newer (brew install python)"; exit 1; }

TOOLS="$(dirname "$OUT")/dmgbuild"
STAMP="$TOOLS/.installed"
if ! cmp -s "$HERE/dmg/requirements.txt" "$STAMP"; then
    "$PYTHON" -m venv --clear "$TOOLS"
    "$TOOLS/bin/python" -m pip install --quiet --disable-pip-version-check --no-deps --require-hashes \
        -r "$HERE/dmg/requirements.txt"
    cp "$HERE/dmg/requirements.txt" "$STAMP"
fi

ICON="$APP/Contents/Resources/AppIcon.icns"
[ -f "$ICON" ] || ICON=""

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
"$TOOLS/bin/dmgbuild" -s "$HERE/dmg/settings.py" \
    -D app="$APP" -D icon="$ICON" -D background="$HERE/dmg/background.png" \
    Base "$OUT"
echo "Built $OUT"
