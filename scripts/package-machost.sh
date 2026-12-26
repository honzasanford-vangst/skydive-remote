#!/bin/sh
# Wraps the MacHost executable in an app bundle, .build/MacHost.app, so macOS attributes its
# permissions (Screen & System Audio Recording, Accessibility) to this helper alone rather than to
# Terminal, which would otherwise be the process asking.
#
# Builds only. It doesn't launch, install, sign with your identity or grant anything. The binary
# keeps the linker's automatic ad-hoc signature, so macOS may ask for permissions again after a
# rebuild.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
swift build -c release --product MacHost
APP="$ROOT/.build/MacHost.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The iPhone icon, in the Mac's rounded-square shape.
cp assets/mac/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$(swift build -c release --show-bin-path)/MacHost" "$APP/Contents/MacOS/MacHost"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>MacHost</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>local.phone-desktop-assistant.MacHost</string>
	<key>CFBundleName</key><string>Phone Call Helper</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>0.1</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>LSUIElement</key><true/>
    <key>NSBonjourServices</key><array><string>_skydive-call._tcp</string></array>
	<key>NSLocalNetworkUsageDescription</key><string>Accepts the call from your own paired iPhone.</string>
</dict>
</plist>
PLIST
echo "Packaged $APP (not launched)"
