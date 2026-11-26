#!/bin/sh
# Builds, signs, notarizes and publishes a GitHub release with a Sparkle appcast.
#
#   NOTARY_PROFILE=<profile> ./scripts/release.sh [release-notes.md]
#
# Needs:
#   - a "Developer ID Application" signing identity in the keychain (or SIGN_IDENTITY)
#   - a notarytool keychain profile:  xcrun notarytool store-credentials <profile> ...
#   - the Sparkle EdDSA key in the keychain (account "vpngate-client"; see generate_keys)
#   - gh, logged in with push access to the repository
# The version comes from the VERSION file and is tagged v<version>.
set -eu
cd "$(dirname "$0")/.."

REPO="MoonGoblinDev/vpngate-client-macos"
SPARKLE_ACCOUNT="vpngate-client"
VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v$VERSION"
NOTES="${1:-}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ { print $2; exit }')}"
[ -n "$SIGN_IDENTITY" ] || { echo "No Developer ID Application identity found." >&2; exit 1; }
export SIGN_IDENTITY

[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first." >&2; exit 1; }
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "Release $TAG already exists; bump VERSION." >&2; exit 1
fi

APP="build/VPN Gate Client.app"
DIST="build/dist"
NAME="VPN-Gate-Client-$VERSION"
DMG="$DIST/$NAME.dmg"
ZIP="$DIST/$NAME.zip"
rm -rf "$DIST"
mkdir -p "$DIST"

echo "==> Building and signing ($SIGN_IDENTITY)"
./scripts/build-app.sh

echo "==> Creating disk image"
STAGE="$(mktemp -d)"
ditto "$APP" "$STAGE/VPN Gate Client.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "VPN Gate Client" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"

echo "==> Notarizing (this takes a few minutes)"
OUT="$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)"
echo "$OUT"
echo "$OUT" | grep -q "status: Accepted" || { echo "Notarization failed." >&2; exit 1; }
xcrun stapler staple "$DMG"
# The disk image's ticket also covers the app inside it.
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"

echo "==> Packaging the update archive"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIGNATURE="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account "$SPARKLE_ACCOUNT" "$ZIP")"

NOTES_TEXT="VPN Gate Client $VERSION"
[ -n "$NOTES" ] && NOTES_TEXT="$(cat "$NOTES")"

cat > "$DIST/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>VPN Gate Client</title>
    <link>https://github.com/$REPO</link>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/$TAG</sparkle:fullReleaseNotesLink>
      <description sparkle:format="plain-text"><![CDATA[$NOTES_TEXT]]></description>
      <enclosure url="https://github.com/$REPO/releases/download/$TAG/$NAME.zip" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML

echo "==> Publishing $TAG"
git tag -a "$TAG" -m "VPN Gate Client $VERSION"
git push origin "$TAG"
if [ -n "$NOTES" ]; then
  gh release create "$TAG" --repo "$REPO" --title "VPN Gate Client $VERSION" --notes-file "$NOTES" "$DMG" "$ZIP" "$DIST/appcast.xml"
else
  gh release create "$TAG" --repo "$REPO" --title "VPN Gate Client $VERSION" --generate-notes "$DMG" "$ZIP" "$DIST/appcast.xml"
fi
echo "Released $TAG"
