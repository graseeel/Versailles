#!/usr/bin/env bash
set -euo pipefail

# Idempotent installer for VersaillesTestHost.app, CLI, signing identity, and Aqua LaunchAgent.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="VersaillesTestHost.app"
APP_INSTALL_DIR="${HOME}/Applications"
APP_DEST="${APP_INSTALL_DIR}/${APP_NAME}"
CLI_DEST_DIR="${HOME}/.local/bin"
CLI_DEST="${CLI_DEST_DIR}/versailles-testhost"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
PLIST_LABEL="dev.versailles.testhost"
PLIST_DEST="${LAUNCH_AGENTS_DIR}/${PLIST_LABEL}.plist"
LOG_DIR="${HOME}/Library/Logs/VersaillesTestHost"
APP_SUPPORT_DIR="${HOME}/Library/Application Support/Versailles"
CONFIG_DIR="${HOME}/.config/versailles"
ALLOWLIST_FILE="${CONFIG_DIR}/testhost-allow.txt"

CERT_NAME="Versailles Local TestHost Signing"
KEYCHAIN_PATH="${HOME}/Library/Keychains/versailles-signing.keychain-db"
PASS_FILE="${CONFIG_DIR}/testhost-keychain.password"

# Repository root allowed by the TestHost: VERSAILLES_REPO_ROOT, else the clone this script is in,
# else ~/Developer/Versailles.
REPO_ROOT="${VERSAILLES_REPO_ROOT:-}"
if [[ -z "${REPO_ROOT}" ]]; then
    REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
    [[ -f "${REPO_ROOT}/Package.swift" ]] || REPO_ROOT="${HOME}/Developer/Versailles"
fi
REPO_ROOT_XML="$(printf '%s' "${REPO_ROOT}" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')"

# 1. Ensure stable local code-signing identity exists.
"${SCRIPT_DIR}/setup-signing.sh"

# 2. Seed allowlist file if missing and ensure ~/.versailles-build/ subtree is allowed (preserves user edits).
mkdir -p "${CONFIG_DIR}" "${APP_SUPPORT_DIR}" "${LOG_DIR}" "${APP_INSTALL_DIR}" "${CLI_DEST_DIR}" "${LAUNCH_AGENTS_DIR}"
chmod 700 "${CONFIG_DIR}" "${APP_SUPPORT_DIR}" "${LOG_DIR}"
BUILD_ALLOW_ENTRY="${HOME}/.versailles-build/"
if [[ ! -f "${ALLOWLIST_FILE}" ]]; then
    cat > "${ALLOWLIST_FILE}" <<EOF
# Additional executable paths allowed by VersaillesTestHost (one per line).
# Binaries inside ${REPO_ROOT}/ are already allowed automatically.
# Lines ending in / allow executables inside that directory subtree.
/usr/bin/true
${BUILD_ALLOW_ENTRY}
EOF
    chmod 600 "${ALLOWLIST_FILE}"
elif ! grep -Fqx "${BUILD_ALLOW_ENTRY}" "${ALLOWLIST_FILE}"; then
    printf '\n%s\n' "${BUILD_ALLOW_ENTRY}" >> "${ALLOWLIST_FILE}"
    echo "[install] Added ${BUILD_ALLOW_ENTRY} to ${ALLOWLIST_FILE}"
fi

# 3. Build release binaries via SwiftPM outside the synced repository.
SCRATCH_PATH="${HOME}/.versailles-build/testhost"
echo "[install] Building VersaillesTestHost (release, scratch=${SCRATCH_PATH})..."
mkdir -p "${SCRATCH_PATH}"
swift build -c release --package-path "${SCRIPT_DIR}" --scratch-path "${SCRATCH_PATH}" --jobs 2
BIN_DIR="$(swift build -c release --package-path "${SCRIPT_DIR}" --scratch-path "${SCRATCH_PATH}" --show-bin-path)"

# 4. Assemble .app bundle in a temporary staging directory before swapping.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT
STAGE_APP="${STAGE_DIR}/${APP_NAME}"
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Helpers"

cp "${SCRIPT_DIR}/Resources/Info.plist" "${STAGE_APP}/Contents/Info.plist"
cp "${BIN_DIR}/VersaillesTestHost" "${STAGE_APP}/Contents/MacOS/VersaillesTestHost"
cp "${BIN_DIR}/versailles-testhost" "${STAGE_APP}/Contents/Helpers/versailles-testhost"
chmod 755 "${STAGE_APP}/Contents/MacOS/VersaillesTestHost" "${STAGE_APP}/Contents/Helpers/versailles-testhost"

# 5. Sign inner helper and .app bundle with the persistent certificate.
KEYCHAIN_PASS="$(cat "${PASS_FILE}")"
security unlock-keychain -p "${KEYCHAIN_PASS}" "${KEYCHAIN_PATH}"

# Pin a stable designated requirement based on bundle identifier + certificate leaf hash.
CERT_PEM="$(mktemp)"
trap 'rm -rf "${STAGE_DIR}" "${CERT_PEM}"' EXIT
security find-certificate -c "${CERT_NAME}" -p "${KEYCHAIN_PATH}" > "${CERT_PEM}"
CERT_SHA1="$(openssl x509 -in "${CERT_PEM}" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]')"
REQ_STRING="=designated => identifier \"${PLIST_LABEL}\" and certificate leaf = H\"${CERT_SHA1}\""

echo "[install] Signing ${APP_NAME} with stable certificate (sha1=${CERT_SHA1})..."
codesign --force --sign "${CERT_NAME}" --keychain "${KEYCHAIN_PATH}" --timestamp=none \
    "${STAGE_APP}/Contents/Helpers/versailles-testhost"
codesign --force --sign "${CERT_NAME}" --keychain "${KEYCHAIN_PATH}" --timestamp=none \
    --requirements "${REQ_STRING}" \
    "${STAGE_APP}"

echo "[install] Verifying signature and designated requirement..."
codesign --verify --deep --strict "${STAGE_APP}"
codesign -d -r- "${STAGE_APP}"

# 6. Install .app atomically (replace existing copy) and link CLI.
rm -rf "${APP_DEST}.new"
mv "${STAGE_APP}" "${APP_DEST}.new"
rm -rf "${APP_DEST}"
mv "${APP_DEST}.new" "${APP_DEST}"
ln -sf "${APP_DEST}/Contents/Helpers/versailles-testhost" "${CLI_DEST}"

# 7. Write LaunchAgent plist locked to Aqua GUI session.
cat > "${PLIST_DEST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${PLIST_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${APP_DEST}/Contents/MacOS/VersaillesTestHost</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>VERSAILLES_REPO_ROOT</key>
        <string>${REPO_ROOT_XML}</string>
    </dict>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_DIR}/stdout.log</string>
    <key>StandardErrorPath</key>
    <string>${LOG_DIR}/stderr.log</string>
</dict>
</plist>
EOF

# 8. (Re)load LaunchAgent inside gui/<uid>.
USER_UID="$(id -u)"
DOMAIN="gui/${USER_UID}"
echo "[install] Loading LaunchAgent in ${DOMAIN}/${PLIST_LABEL}..."
if launchctl print "${DOMAIN}/${PLIST_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "${DOMAIN}/${PLIST_LABEL}" >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do
        if ! launchctl print "${DOMAIN}/${PLIST_LABEL}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
    sleep 0.2
fi

bootstrapped=0
for attempt in 1 2 3; do
    if launchctl bootstrap "${DOMAIN}" "${PLIST_DEST}"; then
        bootstrapped=1
        break
    fi
    sleep 0.5
done
if [[ "${bootstrapped}" -ne 1 ]]; then
    echo "[install] ERROR: launchctl bootstrap failed for ${DOMAIN}/${PLIST_LABEL}" >&2
    exit 1
fi
launchctl kickstart -k "${DOMAIN}/${PLIST_LABEL}"

# Wait up to 5 s for the Unix socket to accept status requests.
for _ in $(seq 1 25); do
    if "${CLI_DEST}" status >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done

echo "[install] Status from inside VersaillesTestHost.app:"
"${CLI_DEST}" status
