#!/bin/sh
# Packs an app into the installer disk image: designed window, Applications
# shortcut and disk icon. It never opens Finder, and it signs nothing.
#
# Usage: scripts/dmg/make-dmg.sh <Versailles.app> <output.dmg>
#
# The window comes ready from Resources/DiskImage: background.tiff and DS_Store.
# To change them, see draw-background.swift and make-ds-store.py in this folder.
set -eu

[ $# -eq 2 ] || { echo "Usage: scripts/dmg/make-dmg.sh <Versailles.app> <output.dmg>" >&2; exit 2; }
APP=$1
OUTPUT=$2
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
DESIGN="$ROOT/Resources/DiskImage"

fail() {
    echo "make-dmg: ERROR: $1" >&2
    exit 1
}

for file in "$DESIGN/background.tiff" "$DESIGN/DS_Store" "$ROOT/Resources/AppIcon/AppIcon.icns"; do
    [ -f "$file" ] || fail "missing file: $file"
done
[ -d "$APP" ] || fail "there is no app at $APP"

TEMP=$(mktemp -d "${TMPDIR:-/tmp}/versailles-dmg.XXXXXX")
MOUNT="$TEMP/mount"
MOUNTED=0

# The system may still be reading a volume it just mounted, so a refusal is not final.
unmount() {
    for attempt in 1 2 3 4 5; do
        if hdiutil detach "$MOUNT" >/dev/null 2>&1; then
            MOUNTED=0
            return 0
        fi
        sleep 1
    done
    hdiutil detach "$MOUNT" -force >/dev/null && MOUNTED=0
}

cleanup() {
    code=$?
    trap - EXIT
    if [ "$MOUNTED" -eq 1 ] && ! unmount; then
        # Deleting now would reach inside the volume.
        echo "make-dmg: ERROR: could not unmount $MOUNT" >&2
        exit 1
    fi
    rm -rf "$TEMP"
    exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

mkdir -p "$TEMP/files/.background" "$MOUNT"
ditto "$APP" "$TEMP/files/Versailles.app" || fail "could not copy the app"
ln -s /Applications "$TEMP/files/Applications"
cp "$DESIGN/background.tiff" "$TEMP/files/.background/background.tiff"
cp "$DESIGN/DS_Store" "$TEMP/files/.DS_Store"
cp "$ROOT/Resources/AppIcon/AppIcon.icns" "$TEMP/files/.VolumeIcon.icns"

hdiutil create -volname "Versailles" -srcfolder "$TEMP/files" -fs HFS+ -format UDRW -ov "$TEMP/writable.dmg" ||
    fail "could not create the disk image"

# "This volume has its own icon" is a flag on the volume itself, so it needs a mounted image.
MOUNTED=1  # Before the call: an interrupted attach may have mounted it already.
hdiutil attach "$TEMP/writable.dmg" -nobrowse -noautoopen -readwrite -mountpoint "$MOUNT" >/dev/null || {
    hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true
    MOUNTED=0
    fail "could not mount the disk image"
}
xattr -wx com.apple.FinderInfo \
    "0000000000000000040000000000000000000000000000000000000000000000" "$MOUNT" ||
    fail "could not set the disk icon"
# Left by the system on any writable volume; nobody needs it in the download.
rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes"
unmount || fail "could not unmount the disk image"

rm -f "$OUTPUT"
hdiutil convert "$TEMP/writable.dmg" -format UDZO -o "$OUTPUT" || fail "could not compress the disk image"
