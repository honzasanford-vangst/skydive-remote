#!/bin/sh
# Signs the packaged helper, .build/MacHost.app, with your Apple Development certificate so its
# identity stays the same across rebuilds. macOS then keeps its Screen Recording and Accessibility
# grants and its Keychain access. It uses your signing certificate; scripts/install-mac.sh runs it
# when it finds exactly one Apple Development identity.
#
# What it does:
# - Signs the whole bundle, with the bundle ID as the signing identifier.
# - Sets an explicit designated requirement: an Apple-issued development certificate from your
#   team, plus this identifier. The requirement doesn't depend on one build's hash, or on one
#   certificate (a renewed certificate from the same team still matches).
# - No hardened runtime, no entitlements, and no secure timestamp, so it contacts no server.
#
# What it doesn't do: build, package, launch, install, or change permissions or settings.
#
# Usage (after scripts/package-machost.sh):
#   MACHOST_SIGN_IDENTITY="<certificate SHA-1 or exact name>" MACHOST_TEAM_ID="<team ID>" scripts/sign-machost.sh
# The first signing makes macOS ask to let codesign use the certificate's private key (Keychain).
set -eu
: "${MACHOST_SIGN_IDENTITY:?set MACHOST_SIGN_IDENTITY to your Apple Development certificate}"
: "${MACHOST_TEAM_ID:?set MACHOST_TEAM_ID to your team ID}"
case "$MACHOST_TEAM_ID" in
  *[!A-Z0-9]*|"") echo "MACHOST_TEAM_ID must be letters and digits only" >&2; exit 2 ;;
esac
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/.build/MacHost.app"
BUNDLE_ID="local.phone-desktop-assistant.MacHost"
[ -d "$APP" ] || { echo "No $APP: run scripts/package-machost.sh first" >&2; exit 2; }

REQ="designated => anchor apple generic and identifier \"$BUNDLE_ID\" and certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf[subject.OU] = \"$MACHOST_TEAM_ID\""

codesign --force --sign "$MACHOST_SIGN_IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none \
  --requirements "=$REQ" "$APP"

codesign --verify --strict --verbose=2 "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated
codesign -dvvv "$APP" 2>&1 | grep -E "^Identifier=|^TeamIdentifier=|^CDHash=|^Info.plist "
echo "Signed $APP (not launched)"
