#!/bin/bash
# Builds, signs, notarizes and staples build/KryCommander-<version>.dmg (macOS only, no tests).
# One-time setup: xcrun notarytool store-credentials krycommander-notary --apple-id <you> --team-id <TEAMID>
# Override the profile with NOTARY_PROFILE=...; skip notarization with NOTARIZE=0.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(cat VERSION)
NOTARY_PROFILE="${NOTARY_PROFILE:-krycommander-notary}"
APP=build/KryCommander.app
DMG="build/KryCommander-$VERSION.dmg"

./build.sh
ID=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)
[ -n "$ID" ] || { echo "No Developer ID Application identity; cannot make a release DMG" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "KryCommander $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$ID" "$DMG"

if [ "${NOTARIZE:-1}" = 1 ]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG"
fi
shasum -a 256 "$DMG"
