#!/bin/sh
# Self-contained stub tests for scripts/release.sh (no network, no keychain, no
# build, no signing). swift, xcrun, codesign, security, spctl, hdiutil, ditto and
# xattr are fakes on PATH; the real scripts/package-app.sh assembles the bundle.
# Tests:
#   - a real run notarizes, staples and hashes, and publishes nothing
#   - --dry-run sends nothing to Apple; --check changes nothing
#   - Apple refusing the app or the disk image leaves no release file
#   - the installer window goes into the image; a failure halfway unmounts it
#   - missing notary profile, wrong identity, wrong version, outside library
#   - a path under the home folder in the app, or a profile that lists devices, stops it
#   - no certificate name, Team ID, e-mail or password reaches the log
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
RELEASE_SCRIPT="$ROOT/scripts/release.sh"
[ -f "$RELEASE_SCRIPT" ] || { echo "FAIL: release.sh not found at $RELEASE_SCRIPT" >&2; exit 1; }
[ -x /usr/libexec/PlistBuddy ] || { echo "SKIP: release.sh needs macOS"; exit 0; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-release-test.XXXXXX")
cleanup_work() {
    rm -rf "$WORK"
}
trap cleanup_work EXIT

PASS=0
FAIL=0

assert_eq() {
    label=$1 expected=$2 actual=$3
    if [ "$expected" = "$actual" ]; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label (expected '$expected', got '$actual')" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_true() {
    label=$1
    shift
    if "$@"; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label" >&2
        FAIL=$((FAIL + 1))
    fi
}

has() { grep -F -- "$1" "$2" >/dev/null 2>&1; }
lacks() { ! has "$1" "$2"; }

# Invented values that must never show up in the output.
NAME="Zed Example"
TEAM="ZZTEAM1234"
EMAIL="zed@example.com"
PASSWORD="abcd-efgh-ijkl-mnop"
IDENTITY="Developer ID Application: $NAME ($TEAM)"
FINGERPRINT="ABCDEF0123456789ABCDEF0123456789ABCDEF01"
OTHER_FINGERPRINT="1234567890ABCDEF1234567890ABCDEF12345678"
export FAKE_FINGERPRINT="$FINGERPRINT" FAKE_OTHER_FINGERPRINT="$OTHER_FINGERPRINT"
export FAKE_NAME="$NAME" FAKE_TEAM="$TEAM" FAKE_EMAIL="$EMAIL" FAKE_IDENTITY="$IDENTITY"
unset VERSAILLES_SIGN_IDENTITY VERSAILLES_NOTARY_PROFILE VERSAILLES_PROVISION_PROFILE \
    VERSAILLES_SIGN_ENTITLEMENTS VERSAILLES_VERSION VERSAILLES_SCRATCH_PATH VERSAILLES_RELEASE_DIR \
    VERSAILLES_REPORT_URL

STUBS="$WORK/bin"
mkdir -p "$STUBS"

cat > "$STUBS/security" <<'EOF'
#!/bin/sh
printf 'security: %s\n' "$*" >> "$STUB_TRACE"
if [ "$1" = cms ]; then exec cat "$4"; fi
printf '  1) %s "%s"\n' "$FAKE_FINGERPRINT" "${STUB_KEYCHAIN_IDENTITY:-$FAKE_IDENTITY}"
printf '  2) %s "Apple Development: %s (%s)"\n' "$FAKE_OTHER_FINGERPRINT" "$FAKE_NAME" "$FAKE_TEAM"
echo "     2 valid identities found"
EOF

cat > "$STUBS/swift" <<'EOF'
#!/bin/sh
arguments=$* scratch="" show=0
while [ $# -gt 0 ]; do
    case "$1" in
        --scratch-path) scratch=$2; shift ;;
        --show-bin-path) show=1 ;;
    esac
    shift
done
if [ "$show" -eq 1 ]; then
    echo "$scratch/bin"
else
    echo "swift: $arguments" >> "$STUB_TRACE"
    mkdir -p "$scratch/bin"
    printf '#!/bin/sh\n%s\n' "${STUB_BINARY_TEXT:-}" > "$scratch/bin/VersaillesApp"
    chmod +x "$scratch/bin/VersaillesApp"
fi
EOF

cat > "$STUBS/xcrun" <<'EOF'
#!/bin/sh
printf 'xcrun: %s\n' "$*" >> "$STUB_TRACE"
tool=$1
shift
case "$tool" in
    -f) echo "/fake/$1" ;;
    metal|metallib) exit 1 ;;
    otool)
        if [ "$1" = -l ]; then
            printf '          cmd LC_RPATH\n         path /usr/lib/swift (offset 12)\n'
            printf '          cmd LC_RPATH\n         path /Users/someone/build/Frameworks (offset 12)\n'
            exit 0
        fi
        echo "$2:"
        echo "	/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)"
        echo "	/System/Library/Frameworks/AppKit.framework/AppKit (compatibility version 1.0.0, current version 1.0.0)"
        if [ -n "${STUB_EXTRA_LIBRARY:-}" ]; then
            echo "	$STUB_EXTRA_LIBRARY (compatibility version 1.0.0, current version 1.0.0)"
        fi
        ;;
    vtool) echo "    minos ${STUB_MINOS:-14.0}" ;;
    lipo) echo arm64 ;;
    stapler) exit 0 ;;
    notarytool)
        case "$1" in
            history) exit "${STUB_PROFILE_STATUS:-0}" ;;
            submit)
                echo "Conducting pre-submission checks for team $FAKE_TEAM as $FAKE_EMAIL" >&2
                status=Accepted
                case "$2" in *."${STUB_REFUSE:-none}") status=Invalid ;; esac
                printf '{"id":"11111111-2222","message":"done","status":"%s"}\n' "$status"
                ;;
            log) printf '{"teamId":"%s","signer":"%s","account":"%s","issue":"not signed"}\n' \
                    "$FAKE_TEAM" "$FAKE_IDENTITY" "$FAKE_EMAIL" ;;
        esac
        ;;
esac
EOF

cat > "$STUBS/xcodebuild" <<'EOF'
#!/bin/sh
exit "${STUB_XCODEBUILD_STATUS:-0}"
EOF

cat > "$STUBS/codesign" <<'EOF'
#!/bin/sh
printf 'codesign: %s\n' "$*" >> "$STUB_TRACE"
case "$1" in
    -dv)
        echo "flags=0x10000(runtime)" >&2
        echo "Authority=$FAKE_IDENTITY" >&2
        echo "Timestamp=1 Jan 2027" >&2
        echo "TeamIdentifier=$FAKE_TEAM" >&2
        ;;
    -d) echo "designated => anchor apple generic and certificate leaf[subject.OU] = $FAKE_TEAM" >&2 ;;
esac
exit 0
EOF

cat > "$STUBS/spctl" <<'EOF'
#!/bin/sh
printf 'spctl: %s\n' "$*" >> "$STUB_TRACE"
echo "fake: accepted"
echo "source=Notarized Developer ID"
echo "origin=$FAKE_IDENTITY"
EOF

cat > "$STUBS/hdiutil" <<'EOF'
#!/bin/sh
printf 'hdiutil: %s\n' "$*" >> "$STUB_TRACE"
verb=$1 source="" last=""
[ "$verb" != "${STUB_HDIUTIL_FAILS:-none}" ] || exit 1
while [ $# -gt 0 ]; do
    case "$1" in
        -srcfolder) source=$2 ;;
        -mountpoint) echo "$2" > "$STUB_TRACE.mounted" ;;
    esac
    last=$1
    shift
done
case "$verb" in
    create)
        ls -A "$source" > "$STUB_TRACE.dmg-contents"
        cp "$source/.DS_Store" "$STUB_TRACE.ds-store"
        cp "$source/.background/background.tiff" "$STUB_TRACE.background"
        echo "disk image" > "$last"
        ;;
    detach) rm -f "$STUB_TRACE.mounted" ;;
    convert) echo "disk image" > "$last" ;;
esac
EOF

cat > "$STUBS/ditto" <<'EOF'
#!/bin/sh
case "$1" in
    -c) for last; do :; done; echo zip > "$last" ;;
    *) cp -R "$1" "$2" ;;
esac
EOF

cat > "$STUBS/xattr" <<'EOF'
#!/bin/sh
printf 'xattr: %s\n' "$*" >> "$STUB_TRACE"
exit "${STUB_XATTR_STATUS:-0}"
EOF

chmod +x "$STUBS"/*

# Fresh sandbox per test case.
setup_case() {
    CASE_DIR="$WORK/$1"
    OUT="$CASE_DIR/out"
    LOG="$CASE_DIR/output.log"
    TRACE="$CASE_DIR/trace.log"
    mkdir -p "$CASE_DIR/home"
    : > "$TRACE"
    export STUB_TRACE="$TRACE"
    unset STUB_REFUSE STUB_PROFILE_STATUS STUB_EXTRA_LIBRARY STUB_MINOS STUB_KEYCHAIN_IDENTITY STUB_XCODEBUILD_STATUS \
        STUB_BINARY_TEXT STUB_HDIUTIL_FAILS STUB_XATTR_STATUS VERSAILLES_PROVISION_PROFILE
}

# run_release <script> <args...>; sets RC, output in $LOG.
run_script() {
    script=$1
    shift
    set +e
    HOME="$CASE_DIR/home" PATH="$STUBS:$PATH" VERSAILLES_RELEASE_DIR="$OUT" \
        VERSAILLES_SIGN_IDENTITY="${CASE_IDENTITY-$IDENTITY}" sh "$script" "$@" > "$LOG" 2>&1
    RC=$?
    set -e
    cat "$LOG" >> "$WORK/all-output.log"
}
run_release() { run_script "$RELEASE_SCRIPT" "$@"; }

submissions() { grep -c '^xcrun: notarytool submit' "$TRACE" || true; }
no_release_file() { [ ! -e "$OUT/dist/Versailles-0.1.0.dmg" ] && [ ! -e "$OUT/dist/Versailles-0.1.0.dmg.sha256" ]; }

echo "Test 1: a real run"
setup_case real
run_release --version 0.1.0
assert_eq "exit code" "0" "$RC"
assert_true "disk image exists" test -f "$OUT/dist/Versailles-0.1.0.dmg"
assert_true "checksum verifies" sh -c 'cd "$1" && shasum -a 256 -c Versailles-0.1.0.dmg.sha256 >/dev/null' _ "$OUT/dist"
assert_eq "app and disk image submitted" "2" "$(submissions)"
assert_eq "app and disk image stapled" "2" "$(grep -c '^xcrun: stapler staple' "$TRACE")"
assert_true "disk image assessed" has "spctl: --assess --verbose=4 --type open" "$TRACE"
assert_true "Applications shortcut in the image" has "Applications" "$TRACE.dmg-contents"
assert_true "disk icon in the image" has ".VolumeIcon.icns" "$TRACE.dmg-contents"
assert_true "window layout in the image" cmp -s "$ROOT/Resources/DiskImage/DS_Store" "$TRACE.ds-store"
assert_true "window background in the image" cmp -s "$ROOT/Resources/DiskImage/background.tiff" "$TRACE.background"
assert_true "disk icon switched on" has "xattr: -wx com.apple.FinderInfo 000000000000000004" "$TRACE"
assert_true "mounted without opening a window" has "-nobrowse -noautoopen" "$TRACE"
assert_true "unmounted at the end" test ! -e "$TRACE.mounted"
assert_true "still HFS+ and compressed" sh -c 'grep -q "create .*-fs HFS+" "$1" && grep -q "convert .*-format UDZO" "$1"' _ "$TRACE"
assert_true "LICENSE in the app" cmp -s "$ROOT/LICENSE" "$OUT/build/Versailles.app/Contents/Resources/LICENSE"
assert_true "NOTICE in the app" cmp -s "$ROOT/NOTICE" "$OUT/build/Versailles.app/Contents/Resources/NOTICE"
assert_true "sound of the name in the app" cmp -s "$ROOT/Resources/NameSound/versailles.f16" "$OUT/build/Versailles.app/Contents/Resources/versailles.f16"
assert_true "debug paths stripped" has "xcrun: strip -S" "$TRACE"
assert_true "build folder rpath removed" has "install_name_tool -delete_rpath /Users/someone/build/Frameworks" "$TRACE"
assert_true "system rpath kept" lacks "-delete_rpath /usr/lib/swift" "$TRACE"
assert_true "shows the GitHub command" has 'gh release create v0.1.0 "' "$LOG"
for file in Versailles-0.1.0.dmg Versailles-0.1.0.dmg.sha256 Versailles-Setup-0.1.0.exe Versailles-Setup-0.1.0.exe.sha256 \
    Versailles-Setup-0.1.0.exe.sha256.sig; do
    assert_true "the command takes $file" sh -c 'grep "gh release create" "$1" | grep -F "/dist/$2\"" >/dev/null' _ "$LOG" "$file"
done
assert_true "only after the five files are checked" has "scripts/check-release-files.sh\" \"" "$LOG"
assert_true "says nothing was published" has "Nothing was published" "$LOG"

echo "Test 2: the requested version reaches Info.plist"
setup_case version
run_release --version 2.3.4
assert_eq "exit code" "0" "$RC"
assert_eq "Info.plist version" "2.3.4" \
    "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUT/build/Versailles.app/Contents/Info.plist")"
assert_true "no report address by default" lacks "VersaillesReportURL" "$OUT/build/Versailles.app/Contents/Info.plist"
setup_case report_address
export VERSAILLES_REPORT_URL="https://reports.example.com/a&b"
run_release --version 2.3.4
unset VERSAILLES_REPORT_URL
assert_eq "exit code with a report address" "0" "$RC"
assert_eq "Info.plist report address" "https://reports.example.com/a&b" \
    "$(/usr/libexec/PlistBuddy -c 'Print :VersaillesReportURL' "$OUT/build/Versailles.app/Contents/Info.plist")"

echo "Test 3: --dry-run sends nothing"
setup_case dry
run_release --version 0.1.0 --dry-run
assert_eq "exit code" "0" "$RC"
assert_eq "no submission" "0" "$(submissions)"
assert_true "no stapling" lacks "xcrun: stapler" "$TRACE"
assert_true "image kept apart" test -f "$OUT/dist/dry-run/Versailles-0.1.0.dmg"
assert_true "no file where a real release goes" no_release_file
assert_true "warns it is not notarized" has "NOT notarized" "$LOG"

echo "Test 4: --check changes nothing and names what is missing"
setup_case check_ok
run_release --check
assert_eq "exit code when complete" "0" "$RC"
assert_true "nothing created" test ! -e "$OUT"
setup_case check_missing
export STUB_PROFILE_STATUS=69
CASE_IDENTITY=""
run_release --check
unset CASE_IDENTITY
assert_eq "exit code when missing" "1" "$RC"
assert_true "names the identity" has "MISSING: Developer ID Application signing identity" "$LOG"
assert_true "names the profile" has "MISSING: notarization keychain profile 'versailles-notary'" "$LOG"
assert_true "nothing created" test ! -e "$OUT"

echo "Test 5: missing notary profile stops before building"
setup_case no_profile
export STUB_PROFILE_STATUS=69
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "no build" lacks "swift: build" "$TRACE"

echo "Test 5b: Command Line Tools without Xcode"
setup_case no_xcode
export STUB_XCODEBUILD_STATUS=1
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "says why" has "MISSING: full Xcode" "$LOG"
assert_true "no build" lacks "swift: build" "$TRACE"

echo "Test 6: only a Developer ID Application identity is accepted"
setup_case apple_development
export STUB_KEYCHAIN_IDENTITY="Apple Development: $NAME ($TEAM)"
CASE_IDENTITY="$STUB_KEYCHAIN_IDENTITY"
run_release --version 0.1.0
unset CASE_IDENTITY
assert_eq "exit code" "1" "$RC"
assert_true "no build" lacks "swift: build" "$TRACE"

echo "Test 6b: the identity as a fingerprint"
for id in "$FINGERPRINT" "$(printf '%s' "$FINGERPRINT" | tr '[:upper:]' '[:lower:]')"; do
    setup_case "fingerprint_$id"
    CASE_IDENTITY="$id"
    run_release --version 0.1.0
    assert_eq "exit code" "0" "$RC"
    assert_true "signs with the fingerprint" has "--sign $FINGERPRINT" "$TRACE"
    assert_true "never without Apple's timestamp" lacks "--timestamp=none" "$TRACE"
done
# Another kind of certificate, one that is not in the keychain, and one digit short.
for id in "$OTHER_FINGERPRINT" 0000000000000000000000000000000000000000 "${FINGERPRINT%?}"; do
    setup_case "fingerprint_refused_$id"
    CASE_IDENTITY="$id"
    run_release --version 0.1.0
    assert_eq "exit code" "1" "$RC"
    assert_true "says why" has "MISSING: Developer ID Application signing identity" "$LOG"
    assert_true "no build" lacks "swift: build" "$TRACE"
done
unset CASE_IDENTITY

echo "Test 7: Apple refuses the app"
setup_case refuse_app
export STUB_REFUSE=zip
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "says it was refused" has "Apple did not accept Versailles-0.1.0.zip" "$LOG"
assert_true "prints Apple's log" has '"issue":"not signed"' "$LOG"
assert_true "nothing stapled" lacks "xcrun: stapler" "$TRACE"
assert_true "no release file" no_release_file

echo "Test 8: Apple refuses the disk image; an older file does not survive"
setup_case refuse_dmg
mkdir -p "$OUT/dist"
echo old > "$OUT/dist/Versailles-0.1.0.dmg"
export STUB_REFUSE=dmg
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "no release file" no_release_file

echo "Test 8b: a disk image that fails halfway is unmounted and leaves no file"
setup_case icon_fails
export STUB_XATTR_STATUS=1
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "says why" has "could not set the disk icon" "$LOG"
assert_true "unmounted" test ! -e "$TRACE.mounted"
assert_true "no release file" no_release_file
for verb in create attach convert; do
    setup_case "hdiutil_$verb"
    export STUB_HDIUTIL_FAILS=$verb
    run_release --version 0.1.0
    assert_eq "$verb fails: exit code" "1" "$RC"
    assert_true "$verb fails: nothing left mounted" test ! -e "$TRACE.mounted"
    assert_true "$verb fails: no release file" no_release_file
done

echo "Test 8c: the window layout that is in the repository"
LAYOUT="$ROOT/Resources/DiskImage/DS_Store"
TIFF="$ROOT/Resources/DiskImage/background.tiff"
binary_has() { LC_ALL=C grep -aF -- "$1" "$2" >/dev/null; }
binary_lacks() { ! binary_has "$1" "$2"; }
assert_true "points at the background" binary_has "/.background/background.tiff" "$LAYOUT"
# With this record, Finder in macOS 26.2 and later shows no background at all.
assert_true "has no pBBk record" binary_lacks "pBBk" "$LAYOUT"
assert_true "no path from the Mac that made it" binary_lacks "/Users/" "$LAYOUT"
assert_true "no path in the background" binary_lacks "/Users/" "$TIFF"
assert_eq "1x and 2x in one file" "2" "$(tiffutil -info "$TIFF" 2>/dev/null | grep -c 'Image Width: \(660\|1320\) ')"
assert_true "background up to 500 KB" test "$(wc -c < "$TIFF")" -le 512000

echo "Test 9: wrong version"
setup_case bad_version
for bad in "" "0.1" "v0.1.0" "0.1.0-beta" '0.1.0; touch x'; do
    run_release --version "$bad"
    assert_eq "rejects '$bad'" "2" "$RC"
done
# A package script that writes another version: the bundle check catches it.
setup_case plist_mismatch
FAKE_ROOT="$CASE_DIR/repo"
mkdir -p "$FAKE_ROOT/scripts"
cp -R "$ROOT/Resources" "$ROOT/LICENSE" "$ROOT/NOTICE" "$FAKE_ROOT/"
cp -R "$RELEASE_SCRIPT" "$ROOT/scripts/dmg" "$FAKE_ROOT/scripts/"
sed 's/ShortVersionString ${VERSAILLES_VERSION}/ShortVersionString 9.9.9/' \
    "$ROOT/scripts/package-app.sh" > "$FAKE_ROOT/scripts/package-app.sh"
run_script "$FAKE_ROOT/scripts/release.sh" --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "names both versions" has "Info.plist has version '9.9.9', expected '0.1.0'" "$LOG"
assert_eq "no submission" "0" "$(submissions)"

echo "Test 10: a library or a system version that friends do not have"
setup_case outside_library
export STUB_EXTRA_LIBRARY="@rpath/libswiftCompatibilitySpan.dylib"
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "names the library" has "library not inside the app" "$LOG"
setup_case new_minimum
export STUB_MINOS=26.0
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"

echo "Test 10b: the account name does not travel in the app"
setup_case home_path
export STUB_BINARY_TEXT="$CASE_DIR/home/code/File.swift"
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "says why" has "contains a path under your home folder" "$LOG"
assert_eq "no submission" "0" "$(submissions)"
assert_true "no release file" no_release_file
assert_true "the build leaves such paths out" has "-file-prefix-map -Xswiftc $CASE_DIR/home=" "$TRACE"

echo "Test 10c: a provisioning profile that lists devices"
DEVICE="00008103-000A1B2C3D4E5F60"
profile() {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>%s<key>TeamIdentifier</key><array><string>%s</string></array></dict></plist>\n' "$1" "$TEAM"
}
setup_case profile_devices
export VERSAILLES_PROVISION_PROFILE="$CASE_DIR/development.provisionprofile"
profile "<key>ProvisionedDevices</key><array><string>$DEVICE</string></array>" > "$VERSAILLES_PROVISION_PROFILE"
run_release --version 0.1.0
assert_eq "exit code" "1" "$RC"
assert_true "says why" has "MISSING: provisioning profile for distribution" "$LOG"
assert_true "no build" lacks "swift: build" "$TRACE"
assert_true "the device is not printed" lacks "$DEVICE" "$LOG"
setup_case profile_unreadable
export VERSAILLES_PROVISION_PROFILE="$CASE_DIR/none.provisionprofile"
run_release --version 0.1.0
assert_eq "one that cannot be read: exit code" "1" "$RC"
assert_true "no build" lacks "swift: build" "$TRACE"
setup_case profile_distribution
export VERSAILLES_PROVISION_PROFILE="$CASE_DIR/distribution.provisionprofile"
profile "<key>ProvisionsAllDevices</key><true/>" > "$VERSAILLES_PROVISION_PROFILE"
run_release --version 0.1.0
assert_eq "one for every Mac: exit code" "0" "$RC"
assert_true "it is in the app" cmp -s "$VERSAILLES_PROVISION_PROFILE" "$OUT/build/Versailles.app/Contents/embedded.provisionprofile"

echo "Test 11: secrets that try to reach the log"
setup_case unknown_argument
run_release --password "$PASSWORD"
assert_eq "exit code" "2" "$RC"
# Identity read from signing.env, as on a maintainer's Mac.
setup_case signing_env
mkdir -p "$CASE_DIR/home/.config/versailles"
printf 'VERSAILLES_SIGN_IDENTITY="%s"\n' "$IDENTITY" > "$CASE_DIR/home/.config/versailles/signing.env"
CASE_IDENTITY=""
run_release --version 0.1.0
assert_eq "signing.env is used" "0" "$RC"
# A broken line must not be echoed back by the shell.
printf 'VERSAILLES_SIGN_IDENTITY="x"\n%s)(\n' "$PASSWORD" > "$CASE_DIR/home/.config/versailles/signing.env"
run_release --version 0.1.0
unset CASE_IDENTITY
assert_true "broken signing.env fails" test "$RC" -ne 0
ALL="$WORK/all-output.log"
assert_true "the fakes did print the values (filter saw them)" has "TeamIdentifier=[redacted]" "$ALL"
assert_true "no certificate name" lacks "$NAME" "$ALL"
assert_true "no Team ID" lacks "$TEAM" "$ALL"
assert_true "no fingerprint" lacks "$FINGERPRINT" "$ALL"
assert_true "no e-mail" lacks "$EMAIL" "$ALL"
assert_true "no password" lacks "$PASSWORD" "$ALL"
assert_true "no home directory" lacks "$WORK/signing_env/home/" "$ALL"

echo
echo "release-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
