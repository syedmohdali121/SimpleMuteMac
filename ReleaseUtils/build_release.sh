#!/bin/bash
# One-shot release build for SimpleMuteMac.
#
#   ./ReleaseUtils/build_release.sh            build with the current build number
#   ./ReleaseUtils/build_release.sh --bump     bump BUILD first
#
# Produces, in dist/:
#   SimpleMuteMac.app                    the app bundle
#   SimpleMuteMac-<ver>-<build>.dmg      drag-to-Applications image (upload this)
#   SimpleMuteMac-<ver>-<build>.zip      same app, zipped
#   SimpleMuteMac-<ver>-<build>.pkg      installer that quits the old copy and opens the new one
set -euo pipefail
cd "$(dirname "$0")/.."

echo "🚀 SimpleMuteMac release build"

if ! xcode-select -p &> /dev/null; then
    echo "❌ Xcode command line tools not found — run: xcode-select --install"
    exit 1
fi

# Icon: rebuilt when the .icns is missing, or locally when the SVG is newer. CI ships the
# committed .icns: a fresh checkout's file times say nothing about which file changed last.
if [[ ! -f Resources/AppIcon.icns ]] \
   || { [[ -z "${CI:-}" ]] && [[ Resources/AppIcon.svg -nt Resources/AppIcon.icns ]]; }; then
    echo "🎨 Rebuilding app icon"
    ./ReleaseUtils/make-icon.sh
fi

echo "🧹 Cleaning dist/"
rm -rf dist

# Always ad-hoc: a release must never ship signed with a contributor's local
# development identity.
if [[ "${1:-}" == "--bump" ]]; then
    SIGN_IDENTITY=- ./build.sh --release
else
    SIGN_IDENTITY=- ./build.sh
fi
# Read whole first: with pipefail, grep -q stopping early can fail codesign with SIGPIPE.
SIGNATURE="$(codesign -dv dist/SimpleMuteMac.app 2>&1)"
if [[ "$SIGNATURE" != *"Signature=adhoc"* ]]; then
    echo "❌ dist/SimpleMuteMac.app is not ad-hoc signed; refusing to package it"
    exit 1
fi

VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(tr -d '[:space:]' < BUILD)
STEM="dist/SimpleMuteMac-${VERSION}-${BUILD}"

echo "📦 Creating .dmg"
./package-dmg.sh >/dev/null

echo "📦 Creating .zip"
ditto -c -k --keepParent dist/SimpleMuteMac.app "${STEM}.zip"

echo "📦 Creating .pkg"
# pkg-scripts holds only preinstall/postinstall: pkgbuild ships every file in the
# directory it is given, and the rest of ReleaseUtils is build tooling.
pkgbuild --root dist/SimpleMuteMac.app \
         --scripts ReleaseUtils/pkg-scripts \
         --identifier io.github.syedmohdali121.simplemutemac \
         --version "$VERSION" \
         --install-location /Applications/SimpleMuteMac.app \
         "${STEM}.pkg" >/dev/null

echo ""
echo "🎉 Done — dist/:"
ls -lh dist | tail -n +2 | awk '{printf "   %-34s %s\n", $9, $5}'
echo ""
echo "📝 Next steps:"
echo "   git tag v$VERSION && git push origin v$VERSION     (on main; release.yml makes a draft)"
echo "   ./ReleaseUtils/publish-update.sh v$VERSION           (builds, signs and publishes it here)"
