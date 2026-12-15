#!/bin/sh
# Shared helpers, sourced by the install and uninstall scripts.

BUNDLE_ID_MAC="local.phone-desktop-assistant.MacHost"
HELPER_PORT="${MACHOST_PORT:-47900}"

step() { printf '\n==> %s\n' "$1"; }
die() { echo "Error: $1" >&2; exit 1; }

# APP_DEST must be an .app, and if something is already there it must be this helper, so a typo
# can never delete another app or folder.
check_app_dest() {
    case "$1" in *.app) ;; *) die "APP_DEST must end in .app (got: $1)." ;; esac
    if [ -e "$1" ]; then
        _id=$(/usr/bin/defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
        [ "$_id" = "$BUNDLE_ID_MAC" ] || die "$1 exists but isn't Phone Call Helper (bundle ID: ${_id:-none}). Not touching it."
    fi
}

helper_running() { pgrep -x -U "$(id -u)" MacHost >/dev/null 2>&1; }

# True while a phone is connected to the helper. The helper's own marker covers calls through the
# relay, which don't use the helper's port.
call_active() {
    if helper_running && [ "$(/usr/bin/defaults read "$BUNDLE_ID_MAC" callActive 2>/dev/null)" = 1 ]; then return 0; fi
    lsof -nP -iTCP:"$HELPER_PORT" -sTCP:ESTABLISHED >/dev/null 2>&1
}

refuse_during_call() {
    if call_active; then die "a call is in progress. Hang up, then run this again."; fi
}

# Quits a running helper and waits up to 10 s; fails if it won't quit.
quit_helper() {
    helper_running || return 0
    pkill -TERM -x -U "$(id -u)" MacHost 2>/dev/null || true
    _i=0
    while helper_running; do
        [ $_i -lt 20 ] || die "the running helper didn't quit. Quit it from ☎︎ > Quit, then run this again."
        sleep 0.5
        _i=$((_i + 1))
    done
    echo "Quit the running helper."
}
