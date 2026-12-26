# Installing

The quick path is two commands; see the [README](../README.md#install). This page explains what
they do, the options, and how to do each step by hand.

## Before you start

- **Mac:** macOS 15 or later, with Xcode installed and opened once (to accept its licence).
- **iPhone:** iOS 18 or later, with Developer Mode on (Settings > Privacy & Security > Developer
  Mode; the iPhone restarts).
- **Xcode account:** Xcode > Settings > Accounts, signed in with your Apple Account. Xcode creates
  your Apple Development certificate the first time you build for a device.
- The iPhone is connected by cable, or paired with Xcode over the network, and unlocked.

## Mac: `make install-mac`

Runs [`scripts/install-mac.sh`](../scripts/install-mac.sh). Before installing anything, it checks
that no call is in progress and that the signing choice is clear, so it never stops halfway.

1. **Phone Mic:**
   - Builds the Phone Mic driver and runs its tests.
   - Unless the same build is already installed, copies it to `/Library/Audio/Plug-Ins/HAL`
     (**asks for your admin password**).
   - Restarts Core Audio, which interrupts sound for a moment.
2. **Helper:** builds the helper app and signs it.
   - **Exactly one Apple Development identity:** signed with it. macOS may ask once to let
     `codesign` use the key; choose **Allow**.
   - **Several identities:** the script stops before installing. Choose a team, or one identity:
     ```bash
     TEAM_ID=<team ID> make install-mac
     SIGN_IDENTITY=<certificate SHA-1> make install-mac
     ```
     `security find-identity -v -p codesigning` lists them.
   - **None:** the helper stays ad-hoc signed. It works, but macOS asks for its permissions again
     after every update.
3. **Install:** quits any running copy (and stops if it won't quit), copies the app to
   `~/Applications/Phone Call Helper.app`, and opens it. Use `APP_DEST=/path/to/App.app` to choose
   another location. The scripts only replace or delete an existing app there if it's Phone Call
   Helper itself.

**On first launch,** macOS may ask to let the helper use its Keychain item; choose
**Always Allow**. The ☎︎ icon appears in the menu bar.

**Start at login (optional):** System Settings > General > Login Items > **+** > Phone Call Helper.

**Port:** the helper listens on TCP 47900. To use another, start it with `MACHOST_PORT=<port>` in its
environment and enter that port in the iPhone app.

## iPhone: `make install-iphone`

Runs [`scripts/install-iphone.sh`](../scripts/install-iphone.sh):

1. **Finds your team** from your Apple Development certificate (or `TEAM_ID`), and the one paired
   iPhone (or `DEVICE=<UDID>`). With no certificate yet, set `TEAM_ID=<your team ID>` and Xcode
   creates one during the build.
2. **Builds** the Call Mac app with automatic signing. Xcode registers the iPhone and creates a
   provisioning profile if needed.
   - The app identifier defaults to `local.phone-desktop-assistant.PhoneCall.<team ID>`, so it's
     unique to your team.
   - Set `BUNDLE_ID=…` to use another. Changing it installs a separate app, which needs pairing
     again.
3. **Installs** it with `xcrun devicectl`.

If iOS says the developer isn't trusted, allow it in Settings > General > VPN & Device Management.

### With Xcode instead

1. Open `iOS/PhoneCall.xcodeproj`.
2. Pick your **Team** in Signing & Capabilities for both **PhoneCall** and **CallWidget**.
   Set the project build setting `PHONE_BUNDLE_ID` to a unique identifier for your team.
   The extension adds `.CallWidget` to this value.
3. Choose your iPhone as the run destination and press **Run**.

## Updating

```bash
git pull
make install-mac
make install-iphone
```

With a signed helper, macOS keeps its permissions across updates. With an ad-hoc helper, see
[TROUBLESHOOTING](TROUBLESHOOTING.md#screen-capture-unavailable-although-the-permission-is-on).

## Manual install (Mac)

```bash
Driver/PhoneMic/build.sh test
sudo cp -R .build/driver/PhoneMic.driver /Library/Audio/Plug-Ins/HAL/
sudo chown -R root:wheel /Library/Audio/Plug-Ins/HAL/PhoneMic.driver
sudo killall coreaudiod
scripts/package-machost.sh
MACHOST_SIGN_IDENTITY=<certificate SHA-1> MACHOST_TEAM_ID=<team ID> scripts/sign-machost.sh   # optional
open .build/MacHost.app
```

## Uninstalling

```bash
make uninstall-mac               # removes the app and Phone Mic, keeps the pairing key
scripts/uninstall-mac.sh --all   # also deletes the pairing key, relay token and settings, and resets permissions
```

Then delete the Call Mac app on the iPhone. If you host a relay, delete that too.
