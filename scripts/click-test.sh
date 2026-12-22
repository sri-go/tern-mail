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
mark "stack: Done button, expect 2 archives, then Z"
./pointer 200 474; sleep 1; ./pointer 520 262; db >/dev/null; focus; snap stack; ./pointer 473 58; db; snap stack-done
key 'keystroke "z"'; undone
if [ "$N" = old ]; then
  mark "Z in Review after Done"
  ./pointer 200 223; sleep 1; key 'keystroke "e"'; key 'keystroke "1" using command down'; key 'keystroke "z"'; undone; snap review-z
else
  mark "stack: Star button (expect 2), then S (expect 2), Return opens it, Esc folds it"
  ./pointer 200 474; sleep 1; ./pointer 507 58; db; ./pointer 520 262; key 'keystroke "s"'; db
  ./pointer 520 262; key 'key code 36'; snap stack-open; ./pointer 520 262; esc; snap stack-folded
  for from in list html plain; do
    row=223; at="520 262"; if [ $from = plain ]; then row=139; at="479 233"; fi
    pick() { ./pointer 200 $row; sleep 0.8; if [ $from != list ]; then ./pointer $at; sleep 0.5; fi; }
    echo "######## from $from"; pick; focus; snap $from-start; db >/dev/null
    for k in s s u u; do pick; key "keystroke \"$k\""; echo "-- $k"; db; done
    pick; key 'keystroke "h"'; echo "-- h"; sheets; esc
    for k in r a; do pick; key "keystroke \"$k\""; echo "-- $k"; focus; snap $from-$k; esc; done
    pick; key 'key code 36'; echo "-- return"; focus; esc
    pick; key 'keystroke "f"'; sleep 1; echo "-- f"; focus; snap $from-f; esc
    pick; key 'keystroke "x"'; echo "-- x"; focus; snap $from-x; esc
    pick; key 'keystroke "J"'; echo "-- J"; snap $from-shift-j; key 'keystroke "K"'; esc
    pick; key 'keystroke "j"'; snap $from-j; pick; key 'key code 125'; snap $from-down
    ./pointer $at; key 'keystroke "k"'; snap $from-k; pick; key 'keystroke "j"'; ./pointer $at; key 'key code 126'; snap $from-up
    db >/dev/null; pick; key 'keystroke "e"'; echo "-- e"; db; key 'keystroke "z"'; echo "-- z"; undone
  done
  from=html; row=223; at="520 262"
  echo "######## modifiers, from inside an email"
  for k in 1 2 3 4 5 6 7; do key 'keystroke "2" using command down'; pick; key "keystroke \"$k\" using command down"; echo "-- cmd $k"; sheets; done
  key 'keystroke "2" using command down'
  pick; key 'keystroke "k" using command down'; focus; key 'keystroke "go to"'; snap cmd-k; esc; echo "-- after cmd k"; focus
  pick; key 'keystroke "b" using command down'; snap cmd-b; key 'keystroke "b" using command down'
  pick; key 'keystroke "n" using command down'; echo "-- cmd n"; focus; esc
  pick; key 'keystroke "n" using {command down, shift down}'; snap cmd-shift-n
  ./pointer 200 223; key 'keystroke "a" using command down'; snap cmd-a; esc; esc
  mark "Z in Review after Done, C in the reply box types"
  db >/dev/null; pick; key 'keystroke "e"'; db; key 'keystroke "1" using command down'; key 'keystroke "z"'; undone; snap review-z
  key 'keystroke "2" using command down'; pick; key 'keystroke "r"'; sleep 1; key 'keystroke "cezt"'; snap reply-types; db
  mark "calendar, after a click in the event's details"
  start -startTab calendar
  snap cal-0; ./pointer 60 619; focus; key 'key code 124'; snap cal-right; ./pointer 60 619; key 'keystroke "t"'; snap cal-t
fi
pkill -x Tern || true; kill $WP; sleep 1
