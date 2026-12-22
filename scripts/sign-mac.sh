#!/bin/sh
# Signs a built Tern.app, from the inside out: sign-mac.sh <path to Tern.app> <identity's hash>
#
# xcodebuild only signs with certificates macOS trusts, and the release certificate is one Tern
# makes for itself (scripts/make-mac-cert.sh), so the app is signed here after it's built.
#
# It also puts in the program that keeps the sign-in (ios/MacKeychain), exactly as it is in the
# repository. Signing that again would make it a new build, which macOS keeps out of the keychain.
set -eu
app=$1
identity=$2
sign() { codesign --force --timestamp=none --sign "$identity" "$@" 2>/dev/null || { echo "Couldn't sign $(basename "$app")." >&2; exit 1; }; }

mkdir -p "$app/Contents/Helpers"
cp "$(dirname "$0")/../ios/MacKeychain/tern-keychain" "$app/Contents/Helpers/"

sparkle="$app/Contents/Frameworks/Sparkle.framework"
for part in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
  sign --preserve-metadata=identifier,entitlements,flags "$sparkle/Versions/B/$part"
done
sign "$sparkle"
sign "$app"
codesign --verify --deep --strict "$app"
