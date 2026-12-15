// Skydive Remote relay: pairs one Mac and one iPhone per meeting and copies their binary
// WebSocket messages both ways. The call inside is end-to-end encrypted by the apps, so the relay
// only ever handles ciphertext. It logs counts and durations only: no meeting IDs, addresses,
// tokens or content.

import http from 'node:http';
import { timingSafeEqual } from 'node:crypto';
import { WebSocketServer, WebSocket } from 'ws';

export type RelayOptions = {
  token: string;
  maxMessageBytes?: number;   // one WebSocket message (one framed call blob)
  maxCallBytes?: number;      // total per call, both directions
  maxCallSeconds?: number;
  maxWaitingMacs?: number;
  maxBufferedBytes?: number;  // unsent bytes to a slow side before the call is ended
  pingMs?: number;
  log?: (line: string) => void;
};

export const CLOSE = {
  replaced: 4000,
  peerLeft: 4001,
  callTooLarge: 4002,
  tooSlow: 4003,
  callTooLong: 4004,
} as const;

const MEETING = /^[0-9a-f]{64}$/;

type Peer = WebSocket & { alive?: boolean };
type Call = { mac: Peer; phone: Peer; bytes: number; started: number; timer: NodeJS.Timeout; ended: boolean };

function sameSecret(given: string | undefined, expected: string): boolean {
  if (typeof given !== 'string') return false;
  const a = Buffer.from(given);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

function refuse(socket: import('node:stream').Duplex, status: number, text: string) {
  socket.once('finish', () => socket.destroy()); // don't wait for the other side to close
  socket.end(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
}

export function createRelay(options: RelayOptions) {
  const o = {
    maxMessageBytes: 4 * 1024 * 1024 + 64,
    maxCallBytes: 8 * 1024 * 1024 * 1024,
    maxCallSeconds: 4 * 60 * 60,
    maxWaitingMacs: 20,
    maxBufferedBytes: 16 * 1024 * 1024,
    pingMs: 20_000,
    log: (line: string) => console.log(line),
    ...options,
  };
  if (!o.token || o.token.length < 16) throw new Error('RELAY_TOKEN must be at least 16 characters');

  const waiting = new Map<string, Peer>();
  const calls = new Map<string, Call>();
  const wss = new WebSocketServer({ noServer: true, maxPayload: o.maxMessageBytes, perMessageDeflate: false });

  const server = http.createServer((req, res) => {
    if (req.method === 'GET' && (req.url === '/' || req.url === '/healthz')) {
      res.writeHead(200, { 'content-type': 'text/plain' }).end('ok');
    } else {
      res.writeHead(404).end();
    }
  });

  server.on('upgrade', (req, socket, head) => {
    // Node stops handling errors on an upgraded socket. Unhandled, a reset connection would crash
    // the relay.
    socket.on('error', () => socket.destroy());
    const header = (name: string) => {
      const value = req.headers[name.toLowerCase()];
      return Array.isArray(value) ? value[0] : value;
    };
    const path = (req.url ?? '').split('?')[0];
    if (path !== '/meet') return refuse(socket, 404, 'Not Found');
    if (!sameSecret(header('x-relay-token'), o.token)) { o.log('refused: bad token'); return refuse(socket, 401, 'Unauthorized'); }
    if (header('x-relay-version') !== '1') return refuse(socket, 426, 'Upgrade Required');
    const meeting = header('x-relay-meeting') ?? '';
    const role = header('x-relay-role');
    if (!MEETING.test(meeting) || (role !== 'mac' && role !== 'phone')) return refuse(socket, 400, 'Bad Request');

    if (role === 'phone') {
      if (calls.has(meeting)) { o.log('refused: call already in progress'); return refuse(socket, 409, 'Conflict'); }
      if (!waiting.has(meeting)) { o.log('refused: Mac not waiting'); return refuse(socket, 404, 'Mac Not Waiting'); }
    } else if (!waiting.has(meeting) && waiting.size >= o.maxWaitingMacs) {
      o.log('refused: too many waiting Macs');
      return refuse(socket, 503, 'Busy');
    }

    wss.handleUpgrade(req, socket, head, (ws: Peer) => {
      ws.alive = true;
      ws.on('pong', () => { ws.alive = true; });
      ws.on('error', () => ws.terminate());
      if (role === 'mac') addMac(meeting, ws); else joinPhone(meeting, ws);
    });
  });

  function addMac(meeting: string, ws: Peer) {
    const previous = waiting.get(meeting);
    if (previous) previous.close(CLOSE.replaced, 'replaced');
    waiting.set(meeting, ws);
    ws.on('close', () => { if (waiting.get(meeting) === ws) waiting.delete(meeting); });
  }

  function joinPhone(meeting: string, phone: Peer) {
    const mac = waiting.get(meeting);
    if (!mac || mac.readyState !== WebSocket.OPEN) { phone.close(CLOSE.peerLeft, 'mac gone'); return; }
    waiting.delete(meeting);
    const call: Call = {
      mac, phone, bytes: 0, started: Date.now(), ended: false,
      timer: setTimeout(() => end(meeting, call, CLOSE.callTooLong, 'call too long'), o.maxCallSeconds * 1000),
    };
    calls.set(meeting, call);
    o.log('call started');
    mac.send('joined');
    pipe(meeting, call, mac, phone);
    pipe(meeting, call, phone, mac);
  }

  function pipe(meeting: string, call: Call, from: Peer, to: Peer) {
    from.on('message', (data: Buffer, isBinary: boolean) => {
      if (!isBinary || call.ended) return;
      call.bytes += data.length;
      if (call.bytes > o.maxCallBytes) return end(meeting, call, CLOSE.callTooLarge, 'call too large');
      if (to.bufferedAmount > o.maxBufferedBytes) return end(meeting, call, CLOSE.tooSlow, 'too slow');
      to.send(data, { binary: true });
    });
    from.on('close', () => end(meeting, call, CLOSE.peerLeft, 'peer left'));
    from.on('error', () => end(meeting, call, CLOSE.peerLeft, 'peer error'));
  }

  function end(meeting: string, call: Call, code: number, reason: string) {
    if (call.ended) return;
    call.ended = true;
    clearTimeout(call.timer);
    if (calls.get(meeting) === call) calls.delete(meeting);
    for (const ws of [call.mac, call.phone]) {
      if (ws.readyState === WebSocket.OPEN) ws.close(code, reason); else ws.terminate();
    }
    o.log(`call ended (${reason}) after ${Math.round((Date.now() - call.started) / 1000)} s, ${call.bytes} bytes`);
  }

  const heartbeat = setInterval(() => {
    for (const ws of wss.clients as Set<Peer>) {
      if (ws.alive === false) { ws.terminate(); continue; }
      ws.alive = false;
      ws.ping();
    }
  }, o.pingMs);

  return {
    server,
    counts: () => ({ waiting: waiting.size, calls: calls.size, connections: wss.clients.size }),
    close: () => new Promise<void>((resolve) => {
      clearInterval(heartbeat);
      for (const ws of wss.clients) ws.terminate();
      server.close(() => resolve());
    }),
  };
}
