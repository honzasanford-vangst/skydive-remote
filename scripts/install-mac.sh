#!/bin/sh
# Installs everything on the Mac: the Phone Mic audio device and the Phone Call Helper app.
#
#   scripts/install-mac.sh          (or: make install-mac)
#
# Steps, each printed as it runs:
#  1. Builds and tests the Phone Mic driver. Installs it into /Library/Audio/Plug-Ins/HAL (asks for
#     your admin password) unless the same build is already installed.
#  2. Builds the helper and signs it with your Apple Development identity, if you have exactly one
#     (or the one named by SIGN_IDENTITY / TEAM_ID). A stable signature lets macOS keep the
#     helper's permissions across updates. Without one it's ad-hoc signed and macOS will ask again
#     after every update.
#  3. Copies the app to ~/Applications (APP_DEST to change), quitting an old copy first, and opens it.
#
# It never grants permissions or changes System Settings; macOS asks you when the helper needs them.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
. "$ROOT/scripts/common.sh"
. "$ROOT/scripts/signing-identity.sh"
APP_DEST="${APP_DEST:-$HOME/Applications/Phone Call Helper.app}"
HAL=/Library/Audio/Plug-Ins/HAL
DRIVER="$ROOT/.build/driver/PhoneMic.driver"
check_app_dest "$APP_DEST"

[ "$(uname -s)" = Darwin ] || die "this installs on macOS only."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 15 ] || die "macOS 15 or later is required (this Mac has $(sw_vers -productVersion))."
command -v swift >/dev/null 2>&1 && command -v clang >/dev/null 2>&1 \
    || die "Xcode (or its command line tools) is required: xcode-select --install"
# Everything that can stop the install is checked here, before anything is installed.
refuse_during_call
find_signing_identity || exit 1
if [ -n "$SIGN_IDENTITY" ] && [ -z "$TEAM_ID" ]; then
    die "couldn't determine the team ID for SIGN_IDENTITY. Use its SHA-1, or also set TEAM_ID."
fi

step "1/3 Phone Mic audio device"
"$ROOT/Driver/PhoneMic/build.sh" test
if [ -d "$HAL/PhoneMic.driver" ] && diff -rq "$DRIVER" "$HAL/PhoneMic.driver" >/dev/null 2>&1; then
    echo "Phone Mic is already installed and up to date."
else
    refuse_during_call   # restarting Core Audio would cut a call's audio
    echo "Installing Phone Mic into $HAL. This needs your admin password."
    sudo rm -rf "$HAL/PhoneMic.driver"
    sudo cp -R "$DRIVER" "$HAL/"
    sudo chown -R root:wheel "$HAL/PhoneMic.driver"
    echo "Restarting Core Audio so macOS sees the device (sound stops for a moment)."
    sudo killall coreaudiod
fi

step "2/3 Phone Call Helper"
"$ROOT/scripts/package-machost.sh"
if [ -n "$SIGN_IDENTITY" ] && [ -n "$TEAM_ID" ]; then
    echo "Signing with your Apple Development identity (team $TEAM_ID). macOS may ask to let codesign use its key."
    MACHOST_SIGN_IDENTITY="$SIGN_IDENTITY" MACHOST_TEAM_ID="$TEAM_ID" "$ROOT/scripts/sign-machost.sh"
else
    echo "No Apple Development identity found: the helper stays ad-hoc signed."
    echo "It works, but macOS will ask for its permissions again after each update (see docs/INSTALL.md)."
fi

step "3/3 Installing the app"
refuse_during_call
quit_helper
mkdir -p "$(dirname "$APP_DEST")"
rm -rf "$APP_DEST"
ditto "$ROOT/.build/MacHost.app" "$APP_DEST"
open "$APP_DEST"

cat <<MSG

Done. "$(basename "$APP_DEST")" is running: look for ☎︎ in the menu bar.
Next:
  - Install the iPhone app: make install-iphone
  - On the Mac, choose ☎︎ > Copy Pairing Code and paste it into the iPhone app.
  - During a call the helper switches the Mac's input to "Phone Mic", then back (☎︎ > Switch Input During Calls).
  - The first call asks for Screen & System Audio Recording. See README.md for details.
MSG
