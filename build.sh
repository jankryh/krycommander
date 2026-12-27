#!/bin/bash
# Builds build/KryCommander.app (macOS only). Version/build/commit go into Info.plist.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(cat VERSION); BUILD=$(cat BUILD_NUMBER)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DATE=$(date -u +%Y-%m-%dT%H:%MZ)
APP=build/KryCommander.app

swift build -c release --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)/KryCommander
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/KryCommander"
for l in en cs; do mkdir -p "$APP/Contents/Resources/$l.lproj"; cp Resources/$l.lproj/Localizable.strings "$APP/Contents/Resources/$l.lproj/"; done
cp Resources/update_public_key.txt "$APP/Contents/Resources/"
./scripts/make-icon.sh >/dev/null
cp build/icon/AppIcon.icns build/icon/Assets.car "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.kryhut.KryCommander</string>
<key>CFBundleName</key><string>KryCommander</string>
<key>CFBundleDisplayName</key><string>KryCommander</string>
<key>CFBundleExecutable</key><string>KryCommander</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Jan Kryhut. Open source under the MIT License.</string>
<key>KryCommanderCommit</key><string>$COMMIT</string>
<key>KryCommanderBuildDate</key><string>$DATE</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>cs</string></array>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>dev.kryhut.KryCommander.automation</string><key>CFBundleURLSchemes</key><array><string>krycommander</string></array></dict></array>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>KryCommander looks for file servers (SMB) on your network so you can connect to them. / KryCommander hledá ve tvé síti souborové servery (SMB), ke kterým se můžeš připojit.</string>
<key>NSBonjourServices</key><array><string>_smb._tcp</string></array>
</dict></plist>
PLIST
# Developer ID if present (stable TCC grants), else ad-hoc.
ID=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)
# Hardened runtime + secure timestamp are required for notarization; ad-hoc builds skip both.
if [ -n "$ID" ]; then codesign --force --options runtime --timestamp --sign "$ID" "$APP"; else codesign --force --sign - "$APP"; fi
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION build $BUILD, $COMMIT, signed: ${ID:-ad-hoc})"
