#!/bin/bash
# Creates a self-signed code-signing identity in your login keychain, once per Mac.
#
# build.sh signs with it when present. macOS then ties Accessibility and Input
# Monitoring to this certificate instead of to each build's ad-hoc signature, so
# rebuilding no longer means granting them again. The private key never leaves your
# keychain, and none of this is committed.
set -euo pipefail

NAME="${SIGN_IDENTITY:-SimpleMuteMac Local Signing}"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "==> \"$NAME\" already exists"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=$(openssl rand -hex 16)

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -subj "/CN=$NAME" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null

# -legacy: the keychain cannot read OpenSSL 3's default PKCS#12 encryption.
LEGACY=""
openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
openssl pkcs12 -export $LEGACY -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -out "$TMP/id.p12" -passout "pass:$PASS"

security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P "$PASS" -T /usr/bin/codesign

echo "==> \"$NAME\" created. Run ./build.sh, then grant permissions one last time."
