#!/bin/sh
# Signs a Windows version: writes <file>.sig, which the app asks for before it installs an update.
#
# Usage:
#   scripts/sign-windows-update.sh <folder>/Versailles-Setup-0.2.2.exe.sha256
#
# The installer has to be beside its .sha256, which is what `shasum -a 256` writes. The private key is read from
# ~/.config/versailles/atualizacao-windows.pem and openssl asks for its password in the terminal: this script never sees it,
# and takes it from no argument, variable or file. It publishes nothing.
set -eu

SCRIPTS=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
KEY="$HOME/.config/versailles/atualizacao-windows.pem"

fail() {
    echo "sign-windows-update: ERROR: $1" >&2
    exit 1
}

# The arguments are not echoed: one could be a secret typed by mistake.
[ $# -eq 1 ] || { echo "Usage: scripts/sign-windows-update.sh <file .sha256>" >&2; exit 2; }
LIST=$1
[ -f "$LIST" ] || fail "the .sha256 file was not found"
FOLDER=$(CDPATH= cd -- "$(dirname -- "$LIST")" && pwd)
NAME=$(basename -- "$LIST" .sha256)
printf '%s\n' "$NAME" | grep -Eqx 'Versailles-Setup-[0-9]+\.[0-9]+\.[0-9]+\.exe' && [ "$(basename -- "$LIST")" = "$NAME.sha256" ] ||
    fail "the file has to be Versailles-Setup-<version>.exe.sha256"
[ -f "$FOLDER/$NAME" ] || fail "$NAME has to be in the same folder"
[ "$(cat "$LIST")" = "$(cd "$FOLDER" && shasum -a 256 "$NAME")" ] || fail "$NAME.sha256 is not the digest of $NAME"
[ -f "$KEY" ] || fail "the private key is not in ~/.config/versailles/atualizacao-windows.pem"
# Without a terminal, openssl would take the password from whatever is piped in.
[ -t 0 ] || fail "run it in a terminal: openssl asks for the password there"

umask 077
WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-sign.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM

sh "$SCRIPTS/update-public-key.sh" >"$WORK/public.pem"
openssl dgst -sha256 -sign "$KEY" -out "$WORK/sig" "$LIST" || fail "not signed"
openssl dgst -sha256 -verify "$WORK/public.pem" -signature "$WORK/sig" "$LIST" >/dev/null 2>&1 ||
    fail "this private key is not the pair of the public key in the code. Nothing was written"
# Readable by whoever uploads it, unlike what is in the private folder.
cat "$WORK/sig" >"$LIST.sig" && chmod 644 "$LIST.sig"
echo "Signed and checked: $NAME.sha256.sig"
