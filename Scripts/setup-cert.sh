#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=Scripts/signing-common.sh
source "$SCRIPT_DIR/signing-common.sh"

CERT_NAME="$JUMP_LOCAL_CERT_NAME"

if [[ -n "$(jump_find_identity "$CERT_NAME")" ]]; then
    echo "Certificate '$CERT_NAME' already exists in Keychain."
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/cert.cfg" <<EOF
[ req ]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no

[ req_dn ]
CN = $CERT_NAME
O = Jump Local

[ codesign_ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMP_DIR/key.pem" \
    -out "$TMP_DIR/cert.pem" \
    -days 3650 \
    -config "$TMP_DIR/cert.cfg" 2>/dev/null

openssl pkcs12 -export \
    -inkey "$TMP_DIR/key.pem" \
    -in "$TMP_DIR/cert.pem" \
    -out "$TMP_DIR/cert.p12" \
    -passout pass:jump-local-dev

security import "$TMP_DIR/cert.p12" \
    -k "$HOME/Library/Keychains/login.keychain-db" \
    -P "jump-local-dev" \
    -T /usr/bin/codesign

security add-trusted-cert -d -r trustRoot -p codeSign \
    -k "$HOME/Library/Keychains/login.keychain-db" \
    "$TMP_DIR/cert.pem"

echo "Created and trusted '$CERT_NAME' in login keychain."
