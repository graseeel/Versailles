#!/bin/sh
# Prints, as PEM, the public key that the app checks Windows updates with. It is read from the code, so the scripts and the
# app can never disagree. Used by sign-windows-update.sh and check-release-files.sh.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SOURCE="$ROOT/Sources/VersaillesMac/Updates/UpdateReleaseSignature.swift"

POINT=$(LC_ALL=C sed -n 's/^.*static let publicKey: \[UInt8\] = key(from: "\([0-9a-f]*\)").*$/\1/p' "$SOURCE")
[ "${#POINT}" -eq 128 ] || { echo "update-public-key: no public key of 64 bytes in the code" >&2; exit 1; }

echo "-----BEGIN PUBLIC KEY-----"
# What comes before X||Y in every P-256 public key: the algorithm, the curve and "uncompressed".
printf '%s' "3059301306072a8648ce3d020106082a8648ce3d03010703420004$POINT" | xxd -r -p | openssl base64
echo "-----END PUBLIC KEY-----"
