#!/usr/bin/env bash
set -euo pipefail

# Creates a persistent self-signed code-signing certificate in a dedicated user keychain.
# Idempotent: reuses the existing keychain and identity so TCC grants survive rebuilds.

CERT_NAME="Versailles Local TestHost Signing"
KEYCHAIN_PATH="${HOME}/Library/Keychains/versailles-signing.keychain-db"
CONFIG_DIR="${HOME}/.config/versailles"
PASS_FILE="${CONFIG_DIR}/testhost-keychain.password"

mkdir -p "${CONFIG_DIR}" "${HOME}/Library/Keychains"
chmod 700 "${CONFIG_DIR}"

if [[ ! -f "${PASS_FILE}" ]]; then
    umask 077
    openssl rand -base64 32 > "${PASS_FILE}"
fi
chmod 600 "${PASS_FILE}"
KEYCHAIN_PASS="$(cat "${PASS_FILE}")"

if [[ ! -f "${KEYCHAIN_PATH}" ]]; then
    echo "[signing] Creating keychain: ${KEYCHAIN_PATH}"
    security create-keychain -p "${KEYCHAIN_PASS}" "${KEYCHAIN_PATH}"
fi

# Unlock first so set-keychain-settings succeeds over SSH when the keychain is locked.
security unlock-keychain -p "${KEYCHAIN_PASS}" "${KEYCHAIN_PATH}"
# Disable auto-lock so automated rebuilds over SSH can sign non-interactively.
security set-keychain-settings "${KEYCHAIN_PATH}" || \
    echo "[signing] Warning: could not update keychain auto-lock settings; continuing with unlocked keychain." >&2

if security find-identity -v -p codesigning "${KEYCHAIN_PATH}" | grep -Fq "${CERT_NAME}"; then
    echo "[signing] Reusing existing code-signing identity: ${CERT_NAME}"
    exit 0
fi

# Also check non-valid list in case the self-signed cert is present without System trust.
if security find-certificate -c "${CERT_NAME}" "${KEYCHAIN_PATH}" >/dev/null 2>&1; then
    echo "[signing] Found existing self-signed certificate: ${CERT_NAME}"
    exit 0
fi

TMPDIR_CERT="$(mktemp -d)"
trap 'rm -rf "${TMPDIR_CERT}"' EXIT
chmod 700 "${TMPDIR_CERT}"

EXT_FILE="${TMPDIR_CERT}/openssl.cnf"
cat > "${EXT_FILE}" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_codesign

[dn]
CN = ${CERT_NAME}

[v3_codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "[signing] Generating self-signed code-signing certificate: ${CERT_NAME}"
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMPDIR_CERT}/key.pem" \
    -out "${TMPDIR_CERT}/cert.pem" \
    -days 3650 \
    -config "${EXT_FILE}" >/dev/null 2>&1

P12_PASS="$(openssl rand -hex 24)"
export_and_import_pkcs12() {
    openssl pkcs12 -export "$@" \
        -inkey "${TMPDIR_CERT}/key.pem" \
        -in "${TMPDIR_CERT}/cert.pem" \
        -out "${TMPDIR_CERT}/identity.p12" \
        -name "${CERT_NAME}" \
        -passout "pass:${P12_PASS}" >/dev/null 2>&1
    security import "${TMPDIR_CERT}/identity.p12" \
        -k "${KEYCHAIN_PATH}" \
        -P "${P12_PASS}" \
        -T /usr/bin/codesign \
        -T /usr/bin/security >/dev/null 2>&1
}

# New OpenSSL versions emit PKCS12 the Security framework rejects
# ("MAC verification failed"); the legacy format imports fine there and
# on remotes that reuse an existing identity this code never runs.
if ! export_and_import_pkcs12; then
    echo "[signing] Default PKCS12 format rejected by Security; retrying with -legacy."
    export_and_import_pkcs12 -legacy
fi

# Allow codesign to access the private key without interactive GUI prompts.
security set-key-partition-list \
    -S apple-tool:,apple:,codesign: \
    -s \
    -k "${KEYCHAIN_PASS}" \
    "${KEYCHAIN_PATH}" >/dev/null

echo "[signing] Installed certificate into ${KEYCHAIN_PATH}"
