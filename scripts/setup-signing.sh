#!/bin/sh
# Create a reusable signing identity for local Swissroll builds.
set -eu
umask 077

IDENTITY="Swissroll Development"
if /usr/bin/security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "$IDENTITY already exists. Keeping the existing certificate."
    exit 0
fi

SIGNING_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/swissroll-signing.XXXXXX")"
trap 'rm -rf "$SIGNING_TEMP"' EXIT
trap 'exit 1' HUP INT TERM

cat > "$SIGNING_TEMP/certificate.conf" <<'CONFIG'
[req]
prompt = no
distinguished_name = subject
x509_extensions = extensions
[subject]
CN = Swissroll Development
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONFIG

/usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -config "$SIGNING_TEMP/certificate.conf" \
    -keyout "$SIGNING_TEMP/key.pem" -out "$SIGNING_TEMP/certificate.pem" 2> "$SIGNING_TEMP/openssl.log" || {
    cat "$SIGNING_TEMP/openssl.log" >&2
    exit 1
}
SWISSROLL_P12_PASSWORD="$(/usr/bin/openssl rand -hex 24)"
export SWISSROLL_P12_PASSWORD
/usr/bin/openssl pkcs12 -export -name "$IDENTITY" \
    -inkey "$SIGNING_TEMP/key.pem" -in "$SIGNING_TEMP/certificate.pem" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
    -out "$SIGNING_TEMP/identity.p12" -passout env:SWISSROLL_P12_PASSWORD
/usr/bin/security import "$SIGNING_TEMP/identity.p12" -f pkcs12 -P "$SWISSROLL_P12_PASSWORD" -x -T /usr/bin/codesign
unset SWISSROLL_P12_PASSWORD
echo "Created $IDENTITY in your default keychain."
echo "If Keychain asks, allow codesign to use this key."
