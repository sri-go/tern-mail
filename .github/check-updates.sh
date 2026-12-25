#!/bin/bash
# Updates a real Tern for Mac with Sparkle, from a feed on this machine, the ways it happens in use.
# Run by mac-update.yml. It replaces /Applications/Tern.app, so don't run it on a Mac you use.
#   check-updates.sh <a Debug build of Tern.app> <the signing identity's hash> <Sparkle's bin folder>
set -euo pipefail
[ -n "${CI:-}" ] || { echo "This replaces /Applications/Tern.app. Run it on a build machine." >&2; exit 1; }
built=$1 identity=$2 sparkle=$3
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
app=/Applications/Tern.app
id=dev.tern.mail.mac
staging="$HOME/Library/Caches/$id/org.sparkle-project.Sparkle/Installation"
mkdir "$work/feed"

# A key pair just for this run.
cat > "$work/keys.swift" <<'EOF'
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
EOF
read -r private public < <(swift "$work/keys.swift")

# Builds 1 to 3 are the same app but for their number.
for n in 1 2 3; do
  copy="$work/$n/Tern.app"
  mkdir "$work/$n" && ditto "$built" "$copy"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" -c "Set :CFBundleShortVersionString 0.1.$n" \
    -c "Set :SUPublicEDKey $public" -c "Set :SUFeedURL http://localhost:8099/appcast.xml" \
    -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$copy/Contents/Info.plist"
  sh "$here/scripts/sign-mac.sh" "$copy" "$identity"
  ditto -c -k --sequesterRsrc --keepParent "$copy" "$work/$n.zip"
done

serve() {
  python3 -m http.server 8099 --directory "$work/feed" >> "$work/server.log" 2>&1 & server=$!
  curl -s --retry 20 --retry-delay 1 --retry-connrefused -o /dev/null http://localhost:8099/
}
publish() { # publish <build> [without its download]
  local attrs; attrs=$(printf '%s' "$private" | "$sparkle/sign_update" --ed-key-file - "$work/$1.zip")
  [ -n "${2:-}" ] || cp "$work/$1.zip" "$work/feed/$1.zip"
  cat > "$work/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Tern</title><item>
<title>$1</title><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>0.1.$1</sparkle:shortVersionString>
<enclosure url="http://localhost:8099/$1.zip" $attrs type="application/octet-stream" /></item></channel></rss>
EOF
  mv "$work/appcast.xml" "$work/feed/appcast.xml"
}

number() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$1/Contents/Info.plist" 2>/dev/null || true; }
pid() { pgrep -f "^$app/Contents/MacOS/Tern" || true; }
staged() { local found; found=$(find "$staging" -name Tern.app -maxdepth 4 -prune 2>/dev/null | head -1); [ -z "$found" ] || number "$found"; }
item() { osascript -e "tell application \"System Events\" to tell process \"Tern\" to $1 menu item \"$2\" of menu 1 of menu bar item 2 of menu bar 1" 2>/dev/null; }
offered() { [ "$(item exists 'Relaunch to Update')" = true ]; }
ready() { [ "$(staged)" = "$1" ] && offered; }
running() { [ "$(number "$app")" = "$1" ] && [ -n "$(pid)" ] && [ "$(pid)" != "$before" ]; }
until_() { # until_ <seconds> <what it's waiting for> <command…>
  local seconds=$1 what=$2; shift 2
  for _ in $(seq 1 $((seconds * 2))); do "$@" && { echo "  ok: $what"; return; }; sleep 0.5; done
  fail "$what"
}
fail() {
  echo "FAILED: $1. Installed $(number "$app"), staged '$(staged)', running '$(pid)'."
  screencapture -x "$here/update-failed.png" || true
  osascript -e 'tell application "System Events" to tell process "Tern" to get name of every menu item of menu 1 of menu bar item 2 of menu bar 1' || true
  tail -20 "$work/server.log"
  log show --last 3m --style compact --predicate 'process == "Tern" OR process == "Autoupdate" OR process == "Updater"' | grep -iE "sparkle|update|error" | grep -v appintents | cut -c1-300 | tail -30
  echo "--- how Tern ended"
  log show --last 3m --style compact --predicate 'process IN {"runningboardd","launchd","loginwindow","launchservicesd","ReportCrash","CoreServicesUIAgent"} AND eventMessage CONTAINS "dev.tern.mail.mac"' | grep -iE "exit|terminat|quit|kill|crash|signal" | cut -c1-400 | tail -20
  local report; report=$(ls -t ~/Library/Logs/DiagnosticReports/Tern*.ips 2>/dev/null | head -1)
  [ -z "$report" ] || { echo "--- $report"; python3 "$here/.github/crash-summary.py" "$report"; }
  exit 1
}
click() { before=$(pid); item click 'Relaunch to Update' >/dev/null; }
# After one relaunch, the build that's open is $1, and no other was opened on the way.
lands_on() {
  local last=$before now
  for _ in $(seq 1 120); do
    now=$(pid)
    if [ -n "$now" ] && [ "$now" != "$before" ]; then
      [ "$(number "$app")" = "$1" ] || fail "one relaunch lands on build $1"
      echo "  ok: one relaunch lands on build $1"; return
    fi
    sleep 0.5
  done
  fail "Tern reopens"
}
stop() { [ -z "$(pid)" ] || kill $(pid); while [ -n "$(pid)" ]; do sleep 0.2; done; sleep 3; }
start() { # start <seconds between checks>: build 1 is open and build 2 is ready
  stop
  rm -rf "$app" "$work"/feed/* "$HOME/Library/Caches/$id"; ditto "$work/1/Tern.app" "$app"
  defaults delete "$id" >/dev/null 2>&1 || true
  defaults write "$id" checkForUpdatesEvery -float "$1"
  publish 2; open "$app"
  until_ 90 "build 2 downloads and is offered" ready 2
}

nothing_newer() { start 3600; click; lands_on 2; }

just_before_the_click() { start 3600; publish 3; click; lands_on 3; }

while_one_waits() {
  start 10; before=$(pid); publish 3
  for _ in $(seq 1 80); do offered || fail "the button stays while the newer one downloads"; [ "$(staged)" = 3 ] && break; sleep 0.5; done
  until_ 10 "build 3 takes its place" ready 3
  [ "$(pid)" = "$before" ] || fail "Tern stays open meanwhile"
  osascript -e 'tell application "Tern" to quit'
  until_ 30 "quitting installs build 3" installed 3
}
installed() { [ "$(number "$app")" = "$1" ]; }

download_fails() {
  start 10; before=$(pid); publish 3 "no download"
  until_ 60 "nothing is offered once that failed" gone
  [ "$(number "$app")" = 1 ] && [ "$(pid)" = "$before" ] || fail "Tern stays open as it was"
  publish 3
  until_ 60 "build 3 arrives later" ready 3
  click; lands_on 3
}
gone() { ! offered; }

no_connection() { start 3600; kill "$server"; click; lands_on 2; }

failed=0
try() { echo "$2"; ("$1") || failed=1; }
serve
cat > "$work/watch.swift" <<'EOF'
import AppKit
var last = ""
let clock = DateFormatter(); clock.dateFormat = "HH:mm:ss.SSS"
setvbuf(stdout, nil, _IOLBF, 0)
Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
    let now = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.tern.mail.mac").map { "\($0.processIdentifier) \($0.bundleURL?.path ?? "no path") done=\($0.isTerminated)" }.joined(separator: " | ")
    if now != last { last = now; print(clock.string(from: Date()), now.isEmpty ? "none" : now) }
}
RunLoop.main.run()
EOF
swiftc "$work/watch.swift" -o "$work/watch"
"$work/watch" > "$work/watch.log" & watcher=$!
for n in $(seq 1 9); do try while_one_waits "round $n, quit"; try download_fails "round $n"; done
kill $watcher
tail -150 "$work/watch.log"
kill $server
stop
exit "$failed"
