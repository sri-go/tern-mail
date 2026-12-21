#!/bin/sh
# Builds Tern for Mac (Release, Apple silicon and Intel) and prints the app's path.
#
# The build number is the number of commits on HEAD, so each merge to main counts up and
# Sparkle sees it as newer. If an Apple Development certificate is in the keychain, everything
# in the bundle is signed with it: Sparkle only installs an update signed like the running app,
# and the Keychain keeps trusting Tern across updates.
set -eu
cd "$(dirname "$0")/.."

# xcodebuild needs full Xcode, not just the Command Line Tools.
if ! xcodebuild -version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

build=${BUILD_NUMBER:-$(git rev-list --count HEAD)}
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')
if [ -n "$identity" ]; then
  team=$(security find-certificate -a -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/ { print $2; exit }')
  set -- CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team"
else
  echo "No Apple Development certificate found: building ad-hoc signed. macOS will ask for your keychain password after each install, and Sparkle updates won't install." >&2
  set -- CODE_SIGN_IDENTITY=-
fi

mkdir -p ios/DerivedData
echo "Building Tern for Mac 0.1.${build}…" >&2
xcodebuild -project ios/Tern.xcodeproj -scheme TernMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath ios/DerivedData \
  CURRENT_PROJECT_VERSION="$build" MARKETING_VERSION="0.1.$build" "$@" build >ios/DerivedData/build.log 2>&1 \
  || { grep -E "error:" ios/DerivedData/build.log | sort -u >&2; echo "The build failed; the full log is ios/DerivedData/build.log." >&2; exit 1; }
echo ios/DerivedData/Build/Products/Release/Tern.app
