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
button() { osascript -e 'tell application "System Events" to tell process "Tern"' -e 'set out to ""' -e 'repeat with b in (entire contents of toolbar 1 of window 1)' -e 'try' -e 'set out to out & (role of b) & "|" & (description of b) & "|" & (help of b) & linefeed' -e "if (help of b) contains \"$1\" then" -e 'set {x, y} to position of b' -e 'set {w, h} to size of b' -e 'return "AT " & (round (x + w / 2)) & " " & (round (y + h / 2))' -e 'end if' -e 'end try' -e 'end repeat' -e 'return out' -e 'end tell' > at.txt 2>&1; cat at.txt; if grep -q ^AT at.txt; then ./pointer $(sed 's/AT //' at.txt); fi; sleep 1; }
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
./pointer 700 330; sleep 1; focus; snap 04-stack; button "Mark done"; focus; snap 05-done
mark "click in the conversation, j then k, then r and type: expect no archive"
./pointer 700 400; sleep 1; focus; key 'keystroke "j"'; snap 06-j; key 'keystroke "k"'; ./pointer 700 400; sleep 1; key 'keystroke "r"'; sleep 1; key 'keystroke "see me"'; focus; snap 07-reply; key 'key code 53'; focus
mark "copy still works: select a word in HTML mail and copy"
./pointer 700 400 2; sleep 1; echo none | pbcopy; key 'keystroke "a" using command down'; key 'keystroke "c" using command down'; pbpaste | head -5; echo; snap 08-copy
mark "plain-text dinner: click its text, E: expect archive demo-dinner"
./pointer 200 235; sleep 1; snap 09-top; ./pointer 470 268; sleep 1; focus; snap 10-plain; key 'keystroke "e"'; focus; snap 11-e
mark "C after a click in an email: expect the composer, then type cc in it"
./pointer 200 235; sleep 1; ./pointer 700 300; sleep 1; focus; key 'keystroke "c"'; sleep 1; focus; key 'keystroke "cc"'; snap 12-c-email
mark "C from the list, Review, and the calendar after clicking its side"
./pointer 200 310; sleep 1; key 'keystroke "c"'; sleep 1; focus; snap 13-c-list
./pointer 200 310; sleep 1; key 'keystroke "1" using command down'; ./pointer 200 180; sleep 1; focus; key 'keystroke "c"'; sleep 1; focus; snap 14-c-review
key 'keystroke "7" using command down'; sleep 1; ./pointer 200 600; focus; key 'keystroke "c"'; sleep 1; focus; snap 15-c-calendar
key 'keystroke "2" using command down'; sleep 1; ./pointer 200 310; sleep 1
mark "typing e in search: expect no archive"
key 'keystroke "f" using command down'; focus; key 'keystroke "eee"'; snap 16-search
pkill -x Tern || true; kill $WP; sleep 2
echo "######## $N"; grep -E "^==|focus|POST.*(act|undo)|/actions" worker-$N.log
