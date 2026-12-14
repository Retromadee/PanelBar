#!/bin/bash
# Builds a universal (Apple Silicon + Intel) PanelBar.app and a DMG into ./build
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-$(cat VERSION)}"
APP="build/PanelBar.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos13.0" Sources/PanelBar/main.swift -o "build/PanelBar-$arch"
done
lipo -create build/PanelBar-arm64 build/PanelBar-x86_64 -output "$APP/Contents/MacOS/PanelBar"
rm build/PanelBar-arm64 build/PanelBar-x86_64

sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
swift scripts/make-icon.swift build >/dev/null
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset

# No Apple Developer ID, so Gatekeeper asks once on first open. Sign with the local certificate from
# snap-assist/scripts/setup-signing.sh when it's on this Mac: the signature then stays the same across
# versions, so permissions survive updates. Otherwise ad-hoc.
KEYCHAIN="$HOME/Library/Application Support/SnapAssist/Signing/SnapAssist.keychain-db"
SIGN="-"
if [ -f "$KEYCHAIN" ]; then
  security unlock-keychain -p snapassist "$KEYCHAIN" >/dev/null 2>&1 || true
  HASH="$(security find-identity -p codesigning "$KEYCHAIN" | awk '/"Snap Assist Local Signing"/ { print $2; exit }')"
  [ -n "$HASH" ] && SIGN="$HASH"
fi
codesign --force --sign "$SIGN" --identifier io.github.retromadee.panelbar "$APP"
[ "$SIGN" = "-" ] && echo "Signed ad-hoc" || echo "Signed with the local certificate"

# DMG: app + shortcut to /Applications
STAGE=build/dmg && mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "PanelBar" -srcfolder "$STAGE" -ov -format UDZO \
  "build/PanelBar-$VERSION.dmg" >/dev/null
rm -rf "$STAGE"
shasum -a 256 "build/PanelBar-$VERSION.dmg"
