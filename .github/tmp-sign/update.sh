# Does an installed release update to one signed the new way, and that one to the next?
set -eu
W=$RUNNER_TEMP/u; mkdir -p "$W/www"; KC=$W/t.keychain-db
security create-keychain -p x "$KC"; security set-keychain-settings -lut 3600 "$KC"; security unlock-keychain -p x "$KC"
sh scripts/make-mac-cert.sh --to "$W"
security import "$W/cert.p12" -k "$KC" -P "$(cat "$W/password")" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k x "$KC" >/dev/null 2>&1
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"')
APP=$(BUILD_NUMBER=5001 sh scripts/build-mac.sh)
codesign -dvv "$APP" 2>&1 | grep -E "Authority|Identifier|flags"
codesign -d -r- "$APP" 2>&1 | tail -1
LC_ALL=C grep -rlaiE "gowda|srikanth|Apple Development" "$APP" && echo "NAME FOUND" || echo "no name in the app"
SU=ios/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
publish() { # build number
  rm -f "$W/www/Tern.zip"; ditto -c -k --sequesterRsrc --keepParent "$APP" "$W/www/Tern.zip"
  A=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SU" --ed-key-file - "$W/www/Tern.zip")
  cat > "$W/www/appcast.xml" <<X
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>t</title><item><title>$1</title>
<sparkle:version>$1</sparkle:version><sparkle:shortVersionString>0.1.$1</sparkle:shortVersionString>
<enclosure url="https://localhost:8443/Tern.zip" $A type="application/octet-stream" /></item></channel></rss>
X
}
# A local https server, which only this machine trusts.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 90 -subj /CN=localhost -config <(printf '[req]\ndistinguished_name=d\nx509_extensions=e\n[d]\n[e]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:true\nextendedKeyUsage=serverAuth\n') -keyout "$W/k.pem" -out "$W/s.pem" 2>/dev/null
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$W/s.pem"
cat > "$W/serve.py" <<'P'
import http.server,ssl,sys,os
os.chdir(sys.argv[1]+'/www')
s=http.server.ThreadingHTTPServer(('localhost',8443),http.server.SimpleHTTPRequestHandler)
c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1]+'/s.pem',sys.argv[1]+'/k.pem'); s.socket=c.wrap_socket(s.socket,server_side=True); s.serve_forever()
P
python3 "$W/serve.py" "$W" 2> "$W/serve.log" & 
sleep 1; curl -sf https://localhost:8443/ >/dev/null && echo "server up"
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" /Applications/Tern.app/Contents/Info.plist; }
gh release download "$OLD" --repo "$GITHUB_REPOSITORY" -p Tern.zip -D "$W/old"; ditto -x -k "$W/old/Tern.zip" /Applications
defaults write dev.tern.mail.mac SUFeedURL https://localhost:8443/appcast.xml
update() { # expected
  echo "installed: $(version), signed by $(codesign -dvv /Applications/Tern.app 2>&1 | sed -n 's/^Authority=//p' | head -1 | cut -c1-17)"
  /Applications/Tern.app/Contents/MacOS/Tern -SUFeedURL https://localhost:8443/appcast.xml > "$W/app.log" 2>&1 & P=$!
  for i in $(seq 1 45); do grep -q "Tern.zip" "$W/serve.log" && break; sleep 1; done
  sleep 12; osascript -e 'tell application id "dev.tern.mail.mac" to quit' || kill $P
  for i in $(seq 1 30); do [ "$(version)" = "$1" ] && break; sleep 1; done
  if [ "$(version)" = "$1" ]; then echo "UPDATED to $(version)"; else echo "FAILED: still $(version)"; cat "$W/serve.log"; tail -5 "$W/app.log" | cut -c1-300; log show --last 3m --style compact --predicate 'process == "Tern" OR process == "Autoupdate"' 2>/dev/null | grep -iE "sparkle|sign|error|valid" | tail -30 | cut -c1-300; exit 1; fi
  codesign --verify --deep --strict /Applications/Tern.app && echo "signature ok"
  : > "$W/serve.log"
}
publish 5001; update 5001
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 5002" "$APP/Contents/Info.plist"
sh scripts/sign-mac.sh "$APP" "$(security find-identity -p codesigning | awk '/"Tern for Mac"/ { print $2; exit }')"
publish 5002; update 5002
/Applications/Tern.app/Contents/MacOS/Tern & sleep 6; pgrep -x Tern >/dev/null && echo "the updated app runs"; pkill -x Tern || true
