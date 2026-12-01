#!/bin/bash
# Builds, signs and publishes a release from the reviewed commit.
#   ./ReleaseUtils/publish-update.sh vX.Y.Z
# release.yml leaves a draft for the tag, with its notes and no files. This runs on the Mac
# holding the update key (make-update-key.swift), which never goes to CI. It builds the
# .dmg, .zip and .pkg from a clean checkout of the tag's commit, which must be on main, signs
# that zip for the updater, uploads these (removing anything else found on the draft),
# publishes, and points the Homebrew cask at the new dmg. Only what is built here is signed
# or shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?usage: publish-update.sh vX.Y.Z}"
REPO=syedmohdali121/SimpleMuteMac

[[ "$(gh release view "$TAG" -R "$REPO" --json isDraft --jq .isDraft)" == "true" ]] \
    || { echo "$TAG is not a draft release."; exit 1; }

# The tag as GitHub has it, and it must be on main.
COMMIT="$(git ls-remote origin "refs/tags/$TAG^{}" | cut -f1)"
[[ -n "$COMMIT" ]] || COMMIT="$(git ls-remote origin "refs/tags/$TAG" | cut -f1)"
[[ -n "$COMMIT" ]] || { echo "No tag $TAG on origin."; exit 1; }
git fetch -q origin main
git merge-base --is-ancestor "$COMMIT" origin/main 2>/dev/null \
    || { echo "$TAG ($COMMIT) is not on main; not building it."; exit 1; }

WORK="$(mktemp -d)"
cleanup() { git worktree remove --force "$WORK/src" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
git worktree add -q --detach "$WORK/src" "$COMMIT"
# CI=1: the committed icon, as release.yml builds it.
(cd "$WORK/src" && CI=1 ./ReleaseUtils/build_release.sh)

VERSION="$(tr -d '[:space:]' < "$WORK/src/VERSION")"
BUILD="$(tr -d '[:space:]' < "$WORK/src/BUILD")"
[[ "v$VERSION" == "$TAG" ]] || { echo "$COMMIT is version $VERSION, not $TAG."; exit 1; }
STEM="$WORK/src/dist/SimpleMuteMac-$VERSION-$BUILD"
swift "$WORK/src/ReleaseUtils/sign-update.swift" "$STEM.zip" "$WORK/src/dist"

echo
cat "$WORK/src/dist/update.json"
echo
read -r -p "Publish $TAG, built here from $COMMIT, to every installed copy? [y/N] " answer
[[ "$answer" == "y" ]] || { echo "Not published; the release is still a draft."; exit 1; }
# Whatever the draft held is replaced: only what was built here ships. Listed on its own
# line so a failure stops the script (set -e does not see into a for loop's word list).
OLD_ASSETS="$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[].name')"
for asset in $OLD_ASSETS; do
    gh release delete-asset "$TAG" "$asset" -R "$REPO" --yes
done
gh release upload "$TAG" "$STEM.dmg" "$STEM.zip" "$STEM.pkg" \
    "$WORK/src/dist/update.json" "$WORK/src/dist/update.json.sig" -R "$REPO"
EXPECTED="$(printf '%s\n' "${STEM##*/}.dmg" "${STEM##*/}.zip" "${STEM##*/}.pkg" update.json update.json.sig | sort)"
ACTUAL="$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[].name' | sort)"
[[ "$ACTUAL" == "$EXPECTED" ]] || {
    echo "The draft does not hold exactly the files built here; not publishing:"
    echo "$ACTUAL"
    exit 1
}
gh release edit "$TAG" -R "$REPO" --draft=false --latest
echo "Published $TAG."

# The Homebrew cask, from the dmg just uploaded. A failure here leaves the release published;
# it says how to finish by hand. SKIP_TAP=1 leaves the cask alone.
if [[ -z "${SKIP_TAP:-}" ]]; then
    "$WORK/src/ReleaseUtils/update-homebrew-tap.sh" "$VERSION" "$BUILD" "$STEM.dmg" || {
        echo "⚠️  The Homebrew cask was not updated. Once the dmg is downloadable, run:"
        echo "   curl -fsSLO https://github.com/$REPO/releases/download/$TAG/${STEM##*/}.dmg \\"
        echo "     && ./ReleaseUtils/update-homebrew-tap.sh $VERSION $BUILD ${STEM##*/}.dmg"
    }
fi
