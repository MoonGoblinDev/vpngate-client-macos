#!/bin/sh
# Builds "build/VPN Gate Client.app" (universal: arm64 + x86_64) with Sparkle embedded.
#
#   SIGN_IDENTITY   codesign identity. Default "-" (ad-hoc, fine for local use).
#                   Release builds use a "Developer ID Application" identity, which also
#                   enables the hardened runtime and a secure timestamp (needed to notarize).
set -eu
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
IDENTITY="${SIGN_IDENTITY:--}"
REPO="MoonGoblinDev/vpngate-client-macos"
APP="build/VPN Gate Client.app"

swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/VPNGateClient" "$APP/Contents/MacOS/VPNGateClient"
# Drop rpaths into this machine's toolchain; only the embedded Sparkle needs one.
for rpath in $(otool -l "$APP/Contents/MacOS/VPNGateClient" | awk '/LC_RPATH/ { getline; getline; print $2 }' | sort -u); do
  case "$rpath" in
    /usr/lib/swift|@executable_path/../Frameworks) ;;
    *) install_name_tool -delete_rpath "$rpath" "$APP/Contents/MacOS/VPNGateClient" 2>/dev/null || true ;;
  esac
done
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>VPN Gate Client</string>
  <key>CFBundleDisplayName</key><string>VPN Gate Client</string>
  <key>CFBundleIdentifier</key><string>io.github.moongoblindev.vpngate-client</string>
  <key>CFBundleExecutable</key><string>VPNGateClient</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 MoonGoblin. MIT License.</string>
  <key>SUFeedURL</key><string>https://github.com/${REPO}/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>Ogzm9SeX+zzLe/+lDeha67P4lWa7Z9dwQYHv95xmcdk=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict>
</plist>
PLIST

if [ "$IDENTITY" = "-" ]; then
  set -- --force --sign -
else
  set -- --force --sign "$IDENTITY" --options runtime --timestamp
fi

# Sign inside-out, as Sparkle's documentation describes for apps not built by Xcode.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
codesign "$@" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
codesign "$@" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
codesign "$@" "$SPARKLE/Versions/B/Autoupdate"
codesign "$@" "$SPARKLE/Versions/B/Updater.app"
codesign "$@" "$SPARKLE"
codesign "$@" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP ($VERSION, signed with: $IDENTITY)"
