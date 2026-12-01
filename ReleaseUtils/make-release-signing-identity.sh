#!/bin/bash
# Creates the certificate releases are signed with, once, on the maintainer's Mac.
#
# macOS ties Accessibility and Input Monitoring to an app's designated requirement. Ad-hoc,
# that is the build's own hash, so every release was a new app and users had to grant both
# again after each update. Signed with this certificate it is "this bundle ID, signed by
# this certificate", the same for every release, so the grants carry over.
#
# Self-signed: Gatekeeper still blocks the first launch (no Apple notarization). The key
# is created non-exportable and lives only in this login keychain. If it is ever lost,
# run this again: the next release is then a new app to macOS once more, and every user
# grants the permissions one more time. Updates stay protected by the separate update key.
set -euo pipefail
cd "$(dirname "$0")"
SIGN_IDENTITY="SimpleMuteMac Release Signing" DAYS=7300 exec ./make-local-signing-identity.sh
