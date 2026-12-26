# Skydive Remote security

This project lets a phone see your Mac's screen and speak to an AI agent that controls the Mac,
so it's built to be private by default. This page explains how;
[docs/DESIGN.md](docs/DESIGN.md) covers how the parts fit together.

## How the connection is protected

- **Pairing:**
  - The Mac helper creates a random 256-bit pairing key on first launch and keeps it in your
    login Keychain (`phone-desktop-assistant` / `pairing-key`).
  - The QR code includes the pairing secret, local host name and port. Keep it out of photos
    and screen shares. It disappears after 60 seconds but the key remains valid until revoked.
    Bonjour advertises the service on the local network without a pairing secret.
  - You can copy it to the iPhone manually. **☎︎ > Copy Pairing Code** puts it on the clipboard and clears it
    after 60 seconds.
  - The iPhone keeps each saved Mac's pairing code and relay token in its device-only Keychain.
    Forgetting a Mac removes its local profile. Revoke pairing on the Mac to invalidate copies.
  - Optional reconnect keeps the managed Skydive session open for up to 15 seconds after loss
    detection. Media pauses. A temporary key exchanged inside the call authenticates retries.
- **Every call:**
  - Both sides derive fresh session keys from the pairing key and random values (HKDF-SHA256).
  - Each side proves it holds the key before any media flows.
  - Everything after that is encrypted and authenticated (ChaChaPoly), with per-direction message
    counters, so replayed or altered messages are rejected.
- **Revoking:** **☎︎ > Revoke Pairing** makes a new key at once, ends any call, and makes the old
  code useless.
- **Who can connect:**
  - The helper listens on TCP port 47900 and accepts only local-network peers. Allowed:
    - private IPv4 ranges, link-local and loopback;
    - CGNAT 100.64/10, which some VPNs use;
    - the matching IPv6 ranges.
  - It accepts only one phone at a time, and limits half-finished handshakes.
  - The listener isn't exposed to the internet unless you set up port forwarding yourself.

## Calls through a relay

Away calls are off until you set up [your own relay](docs/AWAY-FROM-HOME.md). The Mac then keeps one
outgoing connection to it.

- **The relay can't read or change calls.** The handshake and encryption above run end to end inside the
  connection. Altered data ends the call.
- **It can't learn the pairing key.** Your devices meet under an ID derived one way from the key, and
  revoking the pairing changes it.
- **It does see** that two devices connected, when, from which IP addresses, and how much data passed.
  It logs only events, durations and byte counts; your hosting provider may log more.
- **Only your devices can use it.** Every connection needs your access token, which each device keeps in
  its Keychain. Knowing the token alone isn't enough to call your Mac.

**No forward secrecy:** each call's keys come from the pairing key. Someone who recorded your calls'
encrypted traffic and later got the pairing code could decrypt those recordings, even after you revoke
it.

## What the Mac helper can and can't do

- **It can:**
  - capture the screen and system audio, and send them only to the paired phone during a call;
  - play the phone's voice into the Phone Mic device;
  - switch the Mac's input to Phone Mic during a call, and back afterwards;
  - quit Skydive when a call starts (to open it fresh) and when it ends;
  - open Skydive directly and use Accessibility to choose Start Voice while it is in front.
- **It can't, and doesn't:**
  - record the Mac's microphone;
  - move the mouse or type text;
  - let the phone press keys. The phone can only send your voice, short status messages and a hang-up;
  - send anything anywhere but your paired phone, directly or through your own relay.
- **Logging:** the helper writes to the macOS log, under subsystem
  `local.phone-desktop-assistant`. It logs only fixed messages, counts and numeric error codes:
  - never audio, screen content, pairing codes, addresses, or text sent by the phone;
  - never raw system error descriptions.

## Things to know

- **Anyone with the pairing code can call your Mac** if they're on your network or have your relay's
  token. Treat it like
  a password, and revoke it if it might have leaked.
- **Skydive acts on the Mac with your permissions.** A call lets you direct it remotely; it
  doesn't limit what Skydive itself may do. Keep the Mac somewhere only you can reach while it's
  unlocked.
- **Signing:**
  - The install script signs the helper with your own Apple Development certificate, so macOS
    ties its permissions to your team and the app's identifier.
  - Without a certificate the helper is ad-hoc signed, and macOS asks for permissions again
    after every update.
- **The Phone Mic driver** is a standard Core Audio plug-in, installed in
  `/Library/Audio/Plug-Ins/HAL`. It only loops audio from its output to its input.

## Reporting a problem

Please contact the repository owner privately, rather than filing a public issue.
