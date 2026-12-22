#!/bin/sh
# Builds Tern for Mac (Release, Apple silicon and Intel) and prints the app's path.
#
# The build number is the number of commits on HEAD, so each merge to main counts up and
# Sparkle sees it as newer. Releases are signed with the "Tern for Mac" certificate, which names nobody
# (scripts/make-mac-cert.sh), and carry ios/MacKeychain/tern-keychain, which keeps the sign-in readable
# across updates. Without that certificate, a copy for this Mac is signed with your Apple Development
# certificate, which holds your name and email, so release-mac.sh refuses to publish that one.
set -eu
cd "$(dirname "$0")/.."

# xcodebuild needs full Xcode, not just the Command Line Tools.
if ! xcodebuild -version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

build=${BUILD_NUMBER:-$(git rev-list --count HEAD)}
# No -v here: the certificate isn't one macOS trusts, and doesn't need to be.
own=$(security find-identity -p codesigning | awk '/"Tern for Mac"/ { print $2; exit }')
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')
if [ -n "$own" ]; then
  set -- CODE_SIGN_IDENTITY=- # signed below instead
elif [ -n "$identity" ]; then
  team=$(security find-certificate -a -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/ { print $2; exit }')
  set -- CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team"
else
  echo "No signing certificate found: building ad-hoc signed. macOS will ask for your keychain password after each install." >&2
  set -- CODE_SIGN_IDENTITY=-
fi

mkdir -p ios/DerivedData
echo "Building Tern for Mac 0.1.${build}…" >&2
xcodebuild -project ios/Tern.xcodeproj -scheme TernMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath ios/DerivedData \
  CURRENT_PROJECT_VERSION="$build" MARKETING_VERSION="0.1.$build" "$@" build >ios/DerivedData/build.log 2>&1 \
  || { grep -E "error:" ios/DerivedData/build.log | sort -u >&2; echo "The build failed; the full log is ios/DerivedData/build.log." >&2; exit 1; }
app=ios/DerivedData/Build/Products/Release/Tern.app
[ -z "$own" ] || sh scripts/sign-mac.sh "$app" "$own"
echo "$app"
