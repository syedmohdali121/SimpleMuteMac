#!/bin/bash
# Creates a self-signed code-signing identity in your login keychain, once per Mac.
#
# build.sh signs with it when present. macOS then ties Accessibility and Input
# Monitoring to this certificate instead of to each build's ad-hoc signature, so
# rebuilding no longer means granting them again. Release packaging never uses it.
#
# The private key is imported non-extractable and only ever touches disk encrypted,
# in a private temporary folder that is removed afterwards. To remove the identity,
# delete both "SimpleMuteMac Local Signing" entries (certificate and key) in Keychain
# Access. Apps already signed with it keep their permissions; a new identity does not
# inherit them.
set -euo pipefail
umask 077

NAME="${SIGN_IDENTITY:-SimpleMuteMac Local Signing}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "\"$NAME\""; then
    echo "==> \"$NAME\" already exists"
    exit 0
fi
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "A certificate named \"$NAME\" exists without its private key, so it cannot sign."
    echo "Delete it in Keychain Access, then run this again."
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=$(openssl rand -hex 16)

# The key is written encrypted with PASS, never in the clear.
openssl req -x509 -newkey rsa:2048 -days 3650 \
    -keyout "$TMP/key.pem" -passout "pass:$PASS" -out "$TMP/cert.pem" -subj "/CN=$NAME" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null

# -legacy: the keychain cannot read OpenSSL 3's default PKCS#12 encryption.
LEGACY=""
openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
openssl pkcs12 -export $LEGACY -inkey "$TMP/key.pem" -passin "pass:$PASS" \
    -in "$TMP/cert.pem" -name "$NAME" -out "$TMP/id.p12" -passout "pass:$PASS"

# -x: the private key cannot be exported from the keychain again.
security import "$TMP/id.p12" -k "$KEYCHAIN" \
    -P "$PASS" -x -T /usr/bin/codesign

echo "==> \"$NAME\" created. Run ./build.sh, then grant permissions one last time."
