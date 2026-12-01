#!/bin/bash
# One-time: create a self-signed code-signing identity in its own keychain, so rebuilds keep the
# same signature and macOS remembers the Screen Recording / Microphone permission.
# Touches neither the login keychain nor any trust settings. Remove with:
#   rm -rf "$HOME/Library/Application Support/SmokeMirrors/signing"
set -euo pipefail
DIR="$HOME/Library/Application Support/SmokeMirrors/signing"
KC="$DIR/smokemirrors.keychain-db"
NAME="Smoke Mirrors Local Signing"
OPENSSL=/usr/bin/openssl   # system LibreSSL: its PKCS#12 output is what `security import` expects

if [ -f "$KC" ]; then echo "identity already exists: $KC"; exit 0; fi
mkdir -p "$DIR"; chmod 700 "$DIR"
PW=$($OPENSSL rand -hex 24)
printf '%s' "$PW" > "$DIR/password"; chmod 600 "$DIR/password"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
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
CNF
$OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
$OPENSSL pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -passout pass:"$PW" -out "$TMP/id.p12" 2>/dev/null

# create-keychain adds the new keychain to the search list; put the original list back afterwards
ORIG=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"; line="${line%\"}"; line="${line#\"}"
  [ -n "$line" ] && ORIG+=("$line")
done < <(security list-keychains -d user)

security create-keychain -p "$PW" "$KC"
security list-keychains -d user -s "${ORIG[@]}"
security set-keychain-settings "$KC"                       # no auto-lock timeout
security unlock-keychain -p "$PW" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KC" >/dev/null
echo "created '$NAME' in $KC"
