#!/bin/sh
# Builds TapBench, wraps it in an app and runs it. As an app, and not from the terminal, because macOS gives the
# permission of a command to the terminal that started it. The first run asks for the permission: be at the Mac.
#
# Usage: bench/TapBench/run.sh [seconds]
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
SCRATCH="${VERSAILLES_SCRATCH:-$HOME/.versailles-build/tap-bench}"
SECONDS_TO_RUN="${1:-15}"
case "$SECONDS_TO_RUN" in ''|*[!0-9]*) echo "usage: $0 [seconds]" >&2; exit 2 ;; esac

swift build -c release --package-path "$HERE" --scratch-path "$SCRATCH"
BIN=$(swift build -c release --package-path "$HERE" --scratch-path "$SCRATCH" --show-bin-path)/tap-bench
APP="$SCRATCH/TapBench.app"
mkdir -p "$APP/Contents/MacOS"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
# Signed again only when it changed: another signature is another app, and macOS asks again.
if ! cmp -s "$BIN" "$SCRATCH/last-built"; then
    cp "$BIN" "$APP/Contents/MacOS/tap-bench"
    codesign --force --sign - "$APP"
    cp "$BIN" "$SCRATCH/last-built"
fi

OUT="$SCRATCH/last-run.txt"
: > "$OUT"
tail -f "$OUT" &
TAIL=$!
trap 'kill "$TAIL" 2>/dev/null || true' EXIT
open -n -W --stdout "$OUT" --stderr "$OUT" "$APP" --args "$SECONDS_TO_RUN"
sleep 1
