# Calls from away from home

At home, the iPhone connects straight to your Mac. Anywhere else, both connect to a small **relay**
that you host, and it passes the call between them. You don't need a VPN or any router changes.

The relay only handles encrypted data: it can't see or hear your calls. There's no shared public relay,
so you run your own.

## 1. Host the relay

The relay is a small Node.js service in [`Relay/`](../Relay) with a Dockerfile. Any host that runs
containers and supports WebSockets over HTTPS will do.

| Setting | Value |
|---|---|
| `RELAY_TOKEN` | A secret of 16 or more letters and digits. Anyone without it is refused. |
| `PORT` | Optional; 8080 by default. |
| Health check | `/healthz` |

Make a token and keep it somewhere safe, such as a password manager:

```bash
openssl rand -hex 24
```

**Example: Railway.** With the [Railway CLI](https://docs.railway.com/guides/cli) signed in:

```bash
cd Relay
railway init
railway add --service relay --variables "RELAY_TOKEN=<your token>"
railway up --service relay
railway domain --service relay --port 8080
```

The last command prints the relay's address. Opening it in a browser should show `ok`.

Run a single instance. The Mac and the phone must reach the same one to find each other.

## 2. Set up the Mac

1. Choose **☎︎ > Set Up Relay…** and enter the relay's address and token.
2. Check that **☎︎ > Away Calls (through your relay)** is ticked. The menu should say **Away calls:
   ready (waiting on the relay)**.

The Mac has to stay awake and unlocked while you're out.

## 3. Set up the iPhone

In **Call Mac**, tap the gear, fill in **Away from home** with the same address and token, and tap **Save**. The app
tries your home address for 4 seconds before using the relay. You can leave the home address empty to
always use the relay.

## Limits

By default, a call through the relay ends after 4 hours or 8 GB. Video uses about 1 GB an hour, which
counts towards your cellular plan and your host's bandwidth.

## If it doesn't connect

| What you see | What to do |
|---|---|
| Mac menu: "Away calls: … retrying" | Check the address and token in **Set Up Relay…**, and that the relay's address shows `ok` in a browser. |
| Phone: "The Mac didn't answer through the relay" | Check that the Mac is awake, online, and has **Away Calls** on. |
| It worked until you revoked the pairing | Copy the new pairing code to the phone. |

To stop using the relay, turn off **Away Calls**. To shut strangers out if the token leaks, change
`RELAY_TOKEN` on your host, then update both apps.
