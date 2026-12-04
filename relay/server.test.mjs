// node --test relay/server.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';

process.env.RELAY_SECRET = 'x'.repeat(40);
process.env.RELAY_DEMO = 'true';
const { server, sign, verify } = await import('./server.mjs');

test('verify accepts a fresh signed request once', () => {
  const secret = 'x'.repeat(40);
  const ts = String(Date.now());
  const nonce = 'abcdefghijklmnop1234';
  const raw = '{"a":1}';
  const h = { 'x-ck-ts': ts, 'x-ck-nonce': nonce, 'x-ck-signature': sign(secret, ts, nonce, raw) };
  assert.equal(verify(h, raw, Date.now(), secret), 'ok');
  assert.equal(verify(h, raw, Date.now(), secret), 'replayed');
  assert.equal(verify({ ...h, 'x-ck-nonce': 'zzzzzzzzzzzzzzzz9999' }, raw, Date.now(), secret), 'bad_signature');
  assert.equal(verify(h, raw, Date.now() + 120_000, secret), 'stale');
});

test('forward needs a signature and answers the demo sample', async () => {
  await new Promise((r) => server.listen(0, r));
  const { port } = server.address();
  const url = `http://127.0.0.1:${port}/v1/forward`;
  const raw = JSON.stringify({ partner: 'any', method: 'GET', path: '/locations/1' });
  const bad = await fetch(url, { method: 'POST', body: raw });
  assert.equal(bad.status, 401);
  const ts = String(Date.now());
  const nonce = 'qrstuvwxyzabcdef5678';
  const ok = await fetch(url, {
    method: 'POST', body: raw,
    headers: { 'x-ck-ts': ts, 'x-ck-nonce': nonce, 'x-ck-signature': sign(process.env.RELAY_SECRET, ts, nonce, raw) },
  });
  assert.equal(ok.status, 200);
  assert.equal((await ok.json()).body.evses.length, 2);
  const health = await (await fetch(`http://127.0.0.1:${port}/health`)).json();
  assert.equal(health.ok, true);
  server.close();
});
