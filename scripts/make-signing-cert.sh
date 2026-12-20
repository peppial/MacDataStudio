#!/bin/bash
# One time: creates a self-signed code-signing identity "MacDataStudio Dev" in the login keychain.
# bundle.sh signs with it, so the app keeps the same identity across rebuilds and the Keychain
# "Always Allow" answer sticks (ad-hoc signatures change with every build).
# Remove later with: security delete-identity -c "MacDataStudio Dev"
set -euo pipefail
NAME="MacDataStudio Dev"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then echo "$NAME already exists"; exit 0; fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$T/key.pem" -out "$T/cert.pem" -config "$T/cfg" 2>/dev/null
PASS=$(uuidgen)
/usr/bin/openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -out "$T/id.p12" -passout "pass:$PASS" 2>/dev/null
security import "$T/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created $NAME"
