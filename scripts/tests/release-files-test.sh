#!/bin/sh
# Tests of scripts/sign-windows-update.sh, scripts/check-release-files.sh and scripts/update-public-key.sh, with keys made
# here and thrown away: no network and nothing published. It runs on the Mac and on Linux, with the openssl of the PATH.
# On the Mac, to use the one of the system: PATH=/usr/bin:$PATH scripts/tests/release-files-test.sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
command -v python3 >/dev/null || { echo "SKIP: python3 stands in for the person at the terminal"; exit 0; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-release-files-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
LOG="$WORK/log"
check() {
    # check <label> <expected exit code> <text expected in the output> <command...>
    label=$1 expected=$2 text=$3
    shift 3
    code=0
    "$@" >"$LOG" 2>&1 || code=$?
    cat "$LOG" >>"$WORK/everything.log"
    if [ "$code" -eq "$expected" ] && grep -F -- "$text" "$LOG" >/dev/null; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label (exit code $code, expected $expected and '$text')" >&2
        sed 's/^/        /' "$LOG" >&2
        FAIL=$((FAIL + 1))
    fi
}

# A repository with only what the scripts read, whose public key is one made here.
REPO="$WORK/repo"
SWIFT="Sources/VersaillesMac/Updates/UpdateReleaseSignature.swift"
mkdir -p "$REPO/scripts" "$REPO/$(dirname "$SWIFT")" "$WORK/home/.config/versailles" "$WORK/folder with space"
cp "$ROOT/scripts/sign-windows-update.sh" "$ROOT/scripts/check-release-files.sh" "$ROOT/scripts/update-public-key.sh" "$REPO/scripts/"
KEY="$WORK/home/.config/versailles/atualizacao-windows.pem"
PASSWORD="only for this test"
export PASSWORD
openssl version
openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/plain.pem" 2>/dev/null
openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/other.pem" 2>/dev/null
POINT=$(openssl ec -in "$WORK/plain.pem" -pubout -outform DER 2>/dev/null | tail -c 64 | xxd -p -c 64 | tr -d '\n')
sed "s/key(from: \"[0-9a-f]*\")/key(from: \"$POINT\")/" "$ROOT/$SWIFT" >"$REPO/$SWIFT"

# The person at the terminal: waits for openssl to ask, and types.
cat >"$WORK/person.py" <<'PY'
import os, pty, sys
child, terminal = pty.fork()
if child == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
said, typed = b"", False
while True:
    try:
        piece = os.read(terminal, 4096)
    except OSError:
        break
    if not piece:
        break
    said += piece
    if not typed and b"pass" in said.lower() and said.rstrip().endswith(b":"):
        os.write(terminal, sys.argv[1].encode() + b"\n")
        typed = True
sys.stdout.write(said.decode(errors="replace").replace("\r", "") + ("[asked]\n" if typed else "[did not ask]\n"))
code = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]) if hasattr(os, "waitstatus_to_exitcode") else os.waitpid(child, 0)[1] >> 8
sys.exit(code)
PY
sign() { HOME="$WORK/home" python3 "$WORK/person.py" "$1" sh "$REPO/scripts/sign-windows-update.sh" "$2"; }
files() { VERSAILLES_REPORT_URL="https://reports.example.test/failures" sh "$REPO/scripts/check-release-files.sh" "$DIST" 9.8.7; }

DIST="$WORK/folder with space"
SETUP="$DIST/Versailles-Setup-9.8.7.exe"
fill() {
    rm -f "$DIST"/*
    echo "the Mac" >"$DIST/Versailles-9.8.7.dmg"
    echo "Windows" >"$SETUP"
    (cd "$DIST" && for file in Versailles-9.8.7.dmg Versailles-Setup-9.8.7.exe; do shasum -a 256 "$file" >"$file.sha256"; done)
}
signed_by() { openssl dgst -sha256 -sign "$1" -out "$SETUP.sha256.sig" "$SETUP.sha256"; }
unsigned() { [ ! -e "$SETUP.sha256.sig" ] && echo "no signature"; }

echo "The key that is in the code"
check "is a point of the curve" 0 "" sh -c 'sh "$1/scripts/update-public-key.sh" | openssl ec -pubin -noout' _ "$ROOT"

echo "Signing"
for form in pkcs8 ec; do
    if [ "$form" = pkcs8 ]; then
        openssl pkcs8 -topk8 -v2 aes256 -in "$WORK/plain.pem" -out "$KEY" -passout env:PASSWORD
    else
        openssl ec -aes256 -in "$WORK/plain.pem" -out "$KEY" -passout env:PASSWORD 2>/dev/null
    fi
    fill
    check "$form: another password" 1 "[asked]" sign "not this one" "$SETUP.sha256"
    check "$form: another password writes nothing" 0 "no signature" unsigned
    check "$form: asks for the password and signs" 0 "Signed and checked" sign "$PASSWORD" "$SETUP.sha256"
    check "$form: what it wrote is accepted" 0 "can be published" files
done
fill
check "with no terminal it does not start" 1 "run it in a terminal" \
    sh -c 'printf "%s\n" "$PASSWORD" | HOME="$1" sh "$2" "$3"' _ "$WORK/home" "$REPO/scripts/sign-windows-update.sh" "$SETUP.sha256"
echo "changed" >>"$SETUP"
check "a digest that is not of the installer" 1 "is not the digest" sign "$PASSWORD" "$SETUP.sha256"
check "the installer in place of its digest" 1 "has to be" sign "$PASSWORD" "$SETUP"
check "the digest of the Mac" 1 "has to be" sign "$PASSWORD" "$DIST/Versailles-9.8.7.dmg.sha256"
rm "$SETUP"
check "without the installer" 1 "in the same folder" sign "$PASSWORD" "$SETUP.sha256"
fill
openssl ec -aes256 -in "$WORK/other.pem" -out "$KEY" -passout env:PASSWORD 2>/dev/null
check "a key that is not the pair of the one in the code" 1 "not the pair" sign "$PASSWORD" "$SETUP.sha256"
check "writes nothing" 0 "no signature" unsigned
rm "$KEY"
check "without the key" 1 "the private key is not in" sign "$PASSWORD" "$SETUP.sha256"

echo "The five files"
for missing in Versailles-9.8.7.dmg Versailles-9.8.7.dmg.sha256 Versailles-Setup-9.8.7.exe Versailles-Setup-9.8.7.exe.sha256 \
    Versailles-Setup-9.8.7.exe.sha256.sig; do
    fill
    signed_by "$WORK/plain.pem"
    rm "$DIST/$missing"
    check "without $missing" 1 "FAILED  $missing is here" files
done
for changed in Versailles-9.8.7.dmg Versailles-Setup-9.8.7.exe; do
    fill
    signed_by "$WORK/plain.pem"
    echo "changed" >>"$DIST/$changed"
    check "$changed changed" 1 "FAILED  $changed.sha256 is the digest" files
done
fill
signed_by "$WORK/plain.pem"
echo "another installer" >"$SETUP"
(cd "$DIST" && shasum -a 256 Versailles-Setup-9.8.7.exe >Versailles-Setup-9.8.7.exe.sha256)
check "the installer and its digest changed together" 1 "FAILED  Versailles-Setup-9.8.7.exe.sha256.sig was made" files
fill
signed_by "$WORK/other.pem"
check "signed with another key" 1 "FAILED  Versailles-Setup-9.8.7.exe.sha256.sig was made" files
signed_by "$WORK/plain.pem"
check "all five" 0 "can be published" files
check "without the report address in the environment" 1 "FAILED  VERSAILLES_REPORT_URL" \
    env -u VERSAILLES_REPORT_URL sh "$REPO/scripts/check-release-files.sh" "$DIST" 9.8.7
check "with an empty report address in the environment" 1 "FAILED  VERSAILLES_REPORT_URL" \
    env VERSAILLES_REPORT_URL= sh "$REPO/scripts/check-release-files.sh" "$DIST" 9.8.7
check "the same folder, another version" 1 "do NOT publish 9.8.8" sh "$REPO/scripts/check-release-files.sh" "$DIST" 9.8.8
check "a version that is not one" 2 "X.Y.Z" sh "$REPO/scripts/check-release-files.sh" "$DIST" v9.8.7
check "the key of the app does not accept this one" 1 "FAILED  Versailles-Setup-9.8.7.exe.sha256.sig was made" \
    sh "$ROOT/scripts/check-release-files.sh" "$DIST" 9.8.7

never_shown() { ! grep -F -- "$PASSWORD" "$WORK/everything.log" >/dev/null && echo "not there"; }
check "the password was never shown" 0 "not there" never_shown

echo
echo "release-files-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
