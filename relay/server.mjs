// ChargeKaro static-IP relay.
//
// Some charger networks only accept API calls from IP addresses they have
// whitelisted. Supabase Edge Functions have no fixed IP, so they call this
// small server (run on a machine with a static IP, e.g. AWS Lightsail in
// Mumbai), and it forwards the call to the partner.
//
// Security:
//   * Only POST /v1/forward and GET /health exist.
//   * Every forward must be signed by the Edge Function:
//       x-ck-ts        milliseconds since epoch (must be within 60 s)
//       x-ck-nonce     random, used once (kept 2 minutes)
//       x-ck-signature hex HMAC-SHA256(RELAY_SECRET, `${ts}.${nonce}.${rawBody}`)
//   * Only partners listed in PARTNERS_JSON can be reached, only with GET,
//     only under their base URL. Their API keys live here, never in the request.
//   * Body size, path shape and response size are capped; 60 requests a
//     minute per partner; 5 s upstream timeout.
//
// Environment:
//   PORT            default 8787
//   RELAY_SECRET    long random string, same value as the Supabase secret RELAY_SECRET
//   PARTNERS_JSON   {"tata": {"base": "https://api.partner.example/ocpi/2.2", "headers": {"Authorization": "Token abc"}}}
//   RELAY_DEMO      "true" answers every forward with a fixed sample (no partner call)
//
// No dependencies: Node 20+ only.

import http from 'node:http';
import crypto from 'node:crypto';

const PORT = Number(process.env.PORT ?? 8787);
const SECRET = process.env.RELAY_SECRET ?? '';
const DEMO = process.env.RELAY_DEMO === 'true';
let PARTNERS = {};
try {
  PARTNERS = JSON.parse(process.env.PARTNERS_JSON ?? '{}');
} catch {
  console.error(JSON.stringify({ level: 'error', event: 'bad_partners_json' }));
}

if (SECRET.length < 32) {
  console.error(JSON.stringify({ level: 'error', event: 'relay_secret_too_short', hint: 'RELAY_SECRET must be at least 32 characters' }));
  process.exit(1);
}

const seen = new Map(); // nonce -> expiry
const perPartner = new Map(); // partner -> {window, hits}

export function sign(secret, ts, nonce, body) {
  return crypto.createHmac('sha256', secret).update(`${ts}.${nonce}.${body}`).digest('hex');
}

function safeEqual(a, b) {
  const x = Buffer.from(String(a));
  const y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

function send(res, status, body) {
  const text = JSON.stringify(body);
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(text);
}

function log(event, fields = {}) {
  console.log(JSON.stringify({ at: new Date().toISOString(), event, ...fields }));
}

export function verify(headers, raw, now = Date.now(), secret = SECRET) {
  const ts = Number(headers['x-ck-ts']);
  const nonce = String(headers['x-ck-nonce'] ?? '');
  const sig = String(headers['x-ck-signature'] ?? '');
  if (!Number.isFinite(ts) || Math.abs(now - ts) > 60_000) return 'stale';
  if (!/^[A-Za-z0-9_-]{16,100}$/.test(nonce)) return 'bad_nonce';
  if (!safeEqual(sig, sign(secret, String(headers['x-ck-ts']), nonce, raw))) return 'bad_signature';
  for (const [n, exp] of seen) if (exp < now) seen.delete(n);
  if (seen.has(nonce)) return 'replayed';
  seen.set(nonce, now + 120_000);
  return 'ok';
}

function allowed(partner) {
  const now = Date.now();
  const w = Math.floor(now / 60_000);
  const cur = perPartner.get(partner);
  if (!cur || cur.window !== w) {
    perPartner.set(partner, { window: w, hits: 1 });
    return true;
  }
  cur.hits++;
  return cur.hits <= 60;
}

const DEMO_ANSWER = {
  evses: [
    { evse_id: 'DEMO*1', status: 'AVAILABLE', connectors: [{ standard: 'IEC_62196_T2_COMBO', max_electric_power: 60000 }] },
    { evse_id: 'DEMO*2', status: 'CHARGING', connectors: [{ standard: 'IEC_62196_T2', max_electric_power: 7400 }] },
  ],
};

async function forward(req, res) {
  const chunks = [];
  let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > 8 * 1024) return send(res, 413, { error: 'too_large' });
    chunks.push(c);
  }
  const raw = Buffer.concat(chunks).toString('utf8');
  const check = verify(req.headers, raw);
  if (check !== 'ok') {
    log('refused', { reason: check, ip: req.socket.remoteAddress });
    return send(res, 401, { error: check });
  }
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return send(res, 400, { error: 'invalid_json' });
  }
  const { partner, method, path } = body ?? {};
  if (method !== 'GET' || typeof path !== 'string' || !/^\/[A-Za-z0-9/_.%-]{1,200}$/.test(path) || path.includes('..')) {
    return send(res, 422, { error: 'invalid_request' });
  }
  if (DEMO) return send(res, 200, { status: 200, body: DEMO_ANSWER, demo: true });
  const cfg = PARTNERS[partner];
  if (!cfg || typeof cfg.base !== 'string' || !cfg.base.startsWith('https://')) return send(res, 404, { error: 'unknown_partner' });
  if (!allowed(partner)) return send(res, 429, { error: 'rate_limited' });
  const started = Date.now();
  try {
    const up = await fetch(cfg.base.replace(/\/+$/, '') + path, {
      method: 'GET',
      headers: { Accept: 'application/json', ...(cfg.headers ?? {}) },
      signal: AbortSignal.timeout(5000),
      redirect: 'error',
    });
    const text = await up.text();
    if (text.length > 512 * 1024) return send(res, 502, { error: 'upstream_too_large' });
    let parsed = null;
    try {
      parsed = JSON.parse(text);
    } catch { /* not JSON */ }
    log('forwarded', { partner, status: up.status, ms: Date.now() - started });
    return send(res, 200, { status: up.status, body: parsed });
  } catch (err) {
    log('upstream_failed', { partner, error: String(err).slice(0, 200) });
    return send(res, 502, { error: 'upstream_failed' });
  }
}

export const server = http.createServer((req, res) => {
  if (req.method === 'GET' && req.url === '/health') return send(res, 200, { ok: true, demo: DEMO, partners: Object.keys(PARTNERS).length });
  if (req.method === 'POST' && req.url === '/v1/forward') {
    forward(req, res).catch((err) => {
      log('crashed', { error: String(err).slice(0, 200) });
      send(res, 500, { error: 'internal_error' });
    });
    return;
  }
  send(res, 404, { error: 'not_found' });
});

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  server.listen(PORT, () => log('listening', { port: PORT, demo: DEMO }));
}
