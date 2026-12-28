#!/bin/bash
# Builds, signs, notarizes and staples build/KryCommander-<version>.dmg (macOS only, no tests).
# One-time setup (either): an App Store Connect API key in ~/.appstoreconnect/notary.env (ASC_KEY_ID, ASC_ISSUER_ID,
# ASC_KEY_PATH; preferred, survives Keychain resets) or: xcrun notarytool store-credentials krycommander-notary --apple-id <you> --team-id <TEAMID>
# Override the profile with NOTARY_PROFILE=..., the key file with ASC_ENV=...; skip notarization with NOTARIZE=0.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(cat VERSION)

# BUMP_CASK=1 (after the release exists) only points the Homebrew cask (jankryh/homebrew-tap) at the published DMG and
# exits: the hash comes from the downloaded release asset, because a rebuild makes a new DMG with a different hash.
# The cask must declare `auto_updates true` so `brew upgrade` does not fight the in-app updater.
if [ "${BUMP_CASK:-0}" = 1 ]; then
    TAP="${TAP_DIR:-$HOME/Projects/homebrew-tap}"
    SHA256=$(curl -fsSL "https://github.com/jankryh/krycommander/releases/download/v$VERSION/KryCommander-$VERSION.dmg" | shasum -a 256 | cut -d' ' -f1)
    [ "$SHA256" != "$(printf '' | shasum -a 256 | cut -d' ' -f1)" ] || { echo "Release asset v$VERSION not found" >&2; exit 1; }
    git -C "$TAP" pull -q --ff-only
    sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" "$TAP/Casks/krycommander.rb"
    git -C "$TAP" commit -qam "krycommander $VERSION" && git -C "$TAP" push -q && echo "Homebrew cask bumped to $VERSION ($SHA256)"
    exit 0
fi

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
cp LICENSE "$STAGE/LICENSE.txt"   # the MIT notice travels with every copy
rm -f "$DMG"
hdiutil create -volname "KryCommander $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$ID" "$DMG"

if [ "${NOTARIZE:-1}" = 1 ]; then
    # App Store Connect API key (~/.appstoreconnect/notary.env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH) when present,
    # because MDM keeps wiping the Keychain profile; otherwise the Keychain profile.
    ASC_ENV="${ASC_ENV:-$HOME/.appstoreconnect/notary.env}"
    if [ -f "$ASC_ENV" ]; then
        . "$ASC_ENV"
        NOTARY_AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
    else
        NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
    fi
    xcrun notarytool submit "$DMG" "${NOTARY_AUTH[@]}" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG"
fi
SHA256="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "SHA-256: $SHA256  $DMG"

# Detached Ed25519 signature over the final (stapled) DMG bytes; the private key is only in the login Keychain.
# A failed signature or a failed self-check stops the release (set -e), so no DMG ships without a valid .sig.
rm -f "$DMG.sig"
swift Tools/sign_update.swift sign "$DMG"
swift Tools/sign_update.swift verify "$DMG"
[ -s "$DMG.sig" ] || { echo "Missing $DMG.sig" >&2; exit 1; }

# UPLOAD=1 uploads the DMG and its signature to the existing GitHub release v$VERSION.
if [ "${UPLOAD:-0}" = 1 ]; then
    gh release upload "v$VERSION" "$DMG" "$DMG.sig" --clobber
fi
