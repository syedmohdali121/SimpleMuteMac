#!/bin/bash
# Builds the browser extension's store images, at the sizes Partner Center (Edge Add-ons)
# and the Chrome Web Store ask for; both stores take the same files:
#
#   assets/edge-store/logo-300.png          store logo, 300×300, drawn from Resources/AppIcon.svg
#                                           cropped to the tile like the extension's own icons
#   assets/edge-store/screenshot-*.png      1280×800, no alpha, each docs/images screenshot
#                                           centred on a dark backdrop (ReleaseUtils/store-screenshot.swift)
#   assets/chrome-store/promo-440x280.png   the Chrome Web Store's small promo tile, no alpha
#                                           (ReleaseUtils/store-promo.swift)
#
# Rerun after the screenshots in docs/images change.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=assets/edge-store
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT"

SRC=Resources/AppIcon.svg
sed 's/viewBox="0 0 1024 1024" width="1024" height="1024"/viewBox="100 100 824 824" width="824" height="824"/' \
    "$SRC" > "$TMP/tile.svg"
grep -q 'viewBox="100 100 824 824"' "$TMP/tile.svg" || { echo "Could not crop $SRC"; exit 1; }
swift ReleaseUtils/render-svg.swift "$TMP/tile.svg" "$OUT/logo-300.png" 300

# Order is the order to upload them in: the extension's own setting first.
n=1
for name in meeting-apps menu settings; do
    swift ReleaseUtils/store-screenshot.swift "docs/images/$name.png" "$OUT/screenshot-$n-$name.png"
    n=$((n + 1))
done

mkdir -p assets/chrome-store
swift ReleaseUtils/store-promo.swift "$OUT/logo-300.png" assets/chrome-store/promo-440x280.png

echo "==> $OUT, assets/chrome-store"
ls -1 "$OUT" assets/chrome-store
