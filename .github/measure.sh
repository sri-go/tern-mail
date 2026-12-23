# measure.sh <name> <tree>: runs one tree's app against its own Worker and prints what it used.
set -u
NAME=$1; TREE=$2; OUT=$PWD/out/$NAME; mkdir -p "$OUT"
APP=$TREE/ios/build/Debug/Tern.app/Contents/MacOS/Tern
defaults delete dev.tern.mail >/dev/null 2>&1; rm -rf ~/Library/Application\ Support/dev.tern.mail* ~/Library/Containers/dev.tern.mail*
cd "$TREE"
npx wrangler dev --port 8787 > "$OUT/worker.log" 2>&1 & 
for i in $(seq 1 40); do curl -sf http://localhost:8787/auth/info >/dev/null && break; sleep 1; done
source "$OLDPWD/.github/demo-token.sh"
curl -s -X PUT http://localhost:8787/api/splits -H "authorization: Bearer $TOKEN" -H 'x-tern: 1' -H 'content-type: application/json' -d '{"splits":[{"name":"Stars","labels":["STARRED"]}]}' | cut -c1-200; echo
requests() { grep -cE "(GET|POST|PUT) /" "$OUT/worker.log"; }
web() { pgrep -f com.apple.WebKit.WebContent | tr '\n' ' '; }
use() { # cpu seconds of the app and of WebKit's page processes, memory in MB, page processes, requests so far
  local cpu=$(ps -o time= -p $PID | awk -F: '{print $1*60+$2}') w=$(web)
  local wcpu=0; [ -n "$w" ] && wcpu=$(ps -o time= -p $(echo $w | tr ' ' ',') | awk -F: '{s+=$1*60+$2} END{print s}')
  local mem=$(footprint -p $PID 2>/dev/null | grep -m1 -oE "Footprint: [0-9.]+ [KMG]B"); local rss=$(ps -o rss= -p $PID | awk '{print int($1/1024)}')
  local wrss=0; [ -n "$w" ] && wrss=$(ps -o rss= -p $(echo $w | tr ' ' ',') | awk '{s+=$1} END{print int(s/1024)}')
  echo "RESULT $NAME | $1 | app cpu ${cpu}s | page cpu ${wcpu}s | app $mem rss ${rss}MB | page processes $(echo $w | wc -w | tr -d ' ') rss ${wrss}MB | requests $(requests)"
}
quit() { touch "$OUT/quit"; for i in $(seq 1 20); do kill -0 $PID 2>/dev/null || break; sleep 0.5; done; kill $PID 2>/dev/null; rm -f "$OUT/quit"; }
start() { "$APP" -serverURL http://localhost:8787 -debugToken "$TOKEN" -measureTo "$OUT" "$@" > "$OUT/app.log" 2>&1 & PID=$!; }
until_file() { for i in $(seq 1 $2); do [ -f "$OUT/$1" ] && return; sleep 0.5; done; echo "no $1"; }

start; sleep 30; use "first launch, copying the mail, 30 s"; quit; sleep 2; head -c 400 "$OUT"/state*; tail -5 "$OUT/app.log"; rm -f "$OUT"/state*; curl -s -o /dev/null -w "changes %{http_code}\n" http://localhost:8787/api/changes -H "authorization: Bearer $TOKEN" -H "x-tern: 1"; echo "token ${#TOKEN}"
start; sleep 10; use "second launch, 10 s"; quit; sleep 2; head -c 400 "$OUT"/state*; tail -5 "$OUT/app.log"; rm -f "$OUT"/state*; curl -s -o /dev/null -w "changes %{http_code}\n" http://localhost:8787/api/changes -H "authorization: Bearer $TOKEN" -H "x-tern: 1"; echo "token ${#TOKEN}"
start -measureSteps YES; until_file ready 60; use "before opening emails"; head -c 400 "$OUT"/state*; tail -5 "$OUT/app.log"
until_file shown 150; sleep 1; screencapture -x "$OUT/shown.png"
until_file opened 150; use "after opening 60 emails twice"; echo "RESULT $NAME | open to painted | $(cat "$OUT/opened")"; screencapture -x "$OUT/opened.png"
sleep 40; use "then 40 s idle"; quit
pkill -f "wrangler dev"; pkill workerd; sleep 1
for s in shown opened; do sips -s format jpeg -s formatOptions 50 -Z 1100 "$OUT/$s.png" --out "$OUT/$s.jpg" >/dev/null; echo "SHOT-BEGIN $NAME-$s"; base64 -i "$OUT/$s.jpg" | tr -d '\n'; echo; echo SHOT-END; done
grep -oE "(GET|POST|PUT) /[^ ?]*" "$OUT/worker.log" | sed -E 's#/threads/.*#/threads/:id#' | sort | uniq -c | sort -rn | head -14
true
