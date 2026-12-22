#!/bin/sh
# Makes the certificate that public releases of Tern for Mac are signed with, and stores it as the
# repository secrets MAC_SIGN_P12 and MAC_SIGN_PASSWORD. Run it once, on a computer signed in to `gh`.
#
# It's named "Tern for Mac" and says nothing about you. An Apple Development certificate holds your
# name and email, and everyone who downloads a release gets a copy of it. Nothing is kept here. If the
# secrets are lost, run this again, then rebuild the keychain helper for the new certificate
# (scripts/build-mac-keychain.sh), which only answers to an app signed with it. Everyone then signs
# in once more.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

cat > "$dir/cert.cnf" <<EOF
[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = Tern for Mac
[extensions]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
openssl rand -hex 24 > "$dir/password"
# macOS's own openssl, because its keychain can't read the .p12 files that newer ones write.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 -config "$dir/cert.cnf" -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$dir/key.pem" -in "$dir/cert.pem" -name "Tern for Mac" -passout "file:$dir/password" -out "$dir/cert.p12"

if [ "${1:-}" = "--to" ]; then # for trying it out: leave the files in a folder instead
  cp "$dir/cert.p12" "$dir/password" "$2"
  exit 0
fi
base64 < "$dir/cert.p12" | gh secret set MAC_SIGN_P12
tr -d '\n' < "$dir/password" | gh secret set MAC_SIGN_PASSWORD
echo "Stored MAC_SIGN_P12 and MAC_SIGN_PASSWORD."
