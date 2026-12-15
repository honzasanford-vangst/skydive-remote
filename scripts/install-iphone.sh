#!/bin/sh
# Builds the iPhone app, signs it with your Apple Development team and installs it on your iPhone.
#
#   scripts/install-iphone.sh          (or: make install-iphone)
#
# Needs: Xcode signed in to your Apple Account (Xcode > Settings > Accounts), and the iPhone
# connected by cable or on the same network, unlocked, with Developer Mode on
# (Settings > Privacy & Security > Developer Mode).
#
# Options (environment):
#   TEAM_ID / SIGN_IDENTITY   pick a team if you have several identities
#   DEVICE                    the iPhone's UDID, if more than one is connected
#   BUNDLE_ID                 app identifier (default local.phone-desktop-assistant.PhoneCall.<team>)
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
. "$ROOT/scripts/signing-identity.sh"
die() { echo "Error: $1" >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || die "Xcode is required."

# The iPhone build needs only the team; Xcode creates a certificate if there isn't one yet.
if [ -z "${TEAM_ID:-}" ]; then
    find_signing_identity || exit 1
elif ! valid_team_id "$TEAM_ID"; then
    die "TEAM_ID must be capital letters and digits only (got: $TEAM_ID)."
fi
[ -n "${TEAM_ID:-}" ] || die "no team found. Sign in to Xcode > Settings > Accounts, then run: TEAM_ID=<your team ID> make install-iphone (the team ID is shown in Xcode's account details or at developer.apple.com > Membership)."
BUNDLE_ID="${BUNDLE_ID:-local.phone-desktop-assistant.PhoneCall.$TEAM_ID}"

if [ -z "${DEVICE:-}" ]; then
    json=$(mktemp -t devices)
    trap 'rm -f "$json"' EXIT
    xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1 || die "couldn't list devices (xcrun devicectl)."
    DEVICE=$(/usr/bin/python3 - "$json" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1])).get("result", {}).get("devices", [])
except Exception:
    devices = []
phones = []
for d in devices:
    hw = d.get("hardwareProperties", {}) or {}
    conn = d.get("connectionProperties", {}) or {}
    # Paired iPhones that are reachable now; previously paired phones show tunnelState "unavailable".
    # Real iPhones only: devicectl also lists this Mac's simulators as paired iPhones.
    if (hw.get("deviceType") == "iPhone" and hw.get("reality") == "physical" and hw.get("udid")
            and conn.get("pairingState") == "paired"
            and conn.get("tunnelState", "") != "unavailable"):
        phones.append(hw["udid"])
print(phones[0] if len(phones) == 1 else ("MANY" if phones else ""))
PY
)
    [ -n "$DEVICE" ] || die "no connected iPhone found. Connect it, unlock it and trust this Mac (or set DEVICE=<UDID>)."
    [ "$DEVICE" != MANY ] || die "several iPhones found. Set DEVICE=<UDID> (see: xcrun devicectl list devices)."
fi

echo "==> Building PhoneCall for team $TEAM_ID ($BUNDLE_ID)"
xcodebuild -project iOS/PhoneCall.xcodeproj -scheme PhoneCall -configuration Release \
    -destination "id=$DEVICE" -derivedDataPath .build/ios \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="$TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    build -quiet

echo "==> Installing on the iPhone"
xcrun devicectl device install app --device "$DEVICE" .build/ios/Build/Products/Release-iphoneos/PhoneCall.app

echo
echo "Done. Open \"Call Mac\" on the iPhone. If iOS says the developer isn't trusted, allow it in"
echo "Settings > General > VPN & Device Management."
