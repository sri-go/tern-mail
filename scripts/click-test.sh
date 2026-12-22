# Temporary: real clicks and keys against one build. usage: click-test.sh name app
N=$1; APP=$2
rm -rf .wrangler; npx wrangler d1 migrations apply tern --local >/dev/null
nohup npx wrangler dev --port 8787 >> worker-$N.log 2>&1 &
WP=$!
for i in $(seq 1 30); do curl -sf http://localhost:8787/auth/info && break; sleep 1; done
mark() { echo "== $1" | tee -a worker-$N.log; }
key() { osascript -e "tell application \"System Events\" to $1" || true; sleep 0.8; }
focus() { osascript -e 'tell application "System Events" to tell process "Tern" to get role of (value of attribute "AXFocusedUIElement")' 2>&1 | sed "s/^/   focus: /" | tee -a worker-$N.log; }
snap() { sleep 1; screencapture -x "shots/$N-$1.png"; }
button() { osascript -e 'tell application "System Events" to tell process "Tern"' -e 'repeat with b in (entire contents of toolbar 1 of window 1)' -e 'try' -e "if role of b is \"AXButton\" and (description of b is \"$1\" or title of b is \"$1\") then" -e 'click b' -e 'return "clicked"' -e 'end if' -e 'end try' -e 'end repeat' -e 'return "no such button"' -e 'end tell' || true; sleep 1; }
security delete-generic-password -s dev.tern.mail >/dev/null 2>&1 || true
open -n "$APP" --args -serverURL http://localhost:8787 -demoSignIn YES -SUEnableAutomaticChecks NO
sleep 14
osascript -e 'tell application "System Events" to tell process "Tern"' -e 'set frontmost to true' -e 'set position of window 1 to {0, 30}' -e 'set size of window 1 to {1200, 700}' -e 'end tell' || true
sleep 1; snap 00-start; focus
mark "j to the HTML invoice, click in it, E: expect archive demo-invoice"
key 'keystroke "j"'; sleep 1; ./pointer 700 330; sleep 1; focus; snap 01-clicked; key 'keystroke "e"'; focus; snap 02-e
mark "down arrow, click in CI, E: expect archive demo-ci"
key 'key code 125'; sleep 1; ./pointer 700 330; sleep 1; focus; key 'keystroke "e"'; focus; snap 03-e
mark "click in the stack, Done button: expect archive demo-newsletter and demo-flight"
./pointer 700 330; sleep 1; focus; snap 04-stack; button Done; focus; snap 05-done
mark "click in the conversation, j then k, then r and type: expect no archive"
./pointer 700 400; sleep 1; focus; key 'keystroke "j"'; snap 06-j; key 'keystroke "k"'; ./pointer 700 400; sleep 1; key 'keystroke "r"'; sleep 1; key 'keystroke "see me"'; focus; snap 07-reply; key 'key code 53'; focus
mark "copy still works: select a word in HTML mail and copy"
./pointer 700 400 2; sleep 1; echo none | pbcopy; key 'keystroke "a" using command down'; key 'keystroke "c" using command down'; pbpaste | head -5; echo; snap 08-copy
mark "k up to the plain-text dinner, click its text, E: expect archive demo-dinner"
./pointer 200 245; sleep 1; snap 09-top; ./pointer 520 300; sleep 1; focus; snap 10-plain; key 'keystroke "e"'; focus; snap 11-e
mark "typing e in search: expect no archive"
key 'keystroke "f" using command down'; focus; key 'keystroke "eee"'; snap 12-search
pkill -x Tern || true; kill $WP; sleep 2
echo "######## $N"; grep -E "^==|focus|POST.*(act|undo)|/actions" worker-$N.log
