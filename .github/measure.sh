# measure.sh <name> <tree> [app arguments]: records one tree's app stepping through emails.
set -u
NAME=$1; TREE=$2; shift 2; OUT=$PWD/out/$NAME; mkdir -p "$OUT"; ROOT=$PWD
defaults delete dev.tern.mail >/dev/null 2>&1; rm -rf ~/Library/Application\ Support/dev.tern.mail* ~/Library/Containers/dev.tern.mail*
cd "$TREE"
npx wrangler dev --port 8787 > "$OUT/worker.log" 2>&1 &
for i in $(seq 1 120); do curl -sf http://localhost:8787/auth/info >/dev/null && break; sleep 1; done
source "$ROOT/.github/demo-token.sh"
ditto "$TREE/ios/build/Debug/Tern.app" "$OUT/Tern.app" # the updater replaces the one it runs from
"$OUT/Tern.app/Contents/MacOS/Tern" -serverURL http://localhost:8787 -debugToken "$TOKEN" -measureTo "$OUT" "$@" > "$OUT/app.log" 2>&1 & PID=$!
for i in $(seq 1 120); do [ -f "$OUT/ready" ] && break; sleep 0.5; done; cat "$OUT/ready"; echo
"$ROOT/out/record" "$OUT" & REC=$!
for i in $(seq 1 300); do [ -f "$OUT/steps" ] && break; sleep 0.5; done
sleep 1; touch "$OUT/stop"; wait $REC; kill $PID 2>/dev/null; pkill -f "wrangler dev"; pkill workerd
"$ROOT/out/frames" "$OUT/rec.mov" "$OUT" "$(cat "$OUT/began")" "$NAME"
for s in new0 new1 new2; do [ -f "$OUT/$s.jpg" ] || continue; echo "SHOT-BEGIN $NAME-$s"; base64 -i "$OUT/$s.jpg" | tr -d '\n'; echo; echo SHOT-END; done
grep "SWITCH height" "$OUT/app.log" | awk '{l[$3]=$4;n[$3]++} END{for(k in l) print "FINAL", l[k], n[k]}' | sort | uniq -c; tail -5 "$OUT/app.log"; true
