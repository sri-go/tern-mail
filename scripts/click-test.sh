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
for from in list html; do
  row=223; at="520 262"; if [ $from = plain ]; then row=139; at="479 233"; fi
  pick() { ./pointer 200 $row; sleep 0.8; if [ $from != list ]; then ./pointer $at; sleep 0.5; fi; }
  echo "######## from $from"; pick; focus; db >/dev/null
  key 'keystroke "h"'; echo "-- h"; sheets; snap $from-h; esc; sleep 1; echo "-- esc"; sheets; db
  for k in r; do pick; key "keystroke \"$k\""; sleep 1; echo "-- $k"; focus; snap $from-$k; esc; done
  pick; key 'key code 36'; sleep 1; echo "-- return"; focus; snap $from-return; esc
  pick; key 'keystroke "h"'; key 'key code 36'; echo "-- h, return: expect a snooze, then Z"; db; key 'keystroke "z"'; undone; sleep 1
done
mark "two selected: H then Esc (no snooze), H then Return (2 snoozes), Z"
pick; key 'keystroke "x"'; key 'keystroke "J"'; key 'keystroke "h"'; key 'key code 53'; sheets; db; key 'keystroke "h"'; key 'key code 36'; db; snap two-snoozed; focus; key 'keystroke "z"'; undone
pkill -x Tern || true; kill $WP; sleep 1
