# Signs in to the demo server the way the apps do, and leaves the session in TOKEN. Source it.
VERIFIER=$(openssl rand -hex 32)
CHALLENGE=$(printf %s "$VERIFIER" | openssl dgst -sha256 -binary | base64 | tr '+/' '-_' | tr -d '=\n')
CODE=$(curl -s -o /dev/null -w '%{redirect_url}' "http://localhost:8787/auth/login?app=$CHALLENGE" | sed 's/.*[?&]code=//; s/&.*//')
TOKEN=$(curl -s -X POST http://localhost:8787/auth/app-token -H 'content-type: application/json' -H 'x-tern: 1' \
  -d "{\"code\":\"$CODE\",\"verifier\":\"$VERIFIER\"}" | sed 's/.*"token":"\([^"]*\)".*/\1/')
[ -n "$TOKEN" ] || echo "Couldn't sign in to the demo server"
