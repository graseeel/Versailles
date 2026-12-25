#!/bin/sh
# Says whether a folder has everything that a version is published with, for the Mac and for Windows. It changes and
# publishes nothing.
#
# Usage:
#   scripts/check-release-files.sh <folder> <version>
#
# Fails when one of the five files is missing, a digest is not the one of its file, the signature was not made with the
# pair of the public key in the code, or VERSAILLES_REPORT_URL is not set: a version to publish needs the report
# address, and the Windows installer has to be built with the same one (package-windows.ps1 -ForRelease).
set -eu

SCRIPTS=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -eq 2 ] || { echo "Usage: scripts/check-release-files.sh <folder> <version>" >&2; exit 2; }
VERSION=$2
printf '%s\n' "$VERSION" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' && [ "$(printf '%s\n' "$VERSION" | wc -l)" -eq 1 ] ||
    { echo "check-release-files: the version has to be X.Y.Z" >&2; exit 2; }
cd -- "$1"

FAILED=0
report() {
    # report <ok:0|1> <what>
    if [ "$1" -eq 0 ]; then echo "ok      $2"; else echo "FAILED  $2" >&2; FAILED=1; fi
}

MAC="Versailles-$VERSION.dmg"
WINDOWS="Versailles-Setup-$VERSION.exe"
for file in "$MAC" "$MAC.sha256" "$WINDOWS" "$WINDOWS.sha256" "$WINDOWS.sha256.sig"; do
    if [ -f "$file" ] && [ -s "$file" ]; then found=0; else found=1; fi
    report "$found" "$file is here"
done

if [ -n "${VERSAILLES_REPORT_URL:-}" ]; then found=0; else found=1; fi
report "$found" "VERSAILLES_REPORT_URL is set (rebuild the Windows installer with -ForRelease -ReportUrl when it was built without the address)"

for file in "$MAC" "$WINDOWS"; do
    [ -f "$file" ] && [ -f "$file.sha256" ] || continue
    if [ "$(cat "$file.sha256")" = "$(shasum -a 256 "$file")" ]; then same=0; else same=1; fi
    report "$same" "$file.sha256 is the digest of $file"
done

if [ -f "$WINDOWS.sha256" ] && [ -f "$WINDOWS.sha256.sig" ]; then
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-release-files.XXXXXX")
    trap 'rm -rf "$WORK"' EXIT
    sh "$SCRIPTS/update-public-key.sh" >"$WORK/public.pem"
    if openssl dgst -sha256 -verify "$WORK/public.pem" -signature "$WINDOWS.sha256.sig" "$WINDOWS.sha256" >/dev/null 2>&1
    then signed=0; else signed=1; fi
    report "$signed" "$WINDOWS.sha256.sig was made with the key of the app"
fi

[ "$FAILED" -eq 0 ] || { echo "check-release-files: do NOT publish $VERSION" >&2; exit 1; }
echo "The five files of $VERSION can be published."
