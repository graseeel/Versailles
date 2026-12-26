#!/bin/sh
# Builds a notarized Versailles-<version>.dmg that opens without a security
# warning on Apple Silicon Macs. It publishes nothing.
#
# Usage:
#   scripts/release.sh --version 0.1.0            build, sign, notarize, staple, package
#   scripts/release.sh --version 0.1.0 --dry-run  everything except the submissions to Apple
#   scripts/release.sh --check                    report what is missing; changes nothing
#
# Signing uses the same configuration as scripts/package-app.sh:
# VERSAILLES_SIGN_IDENTITY, from the environment or ~/.config/versailles/signing.env.
# It must be a "Developer ID Application" identity. Notarization uses a
# notarytool keychain profile named by VERSAILLES_NOTARY_PROFILE (default
# versailles-notary). This script takes no password and no Team ID, and its
# whole output is filtered so certificate names and Team IDs do not reach a log.
#
# Output goes to VERSAILLES_RELEASE_DIR (default ~/.versailles-build/release).
set +x
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_NAME="Versailles.app"
RELEASE_DIR="${VERSAILLES_RELEASE_DIR:-${HOME}/.versailles-build/release}"
NOTARY_PROFILE="${VERSAILLES_NOTARY_PROFILE:-versailles-notary}"
SIGNING_ENV="${HOME}/.config/versailles/signing.env"
MINIMUM_MACOS=14

usage() {
    echo "Usage: scripts/release.sh --version X.Y.Z [--dry-run]"
    echo "       scripts/release.sh --check"
}

VERSION=""
DRY_RUN=0
CHECK=0
while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            VERSION=$2
            shift 2
            ;;
        --dry-run) DRY_RUN=1; shift ;;
        --check) CHECK=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            # The argument is not echoed: it could be a secret typed by mistake.
            echo "release: unknown argument" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ "$CHECK" -eq 0 ]; then
    if ! printf '%s' "$VERSION" | awk 'NR == 1 && /^[0-9]+\.[0-9]+\.[0-9]+$/ { ok = 1 } END { exit !(ok && NR == 1) }'; then
        echo "release: --version X.Y.Z is required" >&2
        usage >&2
        exit 2
    fi
fi

# Same source as package-app.sh. Its output is discarded: a broken line in the
# file would otherwise be echoed by the shell, values included.
if [ -z "${VERSAILLES_SIGN_IDENTITY:-}" ] && [ -f "$SIGNING_ENV" ]; then
    if ! (. "$SIGNING_ENV") >/dev/null 2>&1; then
        echo "release: the signing configuration file could not be loaded" >&2
        exit 1
    fi
    # Exported, so package-app.sh also sees the optional entitlements and profile.
    set -a
    . "$SIGNING_ENV" >/dev/null 2>&1
    set +a
fi
SIGN_IDENTITY="${VERSAILLES_SIGN_IDENTITY:-}"

# codesign also takes the certificate's SHA-1 fingerprint. The keychain lists it in capitals.
is_fingerprint() {
    [ "${#1}" -eq 40 ] || return 1
    case "$1" in *[!0-9A-Fa-f]*) return 1 ;; esac
}
if is_fingerprint "$SIGN_IDENTITY"; then
    SIGN_IDENTITY=$(printf '%s' "$SIGN_IDENTITY" | tr '[:lower:]' '[:upper:]')
fi

# Everything that must never be printed, one value per line, longest first.
IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
REDACT=$(
    {
        printf '%s\n' "$SIGN_IDENTITY"
        printf '%s\n' "$IDENTITIES" | sed -n 's/^[^"]*"\(.*\)".*$/\1/p'
    } | awk '
        function add(value) {
            if (length(value) >= 3 && value != "Developer ID Application" && value != "Apple Development" && !(value in seen)) {
                seen[value] = 1
                values[++count] = value
            }
        }
        {
            add($0)
            name = $0
            sub(/^[^:]*: /, "", name)
            if (match(name, / \([A-Z0-9]+\)$/)) {
                add(substr(name, RSTART + 2, RLENGTH - 3))
                name = substr(name, 1, RSTART - 1)
            }
            if (name != $0) add(name)
        }
        END {
            for (i = 1; i <= count; i++)
                for (j = i + 1; j <= count; j++)
                    if (length(values[j]) > length(values[i])) { t = values[i]; values[i] = values[j]; values[j] = t }
            for (i = 1; i <= count; i++) print values[i]
        }'
)

redact() {
    VERSAILLES_REDACT="$REDACT" LC_ALL=C awk '
        function literal(line, value, replacement,    out, at) {
            out = ""
            while ((at = index(line, value)) > 0) {
                out = out substr(line, 1, at - 1) replacement
                line = substr(line, at + length(value))
            }
            return out line
        }
        BEGIN {
            count = split(ENVIRON["VERSAILLES_REDACT"], secrets, "\n")
            home = ENVIRON["HOME"]
            c = "[A-Z0-9]"
            team = c c c c c c c c c c
        }
        {
            line = $0
            for (i = 1; i <= count; i++) if (secrets[i] != "") line = literal(line, secrets[i], "[redacted]")
            gsub(/Authority=.*/, "Authority=[redacted]", line)
            gsub(/TeamIdentifier=.*/, "TeamIdentifier=[redacted]", line)
            gsub(/(Developer ID [A-Za-z]+|Apple Development|Apple Distribution): [^"]*/, "Developer ID: [redacted]", line)
            gsub(/subject\.(OU|CN|O)\] *= *("[^"]*"|[^ ]+)/, "subject] = [redacted]", line)
            gsub("\\(" team "\\)", "([redacted])", line)
            gsub("[Tt]eam[ _-]?(ID|Id|id|Identifier)[\": =]+" team, "team [redacted]", line)
            gsub(/[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z][A-Za-z]+(\.[A-Za-z]+)*/, "[email]", line)
            # Written as $HOME so printed commands still work and the user name stays out.
            if (length(home) > 1) line = literal(line, home, "$HOME")
            print line
            fflush()
        }'
}

fail() {
    echo "release: ERROR: $1" >&2
    exit 1
}

step() {
    echo "[release] $1"
}

MISSING=0
report() {
    # report <ok:0|1> <label> <what to do when missing>
    if [ "$1" -eq 0 ]; then
        echo "[release] ok: $2"
    else
        echo "[release] MISSING: $2. $3"
        MISSING=1
    fi
}

# A development profile lists the devices it was made for. Its contents are never printed.
profile_names_no_device() {
    # Relative paths start where package-app.sh reads them.
    profile=$(cd "$ROOT" && security cms -D -i "$1" 2>/dev/null) || return 1
    printf '%s\n' "$profile" | plutil -extract TeamIdentifier xml1 -o - - >/dev/null 2>&1 || return 1
    ! printf '%s\n' "$profile" | plutil -extract ProvisionedDevices xml1 -o - - >/dev/null 2>&1
}

check_prerequisites() {
    for tool in swift xcrun codesign security spctl hdiutil ditto shasum plutil xattr; do
        if command -v "$tool" >/dev/null 2>&1; then found=0; else found=1; fi
        report "$found" "tool $tool" "Install Xcode or the Command Line Tools."
    done
    for tool in notarytool stapler otool vtool lipo strip install_name_tool; do
        if xcrun -f "$tool" >/dev/null 2>&1; then found=0; else found=1; fi
        report "$found" "tool $tool" "Install Xcode or the Command Line Tools."
    done

    # The Command Line Tools alone cannot build the app: SwiftUI's macros ship with Xcode.
    if xcodebuild -version >/dev/null 2>&1; then found=0; else found=1; fi
    report "$found" "full Xcode" "Install Xcode and select it with xcode-select."

    found=1
    if is_fingerprint "$SIGN_IDENTITY"; then
        # Its own line in the keychain must name a Developer ID Application certificate.
        if printf '%s\n' "$IDENTITIES" | awk -v id="$SIGN_IDENTITY" '
            $2 == id && /^[^"]*"Developer ID Application/ { ok = 1 }
            END { exit !ok }'; then found=0; fi
    else
        case "$SIGN_IDENTITY" in
            "Developer ID Application"*)
                if printf '%s\n' "$IDENTITIES" | grep -F -- "$SIGN_IDENTITY" >/dev/null; then found=0; fi
                ;;
        esac
    fi
    report "$found" "Developer ID Application signing identity" \
        "Set VERSAILLES_SIGN_IDENTITY to one that is installed in the keychain (see docs/publicar-versao.md)."

    if [ -n "${VERSAILLES_PROVISION_PROFILE:-}" ]; then
        if profile_names_no_device "$VERSAILLES_PROVISION_PROFILE"; then found=0; else found=1; fi
        report "$found" "provisioning profile for distribution" \
            "VERSAILLES_PROVISION_PROFILE cannot be read or lists devices, and it would travel inside the app. Use a Developer ID profile or unset it."
    fi

    # Asks Apple for the history of submissions: it proves the profile works and uploads nothing.
    if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then found=0; else found=1; fi
    report "$found" "notarization keychain profile '$NOTARY_PROFILE'" \
        "Create it with: xcrun notarytool store-credentials $NOTARY_PROFILE (also fails when offline)."
}

# Notarizes one file and stops unless Apple answers Accepted. notarytool exits 0
# for a refused submission, so the status is read from its answer.
notarize() {
    file=$1
    answer="$WORK/notary.json"
    step "Submitting $(basename "$file") to Apple and waiting..."
    code=0
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json >"$answer" || code=$?
    status=$(plutil -extract status raw -o - "$answer" 2>/dev/null || true)
    if [ "$code" -ne 0 ] || [ "$status" != "Accepted" ]; then
        cat "$answer" >&2 || true
        echo >&2
        id=$(plutil -extract id raw -o - "$answer" 2>/dev/null || true)
        if [ -n "$id" ]; then
            xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
        fi
        fail "Apple did not accept $(basename "$file")"
    fi
    step "Accepted: $(basename "$file")"
}

assess() {
    # assess <label> <spctl arguments...>
    label=$1
    shift
    code=0
    verdict=$(spctl --assess --verbose=4 "$@" 2>&1) || code=$?
    printf '%s\n' "$verdict"
    [ "$code" -eq 0 ] || fail "Gatekeeper rejected the $label"
    case "$verdict" in
        *"source=Notarized Developer ID"*) ;;
        *) fail "Gatekeeper did not report the $label as notarized" ;;
    esac
}

verify_bundle() {
    app=$1
    bin="$app/Contents/MacOS/Versailles"
    plist="$app/Contents/Info.plist"

    for document in LICENSE NOTICE; do
        cmp -s "$ROOT/$document" "$app/Contents/Resources/$document" || fail "$document is missing from the app"
    done

    built=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
    [ "$built" = "$VERSION" ] || fail "Info.plist has version '$built', expected '$VERSION'"

    minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")
    [ "${minimum%%.*}" -le "$MINIMUM_MACOS" ] || fail "Info.plist requires macOS $minimum"
    minos=$(xcrun vtool -show-build "$bin" | awk '$1 == "minos" { print $2; exit }')
    [ -n "$minos" ] && [ "${minos%%.*}" -le "$MINIMUM_MACOS" ] || fail "the binary requires macOS ${minos:-unknown}"

    case " $(xcrun lipo -archs "$bin") " in
        *" arm64 "*) ;;
        *) fail "the binary has no arm64 code" ;;
    esac

    # A library that exists only on the build Mac makes the app crash at launch elsewhere.
    xcrun otool -L "$bin" >"$WORK/libraries.txt"
    awk 'NR > 1 && !/, weak\)/ { print $1 }' "$WORK/libraries.txt" >"$WORK/required.txt"
    while IFS= read -r library; do
        case "$library" in
            /usr/lib/*|/System/*) ;;
            @rpath/*)
                [ -e "$app/Contents/Frameworks/${library#@rpath/}" ] || fail "library not inside the app: $library"
                ;;
            @executable_path/*)
                [ -e "$app/Contents/MacOS/${library#@executable_path/}" ] || fail "library not inside the app: $library"
                ;;
            *) fail "library outside the system and the app: $library" ;;
        esac
    done <"$WORK/required.txt"

    # Such a path shows the account name to everyone who downloads the app.
    if LC_ALL=C grep -raF -- "$HOME/" "$app" >/dev/null; then
        fail "the app contains a path under your home folder"
    fi

    codesign --verify --deep --strict "$app" || fail "the app signature does not verify"
    signature=$(codesign -dv --verbose=4 "$app" 2>&1)
    case "$signature" in
        *"(runtime)"*) ;;
        *) fail "the app is not signed with the hardened runtime" ;;
    esac
    case "$signature" in
        *"Timestamp="*) ;;
        *) fail "the app signature has no secure timestamp" ;;
    esac
    case "$signature" in
        *"Authority=Developer ID Application"*) ;;
        *) fail "the app is not signed with a Developer ID Application certificate" ;;
    esac
}

main() {
    if [ "$CHECK" -eq 1 ]; then
        check_prerequisites
        if [ "$MISSING" -ne 0 ]; then
            exit 1
        fi
        step "Everything needed for a release is present."
        exit 0
    fi

    step "Checking prerequisites..."
    check_prerequisites
    [ "$MISSING" -eq 0 ] || fail "prerequisites are missing"

    if [ "$DRY_RUN" -eq 1 ]; then
        out="$RELEASE_DIR/dist/dry-run"
    else
        out="$RELEASE_DIR/dist"
    fi
    name="Versailles-$VERSION"
    WORK="$RELEASE_DIR/work"
    rm -rf "$WORK"
    mkdir -p "$WORK" "$out"
    # A failed run must not leave an older file that looks like this release.
    rm -f "$out/$name.dmg" "$out/$name.dmg.sha256"

    step "Building and signing the app..."
    VERSAILLES_VERSION="$VERSION" VERSAILLES_SIGN_IDENTITY="$SIGN_IDENTITY" \
        VERSAILLES_SCRATCH_PATH="$RELEASE_DIR/build" sh "$ROOT/scripts/package-app.sh" ||
        fail "package-app.sh failed"
    app="$RELEASE_DIR/build/$APP_NAME"
    [ -d "$app" ] || fail "package-app.sh produced no app"

    step "Checking the app..."
    verify_bundle "$app"

    if [ "$DRY_RUN" -eq 1 ]; then
        step "Dry run: the app is not sent to Apple."
    else
        ditto -c -k --keepParent "$app" "$WORK/$name.zip" || fail "could not zip the app"
        notarize "$WORK/$name.zip"
        xcrun stapler staple "$app" || fail "could not staple the app"
        xcrun stapler validate "$app" || fail "the app has no valid ticket"
        assess app --type execute "$app"
    fi

    step "Creating $name.dmg..."
    dmg="$WORK/$name.dmg"
    sh "$ROOT/scripts/dmg/make-dmg.sh" "$app" "$dmg" || fail "could not create the disk image"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$dmg" || fail "could not sign the disk image"
    codesign --verify --strict "$dmg" || fail "the disk image signature does not verify"

    if [ "$DRY_RUN" -eq 1 ]; then
        step "Dry run: the disk image is not sent to Apple."
    else
        notarize "$dmg"
        xcrun stapler staple "$dmg" || fail "could not staple the disk image"
        xcrun stapler validate "$dmg" || fail "the disk image has no valid ticket"
        assess "disk image" --type open --context context:primary-signature "$dmg"
    fi

    # After stapling, which changes the file. The bare name lets `shasum -c` work anywhere.
    (cd "$WORK" && shasum -a 256 "$name.dmg" >"$name.dmg.sha256") || fail "could not hash the disk image"
    mv "$dmg" "$WORK/$name.dmg.sha256" "$out/"
    rm -rf "$WORK"

    step "Done: $out/$name.dmg"
    if [ "$DRY_RUN" -eq 1 ]; then
        step "DRY RUN: this file is NOT notarized. Do not share it."
        step "After a real run, these are the steps that are left (nothing was published):"
    else
        step "Nothing was published. These are the steps that are left:"
    fi
    # The Mac and Windows always go out together, in one release with one number.
    dist="$RELEASE_DIR/dist"
    setup="Versailles-Setup-$VERSION.exe"
    step "1. Put $setup in that folder, write its digest and sign it:"
    printf '  (cd "%s" && shasum -a 256 %s >%s.sha256)\n' "$dist" "$setup" "$setup"
    printf '  "%s/scripts/sign-windows-update.sh" "%s/%s.sha256"\n' "$ROOT" "$dist" "$setup"
    step "2. Check the five files and create the GitHub release as a draft:"
    printf '  "%s/scripts/check-release-files.sh" "%s" %s &&\n' "$ROOT" "$dist" "$VERSION"
    printf '  gh release create v%s' "$VERSION"
    printf ' "%s"' "$dist/$name.dmg" "$dist/$name.dmg.sha256" "$dist/$setup" "$dist/$setup.sha256" "$dist/$setup.sha256.sig"
    printf ' --title "Versailles %s" --generate-notes --draft\n' "$VERSION"
}

# The whole run goes through the filter; the exit status travels on descriptor 3.
exec 4>&1
status=$(
    {
        {
            set +e
            (set -e; main) 2>&1 3>&- 4>&-
            echo $? >&3
        } | redact >&4 3>&-
    } 3>&1
)
exec 4>&-
exit "${status:-1}"
