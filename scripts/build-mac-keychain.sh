#!/bin/sh
# Rebuilds ios/MacKeychain/tern-keychain: build-mac-keychain.sh <SHA-1 of the release certificate>
#
# The built file is in the repository on purpose, because every release has to carry the very same
# one: macOS lets a program read a keychain item only if that same build saved it. Rebuilding it signs
# everyone out, so do it only if tern-keychain.c changes or the release certificate is replaced.
set -eu
cd "$(dirname "$0")/../ios/MacKeychain"
clang -Os -Wall -Werror -arch arm64 -arch x86_64 -mmacosx-version-min=26.0 -DRELEASE_CERT="\"$1\"" \
  -framework Security -framework CoreFoundation tern-keychain.c -o tern-keychain
codesign --force --sign - --identifier dev.tern.mail.mac.keychain --options runtime --timestamp=none tern-keychain
