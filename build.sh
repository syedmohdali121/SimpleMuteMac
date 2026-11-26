#!/bin/bash
# Builds SimpleMuteMac.app into dist/. Pass --release to bump the build number first.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(tr -d '[:space:]' < VERSION)
if [[ "${1:-}" == "--release" ]]; then
    BUILD=$(( $(tr -d '[:space:]' < BUILD) + 1 ))
    echo "$BUILD" > BUILD
else
    BUILD=$(tr -d '[:space:]' < BUILD)
fi

echo "==> Building SimpleMuteMac $VERSION (build $BUILD)"
swift build -c release

APP="dist/SimpleMuteMac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SimpleMuteMac "$APP/Contents/MacOS/SimpleMuteMac"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD/g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"

# Feedback tones. Regenerate with ./ReleaseUtils/make-sounds.py if they change.
cp -R Resources/Sounds "$APP/Contents/Resources/Sounds"

# Optional app icon. Generate it with ./make-icon.sh; the build works without one.
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
    echo "    (no Resources/AppIcon.icns — run ./ReleaseUtils/make-icon.sh)"
fi

# Signed with a local self-signed identity when this Mac has one, so Accessibility
# and Input Monitoring survive rebuilds (macOS ties them to the certificate rather
# than to each build). Otherwise ad-hoc, which changes on every build, so macOS asks
# you to re-approve them after each update. Create the identity once with
# ./ReleaseUtils/make-local-signing-identity.sh; it never leaves this Mac.
IDENTITY="${SIGN_IDENTITY:-SimpleMuteMac Local Signing}"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    SIGN="$IDENTITY"
else
    SIGN="-"
fi
codesign --force --sign "$SIGN" --identifier io.github.syedmohdali121.simplemutemac "$APP"
echo "    (signed with ${SIGN/#-/an ad-hoc signature})"

echo "==> $APP ready"
