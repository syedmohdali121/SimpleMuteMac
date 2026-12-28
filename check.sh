#!/bin/bash
# Tests and builds the current commit from a fresh clone, on this Mac: what CI's `build` job
# does, without waiting for GitHub to have a Mac free. Run it before a pull request is merged.
# From a clone, so a file never committed cannot make it pass. Launches nothing.
set -euo pipefail
cd "$(dirname "$0")"

[[ -z "$(git status --porcelain)" ]] || echo "Not checked: what is not committed yet."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone -q --no-hardlinks . "$WORK/src"
cd "$WORK/src"
echo "==> $(git log -1 --format='%h %s')"

# Shown only when it fails.
quietly() { "$@" > "$WORK/out.txt" 2>&1 || { cat "$WORK/out.txt"; echo "✖ $*"; exit 1; }; }
quietly swift test
quietly node --test browser-extension/tests/*.test.js
# Ad hoc: the signature is only checked, and the keychain is left out of it.
SIGN_IDENTITY=- quietly ./build.sh
APP=dist/SimpleMuteMac.app
test -x "$APP/Contents/MacOS/SimpleMuteMac"
test -x "$APP/Contents/MacOS/SimpleMuteBridge"
test -f "$APP/Contents/Resources/BrowserExtension/manifest.json"
test "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")" = io.github.syedmohdali121.simplemutemac
codesign --verify "$APP"
echo "✔ $(git rev-parse --short HEAD): unit tests, extension tests and the app bundle, from a fresh clone"
