set -u
W=$RUNNER_TEMP/k; mkdir -p "$W"; KC=$HOME/Library/Keychains/terntest.keychain-db
security create-keychain -p x "$KC"; security set-keychain-settings -lut 3600 "$KC"; security unlock-keychain -p x "$KC"
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"'); security default-keychain -s "$KC"
sh scripts/make-mac-cert.sh --to "$W"
security import "$W/cert.p12" -k "$KC" -P "$(cat "$W/password")" -T /usr/bin/codesign >/dev/null
printf '%s' "$MAC_CERT_P12" | base64 --decode > "$W/a.p12"; security import "$W/a.p12" -k "$KC" -P "$MAC_CERT_PASSWORD" -T /usr/bin/codesign >/dev/null; rm "$W/a.p12"
security set-key-partition-list -S apple-tool:,apple: -s -k x "$KC" >/dev/null 2>&1
SELF=$(security find-identity -p codesigning | awk '/Tern for Mac/ {print $2; exit}')
APPLE=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
cd "$W"
mk() { clang -DV="\"$1\"" -framework Security -framework CoreFoundation "$GITHUB_WORKSPACE/.github/tmp-sign/kc.c" -o "$1"; codesign -f -s "$2" -i dev.tern.mail.mac "$1" 2>/dev/null; }
mk apple1 "$APPLE"; mk apple2 "$APPLE"; mk self1 "$SELF"; mk self2 "$SELF"; mk self3 "$SELF"
cd_() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
parts() { security dump-keychain -a "$KC" | python3 -c '
import sys,re,plistlib
t=sys.stdin.read()
for item in t.split("keychain: ")[1:]:
    if "\"svce\"<blob>=\"%s\""%sys.argv[1] not in item: continue
    for h in re.findall(r"description: ?(?:\")?([0-9a-fA-F]{40,})",item):
        try: print("  partitions:",[re.sub(r"teamid:.*","teamid:(yours)",p) for p in plistlib.loads(bytes.fromhex(h))["Partitions"]])
        except Exception as e: print("  ?",type(e).__name__)
    print("  acl entries:",item.count("entry "),"apps:",len(re.findall(r"\(OK\)|\(status",item)))
' "$1"; }
security dump-keychain "$KC" | grep -m1 version
echo "cdhash self1 $(cd_ self1) self2 $(cd_ self2)"
echo "== A: made by the self-signed app, then updates"; ./self1 write A; parts A; ./self1 read A; ./self2 read A
echo "== A2: can the next version replace it without reading it?"; ./self2 write A; parts A; ./self2 read A
echo "== B: made by the Apple-signed app, then its own update, then the self-signed one"; ./apple1 write B; parts B; ./apple2 read B; ./self1 read B
echo "== C: B after Always Allow in self1, then an update"
security add-generic-password -s C -a session -w token -T "$W/self1" "$KC"; security set-generic-password-partition-list -S "apple:,cdhash:$(cd_ self1)" -s C -a session -k x "$KC" >/dev/null 2>&1; echo "set $?"; parts C; ./self1 read C; ./self2 read C
echo "== D: C, saved again by self1"; ./self1 resave C; parts C; ./self2 read C
true
