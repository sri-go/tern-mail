#!/bin/sh
# Builds the Mac app (Release), replaces /Applications/Tern.app with it and opens it.
# Your sign-in and settings live outside the app, so they carry over.
set -eu
cd "$(dirname "$0")/.."

# xcodebuild needs full Xcode, not just the Command Line Tools.
if ! xcodebuild -version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

derived=ios/DerivedData
echo "Building Tern for Mac…"
xcodebuild -project ios/Tern.xcodeproj -scheme TernMac -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" CODE_SIGN_IDENTITY=- -quiet build
app="$derived/Build/Products/Release/Tern.app"

# The Keychain trusts an app by its signature. Ad-hoc signatures change with every build, so
# macOS asks for your password each time. Your Apple Development certificate (free with an
# Apple ID in Xcode) stays the same across builds, so after one "Always Allow" it stops asking.
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')
if [ -n "$identity" ]; then
  codesign --force --sign "$identity" --timestamp=none "$app"
else
  echo "No Apple Development certificate found; the app stays ad-hoc signed and macOS will ask for your keychain password after each build." >&2
fi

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
