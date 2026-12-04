import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { HttpError } from '../_shared/http.ts';
import { checkReplay, corsFor, originAllowed, type SecurityPort, sendAlert, withOtpGuard } from '../_shared/security.ts';
import { withCors } from '../_shared/log.ts';
import { handleLogin, type LoginDeps } from '../secure-login/handler.ts';
import { handleIntegrity } from '../app-integrity/handler.ts';
import { fromPartner, handleAvailability, signRelay } from '../connector-availability/handler.ts';

const netlify = 'https://graceful-gumption-d2177a.netlify.app';
const env = (vars: Record<string, string>) => (n: string) => vars[n];

function fakeDb(answers: Record<string, unknown> = {}) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const db: SecurityPort = {
    rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      calls.push({ fn, args });
      const a = answers[fn];
      return Promise.resolve((typeof a === 'function' ? a(args) : a) as T);
    },
  };
  return { db, calls };
}

Deno.test('CORS: only the Netlify admin site (and localhost) by default; the list is configurable', () => {
  assert(originAllowed(null, env({})));
  assert(originAllowed(netlify, env({})));
  assert(originAllowed('http://localhost:5173', env({})));
  assert(!originAllowed('http://localhost:5173', env({ CORS_ALLOW_LOCALHOST: 'false' })));
  assert(!originAllowed('https://evil.example', env({})));
  assert(originAllowed('https://chargekaro.in', env({ CORS_ALLOWED_ORIGINS: `${netlify}, https://chargekaro.in` })));
  assert(!originAllowed('https://evil.example', env({ CORS_ALLOWED_ORIGINS: '*' })), 'a wildcard is ignored');
  const req = new Request('https://x', { headers: { Origin: netlify } });
  assertEquals(corsFor(req, env({}))['Access-Control-Allow-Origin'], netlify);
  assertEquals(corsFor(new Request('https://x', { headers: { Origin: 'https://evil.example' } }), env({}))['Access-Control-Allow-Origin'], undefined);
});

Deno.test('withCors refuses unknown browser origins before the handler runs', async () => {
  let ran = 0;
  const h = withCors(() => {
    ran++;
    return Promise.resolve(new Response('{}'));
  });
  assertEquals((await h(new Request('https://x', { method: 'POST', headers: { Origin: 'https://evil.example' } }))).status, 403);
  assertEquals(ran, 0);
  const ok = await h(new Request('https://x', { method: 'POST', headers: { Origin: netlify } }));
  assertEquals(ok.headers.get('Access-Control-Allow-Origin'), netlify);
  assertEquals((await h(new Request('https://x', { method: 'POST' }))).status, 200, 'mobile apps send no Origin');
});

Deno.test('replay protection: logs by default, refuses when enforced', async () => {
  const { db, calls } = fakeDb({ security_claim_nonce: true, security_record_event: null });
  const now = 1_800_000_000_000;
  const fresh = new Request('https://x', { headers: { 'x-ck-nonce': 'n'.repeat(20), 'x-ck-ts': String(now) } });
  assertEquals(await checkReplay(fresh, 'payments', { db, now, env: env({}) }), 'ok');
  const old = new Request('https://x', { headers: { 'x-ck-nonce': 'm'.repeat(20), 'x-ck-ts': String(now - 10 * 60_000) } });
  assertEquals(await checkReplay(old, 'payments', { db, now, env: env({}) }), 'stale');
  assertEquals(await checkReplay(new Request('https://x'), 'payments', { db, now, env: env({}) }), 'missing');
  await assertRejects(() => checkReplay(old, 'payments', { db, now, env: env({ REPLAY_PROTECTION: 'enforce' }) }), HttpError, 'expired');
  const replay = fakeDb({ security_claim_nonce: false, security_record_event: null });
  assertEquals(await checkReplay(fresh, 'payments', { db: replay.db, now, env: env({}) }), 'replayed');
  assert(calls.some((c) => c.fn === 'security_record_event' && c.args.p_kind === 'replay.stale'));
});

Deno.test('OTP guard: blocked numbers are refused, bombing is logged, captcha after 3 sends when configured', async () => {
  const ok = () => Promise.resolve(new Response(JSON.stringify({ sent: true })));
  const blocked = fakeDb({ security_check_blocks: { blocked: true, kind: 'phone' } });
  const req = new Request('https://x', { method: 'POST', headers: { 'cf-connecting-ip': '1.2.3.4' } });
  await assertRejects(() => withOtpGuard('phone', ok, { db: blocked.db, env: env({}) })(req, { action: 'send', phone: '+919876543210' }), HttpError, 'blocked');

  const soft = fakeDb({ security_check_blocks: { blocked: false }, security_rate_limit: false, security_record_event: null });
  await assertRejects(
    () => withOtpGuard('phone', ok, { db: soft.db, env: env({ CAPTCHA_SECRET: 's' }), fetchFn: () => Promise.resolve(new Response('{"success":false}')) })(
      req, { action: 'send', phone: '+919876543210' }),
    HttpError, 'robot',
  );
  const passed = await withOtpGuard('phone', ok, {
    db: soft.db, env: env({ CAPTCHA_SECRET: 's' }), fetchFn: () => Promise.resolve(new Response('{"success":true}')),
  })(req, { action: 'send', phone: '+919876543210', captcha_token: 'token-123456789' });
  assertEquals(passed.status, 200);

  const limited = fakeDb({ security_check_blocks: { blocked: false }, security_rate_limit: true, security_record_event: null });
  const bombed = () => Promise.resolve(new Response(JSON.stringify({ error: 'otp_rate_limited' }), { status: 429 }));
  await withOtpGuard('phone', bombed, { db: limited.db, env: env({}) })(req, { action: 'send', phone: '+919876543210' });
  assert(limited.calls.some((c) => c.fn === 'security_record_event' && c.args.p_kind === 'otp.bombing'));
});

function loginDeps(over: Partial<LoginDeps> = {}) {
  const alerts: { subject: string; alsoTo?: string | null }[] = [];
  const deps: LoginDeps = {
    ip: '9.9.9.9',
    checkBlocks: () => Promise.resolve({ blocked: false }),
    rateLimitOk: () => Promise.resolve(true),
    signIn: (_e, p) => Promise.resolve(p === 'right' ? { access_token: 'a', refresh_token: 'r', expires_in: 3600, user: { id: 'u1' } } : null),
    recordAttempt: () => Promise.resolve({}),
    isUserBlocked: () => Promise.resolve(false),
    alert: (subject, _l, alsoTo) => {
      alerts.push({ subject, alsoTo });
      return Promise.resolve();
    },
    ...over,
  };
  return { deps, alerts };
}

Deno.test('secure login: wrong password, lockout alert, new device alert, blocked', async () => {
  const body = { email: 'Owner@Example.com', password: 'wrong', app: 'business', device_id: 'dev-1234' };
  const a = loginDeps();
  await assertRejects(() => handleLogin(body, a.deps), HttpError, 'Wrong email or password');

  const locked = loginDeps({ recordAttempt: () => Promise.resolve({ locked: true }) });
  await assertRejects(() => handleLogin(body, locked.deps), HttpError, '15 minutes');
  assertEquals(locked.alerts[0].alsoTo, 'owner@example.com');

  const fresh = loginDeps({ recordAttempt: (x) => Promise.resolve({ new_device: x.success }) });
  const s = await handleLogin({ ...body, password: 'right' }, fresh.deps);
  assertEquals(s.access_token, 'a');
  assert(fresh.alerts[0].subject.includes('New device'));

  const isLocked = loginDeps({ checkBlocks: () => Promise.resolve({ blocked: true, kind: 'email' }) });
  await assertRejects(() => handleLogin({ ...body, password: 'right' }, isLocked.deps), HttpError, '15 minutes');
  await assertRejects(() => handleLogin({ ...body, app: 'retail' }, a.deps), HttpError, 'Enter your email');
});

Deno.test('alerts go to SECURITY_ALERT_EMAIL and the user, and never throw', async () => {
  const sent: string[] = [];
  const sender = { channel: 'email' as const, send: (m: { to: string }) => (sent.push(m.to), Promise.resolve('id')) };
  const n = await sendAlert('x', ['line'], { alsoTo: 'user@example.com', env: env({ SECURITY_ALERT_EMAIL: 'chargeKaroo@gmail.com' }), sender });
  assertEquals(n, 2);
  assertEquals(sent, ['chargekaroo@gmail.com', 'user@example.com']);
  assertEquals(await sendAlert('x', ['line'], { env: env({}), sender: null }), 0);
});

Deno.test('app integrity is log only', async () => {
  const events: string[] = [];
  const out = await handleIntegrity({ app: 'retail', rooted: true, root_signals: ['su_binary'], integrity_token: 't'.repeat(40) }, {
    packages: { retail: 'in.chargekaro.app' },
    decode: () => Promise.resolve({ appIntegrity: { appRecognitionVerdict: 'UNRECOGNIZED_VERSION' }, deviceIntegrity: { deviceRecognitionVerdict: [] } }),
    record: (e) => (events.push(e.kind), Promise.resolve()),
  });
  assertEquals(out.ok, true);
  assertEquals(out.integrity, 'failed');
  assertEquals(events, ['device.rooted', 'device.integrity_failed']);
});

Deno.test('connector availability: demo from our data, relay when live, fallback on errors', async () => {
  const station = {
    points_detail: [{ id: 'p1', code: 'DC1', operational_status: 'in_use', connectors: [{ type: 'ccs2', max_power_kw: 60 }] }],
  };
  const id = '6f1c0f7e-6f43-4d3c-9d8e-1a2b3c4d5e6f';
  const base = { station: () => Promise.resolve(station), partnerFor: () => ({ partner: 'tata', location_id: 'L1' }) };
  const demo = await handleAvailability({ station_id: id }, { ...base, mode: 'demo' });
  assertEquals([demo.source, demo.connectors[0].status], ['demo', 'in_use']);
  const live = await handleAvailability({ station_id: id }, {
    ...base, mode: 'live',
    relay: () => Promise.resolve({ evses: [{ evse_id: 'E1', status: 'AVAILABLE', connectors: [{ standard: 'IEC_62196_T2_COMBO', max_electric_power: 50000 }] }] }),
  });
  assertEquals([live.source, live.connectors[0].status, live.connectors[0].max_power_kw], ['relay', 'available', 50]);
  const down = await handleAvailability({ station_id: id }, { ...base, mode: 'live', relay: () => Promise.reject(new Error('x')) });
  assertEquals(down.source, 'fallback');
  assertEquals(fromPartner({ nope: 1 }), []);
  assertEquals((await signRelay('k', '1', 'n', 'b')).length, 64);
});
