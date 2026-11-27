#!/bin/bash
# Builds every app icon output from the vector source:
#
#   Resources/AppIcon.svg        the icon, drawn on Apple's 824-in-1024 grid
#     -> Resources/AppIcon.icns  what the app bundle ships (each size drawn from the SVG)
#     -> assets/icon.png         what the README shows (1024px)
#     -> docs/icon.png           what the landing page and its favicon show (512px)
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

echo "==> Resources/AppIcon.icns, assets/icon.png and docs/icon.png"
