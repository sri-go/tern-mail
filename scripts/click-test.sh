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
DB() { ls .wrangler/state/v3/d1/miniflare-D1DatabaseObject/*.sqlite | grep -v metadata | head -1; }
LAST=0
db() { sleep 0.7; sqlite3 -readonly "$(DB)" "select '   db: '||id||' '||kind||' '||coalesce(thread_id,'')||' '||(undone_at is not null) from actions where id>$LAST order by id desc limit 6"; LAST=$(sqlite3 -readonly "$(DB)" "select coalesce(max(id),0) from actions"); }
undone() { sleep 1; sqlite3 -readonly "$(DB)" "select '   undone: '||kind||' '||thread_id from actions where undone_at is not null order by undone_at desc limit 1"; }
sheets() { osascript -e 'tell application "System Events" to tell process "Tern" to get "   sheets: " & (count of sheets of window 1) & " title: " & (name of window 1)' 2>&1; }
start() {
  pkill -x Tern || true; sleep 1
  security delete-generic-password -s dev.tern.mail >/dev/null 2>&1 || true
  open -n "$APP" --args -serverURL http://localhost:8787 -demoSignIn YES -SUEnableAutomaticChecks NO "$@"
  sleep 14
  osascript -e 'tell application "System Events" to tell process "Tern"' -e 'set frontmost to true' -e 'set position of window 1 to {0, 30}' -e 'set size of window 1 to {1200, 700}' -e 'end tell' >/dev/null || true
  sleep 1
}
esc() { key 'key code 53'; }
start
row=223
val() { osascript -e 'tell application "System Events" to tell process "Tern" to get value of (value of attribute "AXFocusedUIElement")' 2>&1 | cut -c1-120 | sed "s/^/   value: /"; }
slash() { key 'keystroke "/"'; }
echo "######## 1 from the list"
./pointer 200 $row; sleep 0.8; focus; db >/dev/null; slash; focus; val
key 'keystroke "lisbon"'; val; db; snap 1-list
echo "-- a / inside the search field is typed"
slash; val
key 'key code 51'; key 'key code 36'; sleep 3; snap 2-results
esc; esc; focus
echo "######## 2 after a click in the email"
./pointer 200 $row; sleep 0.8; ./pointer 520 262; sleep 0.5; focus; slash; focus; key 'keystroke "sue"'; val; db; snap 3-email
esc; esc; focus; key 'keystroke "j"'; snap 4-j; db
echo "######## 3 Review and calendar"
key 'keystroke "1" using command down'; sleep 1; slash; focus; key 'keystroke "rev"'; val; snap 5-review; esc; esc
key 'keystroke "7" using command down'; sleep 2; slash; focus; key 'keystroke "cal"'; val; snap 6-calendar; esc; esc
echo "######## 4 writing: / is typed"
key 'keystroke "2" using command down'; sleep 1; ./pointer 200 $row; key 'keystroke "c"'; sleep 1; focus; key 'keystroke "a/b"'; val; snap 7-to-field
key 'keystroke tab'; key 'keystroke tab'; focus; key 'keystroke "c/d"'; val; snap 8-writing
db
pkill -x Tern || true; kill $WP; sleep 1
