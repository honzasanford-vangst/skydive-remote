#!/bin/sh
# Builds the Phone Mic driver bundle and runs its tests, using only the installed Xcode tools.
# It never installs anything: installing into /Library/Audio/Plug-Ins/HAL needs an admin password;
# scripts/install-mac.sh does that.
#
#   Driver/PhoneMic/build.sh        build the bundle into .build/driver/PhoneMic.driver
#   Driver/PhoneMic/build.sh test   build, then run the ring-buffer tests and the load-only harness
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/../../.build/driver"
BUNDLE="$OUT/PhoneMic.driver"
CFLAGS="-Wall -Wextra -Werror -O2 -mmacosx-version-min=15.0 -arch arm64 -arch x86_64"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$HERE/Info.plist" "$BUNDLE/Contents/Info.plist"
clang $CFLAGS -bundle -framework CoreAudio -framework CoreFoundation \
    -o "$BUNDLE/Contents/MacOS/PhoneMic" "$HERE/PhoneMic.c"
echo "Built $BUNDLE (unsigned, not installed)"

if [ "${1:-}" = "test" ]; then
    clang -Wall -Wextra -Werror -O1 -o "$OUT/ring_test" "$HERE/tests/ring_test.c"
    "$OUT/ring_test"
    clang -Wall -Wextra -Werror -O1 -framework CoreAudio -framework CoreFoundation \
        -o "$OUT/load_test" "$HERE/tests/load_test.c"
    "$OUT/load_test" "$BUNDLE/Contents/MacOS/PhoneMic"
fi
