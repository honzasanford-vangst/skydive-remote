# Design

## The problem

ChatGPT Skydive listens to the Mac's microphone and acts on the Mac's screen. It has no API and no
official phone remote. Skydive Remote works around the edges instead: it gives Skydive a microphone
fed by your phone, and shows your phone the Mac's screen.

## The parts

```
 iPhone app ──▶ home network (TCP) ────────────▶ Mac helper ──▶ Phone Mic ──▶ Skydive
            └─▶ your relay (WebSocket, TLS) ──▶      │
            ◀── H.264 video and the Mac's sound ─────┘
```

| Part | Job |
|---|---|
| **Call Mac** (`iOS/PhoneCall`) | Sends your voice, shows the video. Tries the home address first, then the relay. |
| **Phone Call Helper** (`Sources/MacHost`) | Menu bar app. Answers calls, captures the screen, plays your voice into Phone Mic. |
| **Phone Mic** (`Driver/PhoneMic`) | A loopback audio device: whatever is played into it comes out as a microphone. |
| **Relay** (`Relay`) | Optional. Joins the Mac and the phone when they're on different networks. |
| `Sources/CallCore` | The protocol both apps share: framing, pairing, encryption, audio. |
| `Sources/HostPolicy` | The helper's decisions as pure functions, so they can be tested without a Mac's audio, screen or keyboard. |

## A call, step by step

1. The phone connects and both sides prove they hold the pairing key. Nothing else is read or sent
   before that.
2. The helper starts playing the phone's voice into Phone Mic, then makes Phone Mic the Mac's input.
   It saves the previous input first, so a crash can't lose it.
3. The helper opens Skydive directly and selects Start Voice only if the Session menu offers it. Skydive starts after the input
   switch, so it never opens on the Mac's own microphone.
4. ScreenCaptureKit streams the selected display or just Skydive, with audio. If the connection can't keep up,
   sound and video are dropped until it can, so the call stays close to live.
5. When the call ends, the helper asks Skydive to quit and restores the input once it has closed, so
   Skydive doesn't hear the room. Skydive is left alone if the call never used it.

Steps 2 and 3 can each be turned off in the ☎︎ menu. If either fails, the call carries on and the
phone says why.

## Discovery and call recovery

The helper advertises `_skydive-call._tcp` on the LAN. Bonjour carries no credentials.
The phone saves names and routes in preferences, and stores each pairing code and relay token
together in a device-only Keychain item. Existing single-Mac settings migrate on launch.

When a saved Tailscale name and a Bonjour hostname share a first label and port, the phone
checks the server's handshake response using the pairing code. It disconnects before sending
client proof, so the check cannot start a call. Calls still use the saved route.

The iPhone can opt in after the desktop is ready by sending a fresh random key in an encrypted
status frame. It retries only after the helper acknowledges. A framed one-byte resume marker
selects this in-memory key for the normal handshake. The relay meeting ID still uses the long-term
pairing. Resume requires a matching live session, an unlocked desktop and an unexpired deadline.
A retry cannot launch Skydive. Media stops while waiting and the input stays on Phone Mic.
An explicit hang-up, lock or revocation clears recovery. Each endpoint times its own 15-second
window from loss detection, which can happen at different times.

## Encryption and the relay

The same handshake and encryption run over both routes. The relay is a pipe for data it can't read:

- The Mac and the phone meet under an ID derived one way from the pairing key, so the relay never
  learns the key.
- A separate access token keeps strangers off your relay.
- The Mac connects out to the relay. Its own listener stays on the local network.

See [SECURITY.md](../SECURITY.md) for the details.

## Known limits

- **Skydive's keys and app are outside this project's control.** The helper uses Skydive's documented
  shortcuts and finds it by its app identifier. An update to ChatGPT could change either.
- **Voice can't always be confirmed.** Skydive records through the same macOS service the helper uses
  to capture the screen, so during a call the helper usually can't tell whether voice is on.
- **There's a gap of about a second at the start of a call.** Changing the Mac's input makes macOS stop
  audio playback, and the helper restarts it.
- **The Mac must be awake.** A locked desktop has a two-minute unlock window before media starts.
- **Video bitrate varies.** The target is 2.5 Mbps, 1.25 Mbps on expensive paths and 650 kbps during congestion and for 12 seconds afterwards.
