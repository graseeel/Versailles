#!/bin/sh
# How the two ends meet. The private key never enters the repository.
# OpenSSL writes a DER signature; the app accepts that and the 64 raw bytes.
#
#   openssl ecparam -name prime256v1 -genkey -noout -out update-private.pem
#   openssl ec -in update-private.pem -pubout -outform DER | tail -c 64 | xxd -p -c 64
#     (the last 64 bytes of the public DER are X||Y, the form the app keeps)
#
#   openssl dgst -sha256 -sign update-private.pem -out Versailles-Setup-0.2.2.exe.sha256.sig \
#     Versailles-Setup-0.2.2.exe.sha256
#
# The .sha256 file is what `shasum -a 256` writes: "<digest>  Versailles-Setup-<version>.exe"
set -eu
echo "See the comments in this file: nothing is signed unless a key and a file are given."
if [ "${1:-}" = "--sign" ] && [ -n "${2:-}" ] && [ -n "${3:-}" ]; then
    openssl dgst -sha256 -sign "$2" -out "$3.sig" "$3"
fi
