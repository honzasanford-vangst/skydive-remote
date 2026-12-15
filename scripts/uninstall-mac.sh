#!/bin/sh
# Removes the Phone Call Helper app and the Phone Mic audio device.
#
#   scripts/uninstall-mac.sh          remove the app and the driver (keeps your pairing)
#   scripts/uninstall-mac.sh --all    also delete the pairing key, relay token and settings, and reset
#                                     the helper's permissions
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/common.sh"
APP_DEST="${APP_DEST:-$HOME/Applications/Phone Call Helper.app}"
HAL=/Library/Audio/Plug-Ins/HAL

ALL=no
case "${1:-}" in
    "") ;;
    --all) ALL=yes ;;
    *) die "unknown option: $1 (use --all, or nothing)" ;;
esac
check_app_dest "$APP_DEST"
refuse_during_call
quit_helper

if [ "$ALL" = yes ]; then
    # Permissions are reset while the app still exists, so macOS can resolve its bundle ID.
    failed=""
    for service in ScreenCapture Accessibility Microphone; do
        tccutil reset "$service" "$BUNDLE_ID_MAC" >/dev/null 2>&1 || failed="$failed $service"
    done
    if [ -z "$failed" ]; then
        echo "Reset the helper's Screen Recording, Accessibility and Microphone permissions."
    else
        echo "Couldn't reset:$failed. Remove the helper in System Settings > Privacy & Security instead."
    fi
    if security delete-generic-password -s phone-desktop-assistant -a pairing-key >/dev/null 2>&1; then
        echo "Deleted the pairing key (pair again after reinstalling)."
    fi
    if security delete-generic-password -s phone-desktop-assistant -a relay-token >/dev/null 2>&1; then
        echo "Deleted the relay access token."
    fi
    for setting in relayAddress awayCalls inputBeforeCall switchInputDuringCalls startSkydiveWithCalls callActive; do
        defaults delete "$BUNDLE_ID_MAC" "$setting" >/dev/null 2>&1 || true
    done
fi

if [ -e "$APP_DEST" ]; then rm -rf "$APP_DEST" && echo "Removed $APP_DEST."; fi
if [ -d "$HAL/PhoneMic.driver" ]; then
    echo "Removing Phone Mic from $HAL. This needs your admin password."
    sudo rm -rf "$HAL/PhoneMic.driver"
    sudo killall coreaudiod || true
fi
echo "Uninstalled. Remember to select your usual microphone in System Settings > Sound > Input."
