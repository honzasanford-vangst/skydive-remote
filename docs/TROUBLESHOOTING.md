# Troubleshooting

The ☎︎ menu on the Mac shows the helper's status during a call:
- playback state and Core Audio pull counts;
- configuration changes and restarts;
- the last few problems, numbered (#1, #2, …).

Start there.

## Screen capture unavailable, although the permission is on

**Symptom:** the phone says "Screen capture unavailable (… permission declined)", although System
Settings shows the helper on for Screen & System Audio Recording, and macOS keeps asking.

**Cause:** macOS ties the permission to the app's code signature. An ad-hoc-signed helper gets a
new signature on every build. Turning the switch off and on keeps the old signature, so it doesn't
help.

**Fix:**
1. In System Settings > Privacy & Security > Screen & System Audio Recording, select the helper and
   remove it with **−**. Or run:
   ```bash
   tccutil reset ScreenCapture local.phone-desktop-assistant.MacHost
   ```
2. Call again. macOS adds a new entry; turn it on and choose **Quit & Reopen**.
3. Call once more.

To stop this happening after updates, install with an Apple Development identity (see
[INSTALL](INSTALL.md)).

To confirm the cause, this read-only check shows macOS's decisions:
```bash
/usr/bin/log show --last 1h --info --predicate 'subsystem == "com.apple.TCC" AND eventMessage CONTAINS[c] "MacHost"'
```
"Failed to match existing code requirement" means the stored permission belongs to an older build.

## Skydive doesn't hear me

1. **Check the input:** during a call, System Settings > Sound > Input should show **Phone Mic**, and
   its meter should move when you speak. If not, select it, and check that **☎︎ > Switch Input During
   Calls** is ticked.
2. **Check the ☎︎ menu:**
   - "Core Audio pulls … (N with phone sound)" should rise while you talk.
   - "Phone Mic playback: STOPPED (engine not running)" means macOS stopped playback. The helper restarts it
     automatically and reports "restarted and audio resumed". If it says a restart didn't resume
     audio, hang up and call again.
3. **Run the test tone:** with no call, choose **☎︎ > Play Test Tone into Phone Mic** while Phone
   Mic is selected. The input meter should move.
4. **Is Phone Mic installed?** If Phone Mic isn't listed at all, run `make install-mac` again.

## Skydive doesn't open, or isn't listening

- **"Skydive wasn't started: allow Phone Call Helper…":** turn on the helper in System Settings > Privacy &
  Security > Accessibility. If it's already on, remove it with **−** and add it again.
- **"Skydive didn't open":** the helper uses Skydive's default shortcut, ⌃Space. Check it in ChatGPT's
  keyboard shortcut settings.
- **Skydive is open but doesn't respond:** hang up and call again, which opens it fresh.
- **You'd rather manage Skydive yourself:** turn off **☎︎ > Open and Close Skydive with Calls**.

The helper looks for **Session > Start Voice** or **Stop Voice**. If the labels differ, for example
in another language, start voice manually. To check which action the helper sees without starting
a call, open Skydive, then run `open -n "$HOME/Applications/Phone Call Helper.app" --args --check-voice-menu`.
Look for “Skydive menu diagnostic” in Console.

## Repeated Keychain prompts

- **What they are:** macOS asks before the helper reads its pairing key, and before `codesign`
  uses your certificate.
- **Pairing key:** choose **Always Allow** for the helper. With a signed helper, updates keep that
  answer.
- **Certificate:** choose **Allow**, not Always Allow, for `codesign`.

## The iPhone can't connect

- Both devices must be on the same network, unless you use a relay; see
  [AWAY-FROM-HOME](AWAY-FROM-HOME.md#if-it-doesnt-connect).
- Use the Mac's current IP address (System Settings > Wi-Fi > Details) and port 47900.
- On the iPhone, allow **Local Network** for Call Mac (Settings > Privacy & Security > Local
  Network).
- If you revoked pairing on the Mac, copy the new pairing code to the phone.
- The helper accepts one phone at a time; hang up any other call. If the last call dropped, wait about
  15 seconds and try again.

## Microphone prompt for the helper

The helper never records. It switches off the input side of its audio output, and the ☎︎ menu
shows "Output only: input side off" during a call. If macOS still asks for Microphone access for
the helper, choose **Don't Allow** (the helper doesn't need it), and please report it, with what the menu shows.

## "Error: Keychain error …" in the ☎︎ menu

The helper couldn't read its pairing key, usually because a Keychain prompt was denied or
dismissed. Quit the helper (☎︎ > Quit), open it again, and choose **Always Allow** when macOS asks.
Your pairing isn't lost.

## "Listener failed …" in the ☎︎ menu

The helper couldn't keep listening for the phone, for example because another program uses port
47900. Quit and reopen the helper; if it happens again, see `MACHOST_PORT` in
[INSTALL](INSTALL.md).
