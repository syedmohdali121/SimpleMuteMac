#!/bin/bash
# Points the Homebrew cask at a published release:
#   ./ReleaseUtils/update-homebrew-tap.sh VERSION BUILD path/to/SimpleMuteMac-VERSION-BUILD.dmg
# Clones syedmohdali121/homebrew-tap, sets the cask's version and sha256 from the dmg that
# was uploaded, checks it with `brew style`, commits and pushes. publish-update.sh runs it
# after publishing. DRY_RUN=1 does everything but the push; TAP_BRANCH pushes elsewhere.
set -euo pipefail
VERSION="${1:?usage: update-homebrew-tap.sh VERSION BUILD DMG}"
BUILD="${2:?usage: update-homebrew-tap.sh VERSION BUILD DMG}"
DMG="${3:?usage: update-homebrew-tap.sh VERSION BUILD DMG}"
TAP_REPO="syedmohdali121/homebrew-tap"
CASK="Casks/simplemutemac.rb"
BRANCH="${TAP_BRANCH:-main}"

[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ && "$BUILD" =~ ^[0-9]+$ ]] || { echo "Bad version or build: $VERSION $BUILD"; exit 1; }
[[ -f "$DMG" ]] || { echo "No dmg at $DMG"; exit 1; }
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh repo clone "$TAP_REPO" "$WORK/tap" -- -q
cd "$WORK/tap"
if [[ "$BRANCH" != "main" ]]; then
    # Carry on from an earlier run's branch, or start one from main.
    if git ls-remote --exit-code --heads origin "$BRANCH" >/dev/null 2>&1; then
        git fetch -q origin "$BRANCH" && git checkout -q -b "$BRANCH" FETCH_HEAD
    else
        git checkout -q -b "$BRANCH"
    fi
fi

sed -i '' -E "s/^  version \"[^\"]*\"$/  version \"$VERSION,$BUILD\"/; s/^  sha256 \"[0-9a-f]{64}\"$/  sha256 \"$SHA\"/" "$CASK"
grep -qx "  version \"$VERSION,$BUILD\"" "$CASK" && grep -qx "  sha256 \"$SHA\"" "$CASK" \
    || { echo "Could not update $CASK"; exit 1; }
if git diff --quiet; then
    echo "==> The cask already points at $VERSION ($BUILD)"
    exit 0
fi
# Style is checked on the file itself: loading the cask by name would need the tap trusted.
if command -v brew >/dev/null; then
    brew style "$CASK" >/dev/null || { brew style "$CASK"; exit 1; }
fi
git diff --stat
git -c user.name="$(git -C "$OLDPWD" config user.name 2>/dev/null || echo SimpleMuteMac)" \
    -c user.email="$(git -C "$OLDPWD" config user.email 2>/dev/null || echo noreply@github.com)" \
    commit -qam "simplemutemac $VERSION"
if [[ -n "${DRY_RUN:-}" ]]; then
    echo "==> DRY_RUN: would push to $TAP_REPO $BRANCH"
    git --no-pager show --stat HEAD | tail -3
else
    git push -q origin "$BRANCH"
    echo "==> Homebrew cask now points at $VERSION ($BUILD)"
fi
