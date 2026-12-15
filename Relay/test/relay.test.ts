import { test } from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { Duplex } from 'node:stream';
import { WebSocket } from 'ws';
import { createRelay, CLOSE } from '../src/relay.ts';

const TOKEN = 'test-token-0123456789';
const MEETING = 'a'.repeat(64);

async function start(extra = {}) {
  const lines: string[] = [];
  const relay = createRelay({ token: TOKEN, pingMs: 60_000, log: (l) => lines.push(l), ...extra });
  relay.server.listen(0, '127.0.0.1');
  await once(relay.server, 'listening');
  const { port } = relay.server.address() as { port: number };
  return { relay, port, lines };
}

function connect(port: number, role: string, { token = TOKEN, meeting = MEETING, version = '1', path = '/meet' } = {}) {
  return new WebSocket(`ws://127.0.0.1:${port}${path}`, {
    headers: { 'X-Relay-Token': token, 'X-Relay-Meeting': meeting, 'X-Relay-Role': role, 'X-Relay-Version': version },
  });
}

function refusedStatus(ws: WebSocket): Promise<number> {
  return new Promise((resolve, reject) => {
    ws.on('unexpected-response', (_req, res) => resolve(res.statusCode ?? 0));
    ws.on('open', () => reject(new Error('should have been refused')));
    ws.on('error', () => {});
  });
}

async function waitFor(check: () => boolean) {
  for (let i = 0; i < 100 && !check(); i++) await new Promise((r) => setTimeout(r, 10));
  assert.ok(check());
}

test('pairs a Mac and a phone and pipes binary both ways', async () => {
  const { relay, port, lines } = await start();
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  await waitFor(() => relay.counts().waiting === 1);
  const joined = once(mac, 'message');
  const phone = connect(port, 'phone');
  await once(phone, 'open');
  const [first, isBinary] = await joined;
  assert.equal(String(first), 'joined');
  assert.equal(isBinary, false);

  const atMac = once(mac, 'message');
  phone.send(Buffer.from([1, 2, 3]));
  assert.deepEqual([...(await atMac)[0]], [1, 2, 3]);
  const atPhone = once(phone, 'message');
  mac.send(Buffer.from([9, 8]));
  assert.deepEqual([...(await atPhone)[0]], [9, 8]);

  const closed = once(mac, 'close');
  phone.close();
  assert.equal((await closed)[0], CLOSE.peerLeft);
  await waitFor(() => relay.counts().calls === 0);
  assert.ok(lines.some((l) => /call ended \(peer left\) after \d+ s, 5 bytes/.test(l)));
  assert.ok(!lines.join('\n').includes(MEETING), 'meeting ID must not be logged');
  await relay.close();
});

test('refuses a wrong or missing token', async () => {
  const { relay, port } = await start();
  assert.equal(await refusedStatus(connect(port, 'mac', { token: 'wrong-token-0123456789' })), 401);
  assert.equal(await refusedStatus(connect(port, 'mac', { token: '' })), 401);
  await relay.close();
});

test('refuses bad meeting, role, version and path', async () => {
  const { relay, port } = await start();
  assert.equal(await refusedStatus(connect(port, 'mac', { meeting: 'xyz' })), 400);
  assert.equal(await refusedStatus(connect(port, 'other')), 400);
  assert.equal(await refusedStatus(connect(port, 'mac', { version: '2' })), 426);
  assert.equal(await refusedStatus(connect(port, 'mac', { path: '/other' })), 404);
  await relay.close();
});

test('refuses a phone when no Mac is waiting', async () => {
  const { relay, port } = await start();
  assert.equal(await refusedStatus(connect(port, 'phone')), 404);
  await relay.close();
});

test('refuses a second phone during a call', async () => {
  const { relay, port } = await start();
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  await waitFor(() => relay.counts().waiting === 1);
  const phone = connect(port, 'phone');
  await once(phone, 'open');
  assert.equal(await refusedStatus(connect(port, 'phone')), 409);
  await relay.close();
});

test('a new waiting Mac replaces the old one', async () => {
  const { relay, port } = await start();
  const old = connect(port, 'mac');
  await once(old, 'open');
  const closed = once(old, 'close');
  const fresh = connect(port, 'mac');
  await once(fresh, 'open');
  assert.equal((await closed)[0], CLOSE.replaced);
  assert.equal(relay.counts().waiting, 1);
  await relay.close();
});

test('limits waiting Macs', async () => {
  const { relay, port } = await start({ maxWaitingMacs: 1 });
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  assert.equal(await refusedStatus(connect(port, 'mac', { meeting: 'b'.repeat(64) })), 503);
  await relay.close();
});

test('ends a call that exceeds the byte cap', async () => {
  const { relay, port } = await start({ maxCallBytes: 10 });
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  await waitFor(() => relay.counts().waiting === 1);
  const phone = connect(port, 'phone');
  await once(phone, 'open');
  const closed = once(phone, 'close');
  phone.send(Buffer.alloc(11));
  assert.equal((await closed)[0], CLOSE.callTooLarge);
  await relay.close();
});

test('closes a connection that sends an oversize message', async () => {
  const { relay, port } = await start({ maxMessageBytes: 100 });
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  const closed = once(mac, 'close');
  mac.send(Buffer.alloc(101));
  assert.equal((await closed)[0], 1009);
  await relay.close();
});

test('ends a call that runs too long', async () => {
  const { relay, port } = await start({ maxCallSeconds: 0.05 });
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  await waitFor(() => relay.counts().waiting === 1);
  const phone = connect(port, 'phone');
  const closed = once(phone, 'close');
  await once(phone, 'open');
  assert.equal((await closed)[0], CLOSE.callTooLong);
  await relay.close();
});

test('answers a health check', async () => {
  const { relay, port } = await start();
  const res = await fetch(`http://127.0.0.1:${port}/healthz`);
  assert.equal(res.status, 200);
  assert.equal(await res.text(), 'ok');
  await relay.close();
});

test('refuses to start without a long enough token', () => {
  assert.throws(() => createRelay({ token: 'short' }));
});

test('survives a refused connection that resets', async () => {
  const { relay } = await start();
  const socket = new Duplex({ read() {}, write(_chunk, _encoding, done) { done(); } });
  relay.server.emit('upgrade', { url: '/meet', headers: {} }, socket, Buffer.alloc(0));
  // Not once(): it would add an error handler of its own and hide a missing one.
  const closed = new Promise((resolve) => socket.on('close', resolve));
  socket.destroy(new Error('ECONNRESET'));
  await closed;
  await relay.close();
});

test('forgets both connections after a call', async () => {
  const { relay, port } = await start();
  const mac = connect(port, 'mac');
  await once(mac, 'open');
  await waitFor(() => relay.counts().waiting === 1);
  const phone = connect(port, 'phone');
  await once(phone, 'open');
  phone.close();
  await once(mac, 'close');
  await waitFor(() => relay.counts().connections === 0);
  await relay.close();
});
