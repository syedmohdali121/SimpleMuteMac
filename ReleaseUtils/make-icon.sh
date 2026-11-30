#!/bin/bash
# Builds every app icon output from the vector source:
#
#   Resources/AppIcon.svg        the icon, drawn on Apple's 824-in-1024 grid
#     -> Resources/AppIcon.icns  what the app bundle ships (each size drawn from the SVG)
#     -> assets/icon.png         what the README shows (1024px)
#     -> docs/icon.png           what the landing page and its favicon show (512px)
#     -> browser-extension/icons the extension's icons, cropped to the tile so they fill the
#                                canvas edge to edge like other extensions' (16 to 128px)
#
# Every output is checked for a light rim (ReleaseUtils/check-icon.swift) before it is kept.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=Resources/AppIcon.svg
[[ -f "$SRC" ]] || { echo "No $SRC"; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"

echo "==> Rendering $SRC"
# name -> pixel size, as expected by iconutil
render() { swift ReleaseUtils/render-svg.swift "$SRC" "$1" "$2"; }
render "$SET/icon_16x16.png"        16
render "$SET/icon_16x16@2x.png"     32
render "$SET/icon_32x32.png"        32
render "$SET/icon_32x32@2x.png"     64
render "$SET/icon_128x128.png"     128
render "$SET/icon_128x128@2x.png"  256
render "$SET/icon_256x256.png"     256
render "$SET/icon_256x256@2x.png"  512
render "$SET/icon_512x512.png"     512
render "$SET/icon_512x512@2x.png" 1024

echo "==> Checking for a light rim"
swift ReleaseUtils/check-icon.swift "$SET"/*.png

iconutil -c icns "$SET" -o Resources/AppIcon.icns
mkdir -p assets
cp "$SET/icon_512x512@2x.png" assets/icon.png
cp "$SET/icon_512x512.png" docs/icon.png

# The browser shows extension icons without Apple's margin: the same drawing, cropped to
# the 824px tile.
sed 's/viewBox="0 0 1024 1024" width="1024" height="1024"/viewBox="100 100 824 824" width="824" height="824"/' \
    "$SRC" > "$TMP/extension.svg"
grep -q 'viewBox="100 100 824 824"' "$TMP/extension.svg" || { echo "Could not crop $SRC for the extension"; exit 1; }
for size in 16 32 48 128; do
    swift ReleaseUtils/render-svg.swift "$TMP/extension.svg" "browser-extension/icons/icon-$size.png" "$size"
done

echo "==> Resources/AppIcon.icns, assets/icon.png, docs/icon.png and browser-extension/icons"
