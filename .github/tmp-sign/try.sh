# Three updates in a row, from the current release, with a sign-in in a keychain like the login one.
set -eu
W=$RUNNER_TEMP/u; mkdir -p "$W/www"; KC=$HOME/Library/Keychains/terntest.keychain-db
security create-keychain -p x "$KC"; security set-keychain-settings -lut 7200 "$KC"; security unlock-keychain -p x "$KC"
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"'); security default-keychain -s "$KC"
printf '%s' "$MAC_SIGN_P12" | base64 --decode > "$W/c.p12"; security import "$W/c.p12" -k "$KC" -P "$MAC_SIGN_PASSWORD" -T /usr/bin/codesign >/dev/null; rm "$W/c.p12"
security set-key-partition-list -S apple-tool:,apple: -s -k x "$KC" >/dev/null 2>&1
ID=$(security find-identity -p codesigning | awk '/"Tern for Mac"/ { print $2; exit }')
gh release download mac-100 --repo "$GITHUB_REPOSITORY" -p Tern.zip -D "$W/old"; ditto -x -k "$W/old/Tern.zip" /Applications
echo "START"; security dump-keychain "$KC" | grep -m1 version
LEAF=$(codesign -d -r- /Applications/Tern.app 2>&1 | sed -n 's/.*leaf = H"\(.*\)"/\1/p'); echo "release certificate $LEAF"
[ "$(echo "$LEAF" | tr a-f A-F)" = "$ID" ] && echo "same as the signing secret"
H=ios/MacKeychain/tern-keychain
if [ ! -f $H ]; then sh scripts/build-mac-keychain.sh "$LEAF"; echo "HELPER $(base64 -i $H | tr -d '\n')"; fi
shasum -a 256 $H; codesign -dvv $H 2>&1 | grep -E "flags|Identifier"
APP=$(BUILD_NUMBER=5001 sh scripts/build-mac.sh)
SU=ios/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
publish() {
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $1" "$APP/Contents/Info.plist"; sh scripts/sign-mac.sh "$APP" "$ID"
  rm -f "$W/www/Tern.zip"; ditto -c -k --sequesterRsrc --keepParent "$APP" "$W/www/Tern.zip"
  A=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SU" --ed-key-file - "$W/www/Tern.zip")
  echo "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\"><channel><title>t</title><item><title>$1</title><sparkle:version>$1</sparkle:version><enclosure url=\"https://localhost:8443/Tern.zip\" $A type=\"application/octet-stream\" /></item></channel></rss>" > "$W/www/appcast.xml"
}
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 90 -subj /CN=localhost -config <(printf '[req]\ndistinguished_name=d\nx509_extensions=e\n[d]\n[e]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:true\nextendedKeyUsage=serverAuth\n') -keyout "$W/k.pem" -out "$W/s.pem" 2>/dev/null
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$W/s.pem"
cat > "$W/serve.py" <<'P'
import http.server,ssl,sys,os
os.chdir(sys.argv[1]+'/www')
class H(http.server.SimpleHTTPRequestHandler):
    def any(self):
        a=self.headers.get('Authorization','')
        if a: open(sys.argv[1]+'/auth.log','a').write(a+'\n')
        self.send_response(503); self.send_header('Content-Length','0'); self.end_headers()
    def do_GET(self): self.any() if '/api/' in self.path or '/auth/' in self.path else super().do_GET()
    do_POST=any
s=http.server.ThreadingHTTPServer(('localhost',8443),H)
c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1]+'/s.pem',sys.argv[1]+'/k.pem'); s.socket=c.wrap_socket(s.socket,server_side=True); s.serve_forever()
P
python3 "$W/serve.py" "$W" 2> "$W/serve.log" &
TOKEN=$(openssl rand -hex 32)
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" /Applications/Tern.app/Contents/Info.plist; }
hash_() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
start() { : > "$W/auth.log"; : > "$W/serve.log"; /Applications/Tern.app/Contents/MacOS/Tern -serverURL https://localhost:8443 -SUFeedURL https://localhost:8443/appcast.xml > "$W/app.log" 2>&1 & P=$!; }
signedin() { for i in $(seq 1 "$1"); do grep -q "Bearer $TOKEN" "$W/auth.log" && { echo "  $(version): signed in, no prompt"; return 0; }; sleep 1; done; echo "  $(version): NOT signed in (SecurityAgent running: $(pgrep -x SecurityAgent >/dev/null && echo yes || echo no))"; return 1; }
takeupdate() { for i in $(seq 1 45); do grep -q "Tern.zip" "$W/serve.log" && break; sleep 1; done; sleep 10; osascript -e 'tell application id "dev.tern.mail.mac" to quit' || kill $P; for i in $(seq 1 30); do [ "$(version)" = "$1" ] && break; sleep 1; done; echo "  updated to $(version)"; [ "$(version)" = "$1" ]; }
allow() { security set-generic-password-partition-list -S "apple:,cdhash:$(hash_ /Applications/Tern.app)" -s dev.tern.mail -a session -k x "$KC" >/dev/null 2>&1; }

echo "== mac-100, allowed, as on Sri's Mac"
security add-generic-password -s dev.tern.mail -a session -w "$TOKEN" -T /Applications/Tern.app "$KC"; allow
publish 5001; start; signedin 20; takeupdate 5001
echo "== first version with the helper, before anyone answers the prompt"
start; signedin 12 || true; kill -9 $P; pkill -9 SecurityAgent || true; sleep 1
echo "== the same, after Always Allow"
allow; publish 5002; start; signedin 20
security find-generic-password -s dev.tern.mail >/dev/null 2>&1 && echo "  old item still there" || echo "  old item gone"
takeupdate 5002
echo "== next update"; publish 5003; start; signedin 20; takeupdate 5003
echo "== the one after"; start; signedin 20; kill $P; sleep 1
codesign --verify --deep --strict /Applications/Tern.app && echo "signature ok"
echo "== other programs asking the helper"
HH=/Applications/Tern.app/Contents/Helpers/tern-keychain; set +e
"$HH" read dev.tern.mail.mac session | wc -c; "$HH" read dev.tern.mail.mac session >/dev/null; echo "  from a shell: exit $? (2 is refused)"
security find-generic-password -s dev.tern.mail.mac >/dev/null && echo "  the item is in the keychain"
cat > "$W/spy.c" <<'C'
#include <Security/Security.h>
#include <stdio.h>
int main(void){ SecKeychainSetUserInteractionAllowed(false); UInt32 n; void *d; printf("  read directly by another program: %d\n",(int)SecKeychainFindGenericPassword(0,17,"dev.tern.mail.mac",7,"session",&n,&d,0)); }
C
clang -w -framework Security "$W/spy.c" -o "$W/spy"; "$W/spy"
true
