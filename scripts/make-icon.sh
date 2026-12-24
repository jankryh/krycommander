#!/bin/bash
# Builds the app icon from the vector sources in Resources/ (macOS only).
#   Resources/AppIcon.icon      Icon Composer bundle: light + dark layers, compiled by actool into Assets.car
#                               (macOS 26+ picks the variant matching the system appearance).
#   Resources/icon-src/*.svg    full icons for the classic AppIcon.icns (older macOS, About panel);
#                               GS* are simplified drawings used at 16 and 32 px.
# Output: build/icon/Assets.car and build/icon/AppIcon.icns. Needs Xcode (actool) and ImageMagick (magick).
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/icon"   # actool needs absolute paths
rm -rf "$OUT"; mkdir -p "$OUT"

xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$OUT" --app-icon AppIcon \
  --enable-on-demand-resources NO --development-region en --target-device mac --platform macosx \
  --minimum-deployment-target 26.0 --output-partial-info-plist "$OUT/partial.plist" >/dev/null

SET="$OUT/AppIcon.iconset"; mkdir -p "$SET"
png() { magick -background none -density 384 "Resources/icon-src/$1.svg" -resize "$2x$2" "$SET/$3"; }
png GSl 16 icon_16x16.png;   png GSl 32 icon_16x16@2x.png
png GSl 32 icon_32x32.png;   png GSl 64 icon_32x32@2x.png
for n in 128 256 512; do png Gl $n icon_${n}x${n}.png; png Gl $((n * 2)) icon_${n}x${n}@2x.png; done
iconutil -c icns "$SET" -o "$OUT/AppIcon.icns"
[ -s "$OUT/Assets.car" ] || { echo "actool produced no Assets.car" >&2; exit 1; }
echo "Wrote $OUT/Assets.car and $OUT/AppIcon.icns"
