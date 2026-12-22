# Which signatures keep access to a keychain item when the program is rebuilt? Prints no names.
set -u
cd "$RUNNER_TEMP"
KC=$PWD/t.keychain-db; security create-keychain -p x "$KC"; security set-keychain-settings -lut 3600 "$KC"; security unlock-keychain -p x "$KC"
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"'); security default-keychain -s "$KC"
cat > c.cnf <<'C'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Tern for Mac
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config c.cnf -keyout k.pem -out c.pem 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey k.pem -in c.pem -out c.p12 -passout pass:p -name "Tern for Mac"
security import c.p12 -k "$KC" -P p -T /usr/bin/codesign >/dev/null
printf '%s' "$MAC_CERT_P12" | base64 --decode > a.p12; security import a.p12 -k "$KC" -P "$MAC_CERT_PASSWORD" -T /usr/bin/codesign >/dev/null; rm a.p12
security set-key-partition-list -S apple-tool:,apple: -s -k x "$KC" >/dev/null 2>&1
echo "valid identities listed: $(security find-identity -v -p codesigning | grep -c 'Tern for Mac')"
SELF=$(security find-identity -p codesigning | awk '/Tern for Mac/ {print $2; exit}')
APPLE=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
src=$GITHUB_WORKSPACE/.github/tmp-sign/kc.c
trial() { # name identity
  for b in 1 2; do clang -DV="\"$b\"" -framework Security -framework CoreFoundation "$src" -o "$1-$b"; codesign -f -s "$2" -i "dev.tern.try.$1" "$1-$b" 2>/dev/null || echo "codesign failed"; codesign --verify "$1-$b" && echo "$1-$b verifies"; done
  echo "== $1"; ./$1-1 write "svc-$1"; ./$1-1 read "svc-$1"; ./$1-2 read "svc-$1"
}
trial adhoc -
trial self "$SELF"
trial apple "$APPLE"
cp /dev/null /dev/null
