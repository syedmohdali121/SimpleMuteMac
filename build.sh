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
# The browser's native-messaging host, which relays the extension to the app.
cp .build/release/SimpleMuteBridge "$APP/Contents/MacOS/SimpleMuteBridge"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD/g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"

# Feedback tones. Regenerate with ./ReleaseUtils/make-sounds.py if they change.
cp -R Resources/Sounds "$APP/Contents/Resources/Sounds"

# The browser extension, which the app copies to a fixed folder for "Load unpacked".
rsync -a --delete --exclude tests --exclude README.md browser-extension/ "$APP/Contents/Resources/BrowserExtension/"
# Stamped with this build, so the app can tell a browser still running an older copy.
sed -i '' -E "s/\"version\": \"[^\"]*\"/\"version\": \"$VERSION\", \"version_name\": \"$VERSION ($BUILD)\"/" \
    "$APP/Contents/Resources/BrowserExtension/manifest.json"

# The MIT notice ships inside the app, so every download carries it. As .txt so
# Finder and Settings › About open it in a text editor.
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

# Optional app icon. Generate it with ./ReleaseUtils/make-icon.sh; the build works without one.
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
# SIGN_IDENTITY=- forces ad-hoc, which release packaging always uses.
IDENTITY="${SIGN_IDENTITY:-SimpleMuteMac Local Signing}"
SIGN="-"
if [[ "$IDENTITY" != "-" ]]; then
    # An identity needs its private key as well; a certificate alone cannot sign. The
    # SHA-1 picks out exactly one, whatever else shares the name.
    HASH=$(security find-identity -p codesigning 2>/dev/null \
           | awk -v name="\"$IDENTITY\"" 'index($0, name) { print $2; exit }')
    [[ -n "$HASH" ]] && SIGN="$HASH"
fi
# Nested code first: signing the bundle seals what is inside it.
codesign --force --sign "$SIGN" --identifier io.github.syedmohdali121.simplemutemac.bridge \
    "$APP/Contents/MacOS/SimpleMuteBridge"
codesign --force --sign "$SIGN" --identifier io.github.syedmohdali121.simplemutemac "$APP"
if [[ "$SIGN" == "-" ]]; then
    echo "    (signed ad-hoc)"
else
    echo "    (signed with $IDENTITY)"
fi

echo "==> $APP ready"
