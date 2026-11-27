#!/bin/bash
# Packs a built Base.app into a disk image to install from: Base and a link to Applications, side by
# side, to drag one onto the other. The volume has Base's icon.
#   scripts/make-dmg.sh <Base.app> <output.dmg>
set -euo pipefail

APP="$1"
OUT="$2"
[ -d "$APP" ] || { echo "make-dmg: no app at $APP (build it with 'make release')"; exit 1; }

WORK="$(mktemp -d)"
MOUNT="$WORK/mount"
trap 'hdiutil detach -quiet "$MOUNT" 2>/dev/null || true; rm -rf "$WORK"' EXIT

# What goes in it.
mkdir -p "$WORK/stage"
ditto "$APP" "$WORK/stage/Base.app"
ln -s /Applications "$WORK/stage/Applications"

# A writable image first, to give the volume its icon; then a compressed, read-only one.
hdiutil create -quiet -volname Base -fs HFS+ -srcfolder "$WORK/stage" -format UDRW "$WORK/base.dmg"
mkdir -p "$MOUNT"
# Hidden from Finder while it is open: nothing appears on the desktop.
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$MOUNT" "$WORK/base.dmg"
if [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then
    cp "$APP/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
    "$(xcrun -f SetFile)" -a C "$MOUNT"
fi
hdiutil detach -quiet "$MOUNT"

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil convert -quiet "$WORK/base.dmg" -format ULFO -o "$OUT"
echo "Built $OUT"
