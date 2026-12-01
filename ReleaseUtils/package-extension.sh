#!/bin/bash
# Packages the browser extension for a store (Edge Add-ons, Chrome Web Store):
#   dist/SimpleMuteMac-extension-<VERSION>.zip
# The manifest's version is the app's VERSION. Left out: the tests, and the manifest's
# "key", which pins the ID for "Load unpacked"; a store assigns its own ID, which
# BridgeEndpoint.extensionIDs must then list for the app to accept the extension.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(tr -d '[:space:]' < VERSION)
OUT="dist/SimpleMuteMac-extension-$VERSION.zip"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

rsync -a --exclude tests --exclude README.md --exclude .DS_Store browser-extension/ "$STAGE/ext/"
/usr/bin/python3 - "$STAGE/ext/manifest.json" "$VERSION" <<'PY'
import json, sys
path, version = sys.argv[1], sys.argv[2]
manifest = json.load(open(path))
manifest.pop("key", None)
manifest.pop("version_name", None)
manifest["version"] = version
json.dump(manifest, open(path, "w"), indent=2, ensure_ascii=False)
open(path, "a").write("\n")
PY

mkdir -p dist
rm -f "$OUT"
(cd "$STAGE/ext" && zip -qrX "$OLDPWD/$OUT" .)
echo "==> $OUT"
unzip -l "$OUT" | tail -n +4 | sed '$d' | sed '$d' | awk '{print "    " $4}'
