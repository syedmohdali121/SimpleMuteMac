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

# Always the release certificate: the same one for every release, so macOS keeps
# Accessibility and Input Monitoring across updates. Never ad-hoc (a new app to macOS each
# time) and never a contributor's local development identity.
# Pinned by fingerprint, not by name: another certificate with the same name would sign a
# release macOS takes for a new app, and every user would grant permissions again.
# Replacing the certificate (if it is lost) means changing this pin on purpose.
RELEASE_IDENTITY="SimpleMuteMac Release Signing"
RELEASE_SHA1="5CFD82685CB4AB67054328AA203F452110368F3C"
IDENTITIES="$(security find-identity -p codesigning 2>/dev/null)"
if [[ "$IDENTITIES" != *"$RELEASE_SHA1 \"$RELEASE_IDENTITY\""* ]]; then
    echo "❌ The release certificate ($RELEASE_SHA1) is not in this keychain; refusing to build a release."
    echo "   On the maintainer's Mac it is created once: ./ReleaseUtils/make-release-signing-identity.sh"
    exit 1
fi
if [[ "${1:-}" == "--bump" ]]; then
    SIGN_IDENTITY="$RELEASE_SHA1" ./build.sh --release
else
    SIGN_IDENTITY="$RELEASE_SHA1" ./build.sh
fi
# Read whole first: with pipefail, grep -q stopping early can fail codesign with SIGPIPE.
for code in dist/SimpleMuteMac.app dist/SimpleMuteMac.app/Contents/MacOS/SimpleMuteBridge; do
    SIGNATURE="$(codesign -dvv "$code" 2>&1)"
    REQUIREMENT="$(codesign -d -r- "$code" 2>&1)"
    LEAF="certificate leaf = H\"$(echo "$RELEASE_SHA1" | tr 'A-F' 'a-f')\""
    if [[ "$SIGNATURE" != *"Authority=$RELEASE_IDENTITY"* || "$REQUIREMENT" != *"$LEAF"* ]]; then
        echo "❌ $code is not signed with \"$RELEASE_IDENTITY\"; refusing to package it"
        exit 1
    fi
done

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
