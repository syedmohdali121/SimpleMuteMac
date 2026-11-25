#!/bin/bash
# Wraps dist/SimpleMuteMac.app into a versioned .dmg with an Applications shortcut.
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/SimpleMuteMac.app"
[[ -d "$APP" ]] || { echo "Run ./build.sh first"; exit 1; }

VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(tr -d '[:space:]' < BUILD)
DMG="dist/SimpleMuteMac-${VERSION}-${BUILD}.dmg"
STAGE=$(mktemp -d)

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "SimpleMuteMac $VERSION" -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "==> $DMG"
ls -lh "$DMG"
