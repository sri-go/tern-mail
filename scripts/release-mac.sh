#!/bin/sh
# Publishes a Tern for Mac update: builds and signs the app, zips it, signs the zip for Sparkle,
# and uploads both with a one-item appcast to a GitHub release marked latest. Installed copies
# read https://github.com/<repo>/releases/latest/download/appcast.xml and update themselves.
#
# Runs on merges to main (.github/workflows/mac-release.yml), or by hand with `npm run release` on a
# Mac whose keychain has the release certificate.
# The Sparkle private key comes from SPARKLE_PRIVATE_KEY (CI) or the login keychain (your Mac).
set -eu
cd "$(dirname "$0")/.."

app=$(sh scripts/build-mac.sh)

# Everyone can download a release, and its signature holds the certificate it was signed with. An
# Apple Development certificate has your name and email in it.
if [ "$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p')" != "Tern for Mac" ]; then
  echo "Not published: releases must be signed with the Tern for Mac certificate. See README, Updates." >&2
  exit 1
fi
plist="$app/Contents/Info.plist"
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist")
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
repo=${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}
tag="mac-$build"

if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  echo "Release $tag already exists; nothing to publish." >&2
  exit 0
fi

out=ios/DerivedData/release
rm -rf "$out" && mkdir -p "$out"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/Tern.zip"

sign=ios/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  attrs=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$sign" --ed-key-file - "$out/Tern.zip")
else
  attrs=$("$sign" --account tern-mail "$out/Tern.zip")
fi

cat > "$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tern for Mac</title>
    <item>
      <title>Version $version</title>
      <link>https://github.com/$repo/releases/tag/$tag</link>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <enclosure url="https://github.com/$repo/releases/download/$tag/Tern.zip" $attrs type="application/octet-stream" />
    </item>
  </channel>
</rss>
EOF

gh release create "$tag" "$out/Tern.zip" "$out/appcast.xml" --repo "$repo" --latest --target "$(git rev-parse HEAD)" \
  --title "Tern for Mac $version" \
  --notes "Built from $(git rev-parse --short HEAD). Installed copies download it within about 15 minutes, or use Tern → Check for Updates…"
echo "Published $tag."
