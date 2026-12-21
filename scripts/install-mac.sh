#!/bin/sh
# Builds the Mac app, replaces /Applications/Tern.app with it and opens it.
# Your sign-in and settings live outside the app, so they carry over.
set -eu
cd "$(dirname "$0")/.."

app=$(sh scripts/build-mac.sh)

# Quit the running copy and wait for it to exit, so the swap never replaces an open app.
if pgrep -xq Tern; then
  osascript -e 'tell application id "dev.tern.mail.mac" to quit'
  i=0
  while pgrep -xq Tern; do
    i=$((i + 1))
    [ "$i" -gt 50 ] && { echo "Tern didn't quit; close it and try again." >&2; exit 1; }
    sleep 0.2
  done
fi

rm -rf /Applications/Tern.app
cp -R "$app" /Applications/
open /Applications/Tern.app
echo "Installed and opened /Applications/Tern.app."
