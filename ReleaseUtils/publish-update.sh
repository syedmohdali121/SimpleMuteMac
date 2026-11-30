#!/bin/bash
# Signs a draft release for the app's updater, and publishes it.
#   ./ReleaseUtils/publish-update.sh vX.Y.Z
# release.yml builds the tag and leaves a draft; this runs on the Mac holding the update
# key (make-update-key.swift), which never goes to CI. Only a tag on main is signed: the
# key vouches for what was reviewed and merged.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?usage: publish-update.sh vX.Y.Z}"
REPO=syedmohdali121/SimpleMuteMac

[[ "$(gh release view "$TAG" -R "$REPO" --json isDraft --jq .isDraft)" == "true" ]] \
    || { echo "$TAG is not a draft release."; exit 1; }

# The tag as GitHub has it, which is what CI built.
COMMIT="$(git ls-remote origin "refs/tags/$TAG^{}" | cut -f1)"
[[ -n "$COMMIT" ]] || COMMIT="$(git ls-remote origin "refs/tags/$TAG" | cut -f1)"
[[ -n "$COMMIT" ]] || { echo "No tag $TAG on origin."; exit 1; }
git fetch -q origin main
git merge-base --is-ancestor "$COMMIT" origin/main 2>/dev/null \
    || { echo "$TAG ($COMMIT) is not on main; not signing it."; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh release download "$TAG" -R "$REPO" -p 'SimpleMuteMac-*.zip' -D "$WORK"
ZIPS=("$WORK"/SimpleMuteMac-*.zip)
[[ ${#ZIPS[@]} -eq 1 ]] || { echo "Expected one zip in $TAG, found ${#ZIPS[@]}."; exit 1; }

swift ReleaseUtils/sign-update.swift "${ZIPS[0]}" "$WORK"
VERSION="$(/usr/bin/plutil -extract version raw "$WORK/update.json")"
[[ "v$VERSION" == "$TAG" ]] || { echo "The zip holds $VERSION, not $TAG."; exit 1; }

echo
cat "$WORK/update.json"
echo
read -r -p "Publish $TAG ($COMMIT) to every installed copy? [y/N] " answer
[[ "$answer" == "y" ]] || { echo "Not published; the release is still a draft."; exit 1; }
gh release upload "$TAG" "$WORK/update.json" "$WORK/update.json.sig" -R "$REPO" --clobber
gh release edit "$TAG" -R "$REPO" --draft=false --latest
echo "Published $TAG."
