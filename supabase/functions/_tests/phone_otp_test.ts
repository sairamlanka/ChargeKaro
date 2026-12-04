import { assert, assertEquals, assertNotEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { HttpError } from '../_shared/http.ts';
import {
  dispatchCustomerMessages,
  checkMsg91Key,
  DemoMsg91SmsSender,
  maskPhone,
  type MessageSender,
  type MessagingDirectory,
  channelEnabled,
  messagingMode,
  whatsappFallbackWithoutOptIn,
  Msg91SmsSender,
  type OutgoingMessage,
  PermanentSendError,
  sendersFromEnv,
  WhatsAppSender,
  whatsappTemplateFor,
} from '../_shared/messaging.ts';
import type { Db } from '../_shared/db.ts';
import {
  codeMatches,
  decryptCode,
  encryptCode,
  enforceLimits,
  fallbackDecision,
  generateCode,
  handle,
  hashCode,
  isIndianMobile,
  type OtpDeps,
  type OtpRow,
  type OtpStore,
  toE164,
} from '../phone-otp/handler.ts';
import { handleWebhook, hmacSha256Hex, signatureValid, statusesFrom } from '../whatsapp-webhook/handler.ts';

const PHONE = '+919876543210';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

class MemoryStore implements OtpStore {
  rows: (OtpRow & { ip_hash: string | null; device_hash: string | null; [k: string]: unknown })[] = [];
  latest(phone: string) {
    const r = this.rows.filter((x) => x.phone === phone).sort((a, b) => b.created_at.localeCompare(a.created_at))[0];
    return Promise.resolve(r ? { ...r } : null);
  }
  byId(id: string) {
    const r = this.rows.find((x) => x.id === id);
    return Promise.resolve(r ? { ...r } : null);
  }
  countForPhone(phone: string, since: Date) {
    return Promise.resolve(this.rows.filter((x) => x.phone === phone && new Date(x.created_at) >= since).length);
  }
  countForClient(column: 'ip_hash' | 'device_hash', hash: string, since: Date) {
    return Promise.resolve(this.rows.filter((x) => x[column] === hash && new Date(x.created_at) >= since).length);
  }
  insert(row: Parameters<OtpStore['insert']>[0]) {
    const id = crypto.randomUUID();
    this.rows.push({ ...row, id, attempts: 0, channel_sent: [], used_at: null, cancelled_at: null, sms_resent_at: null });
    return Promise.resolve(id);
  }
  update(id: string, fields: Record<string, unknown>) {
    Object.assign(this.rows.find((x) => x.id === id)!, fields);
    return Promise.resolve();
  }
  cancelActive(phone: string) {
    for (const r of this.rows) if (r.phone === phone && !r.used_at && !r.cancelled_at) r.cancelled_at = 'x';
    return Promise.resolve();
  }
  registerFailure(id: string) {
    const r = this.rows.find((x) => x.id === id)!;
    r.attempts++;
    if (r.attempts >= 5) r.cancelled_at = 'x';
    return Promise.resolve(r.attempts);
  }
  markUsed(id: string) {
    const r = this.rows.find((x) => x.id === id)!;
    if (r.used_at || r.cancelled_at) return Promise.resolve(false);
    r.used_at = 'now';
    r.code_enc = null;
    return Promise.resolve(true);
  }
}

function recorder(channel: 'whatsapp' | 'sms', fail = false) {
  const sent: OutgoingMessage[] = [];
  const sender: MessageSender = {
    channel,
    send(m) {
      if (fail) return Promise.reject(new PermanentSendError(`${channel}_131026`));
      sent.push(m);
      return Promise.resolve(`${channel}-${sent.length}`);
    },
  };
  return { sender, sent };
}

const testNumbers = new Set([PHONE, '+15551234567']);
const dir: MessagingDirectory = {
  isTestNumber: (p) => Promise.resolve(testNumbers.has(p)),
  logDev: () => Promise.resolve(),
};

function setup(over: Partial<OtpDeps> = {}, opts: { waFails?: boolean } = {}) {
  let clock = new Date('2026-11-14T10:00:00Z');
  const store = new MemoryStore();
  const wa = recorder('whatsapp', opts.waFails);
  const sms = recorder('sms');
  const signIns: string[] = [];
  const deps: OtpDeps = {
    store,
    dir,
    mode: 'live',
    whatsapp: wa.sender,
    sms: sms.sender,
    secret: 'test-secret',
    now: () => clock,
    client: { ip: '10.0.0.1', device: 'dev-1' },
    // Most tests: an opted-in customer (WhatsApp first).
    optedIn: () => Promise.resolve(true),
    auth: {
      userIdForPhone: () => Promise.resolve(null),
      accountKind: () => Promise.resolve('customer'),
      createUser: () => Promise.resolve('user-1'),
      setPassword: () => Promise.resolve(),
      signIn: (phone) => {
        signIns.push(phone);
        return Promise.resolve({ access_token: 'a', refresh_token: 'r', user_id: 'user-1' });
      },
    },
    ...over,
  };
  const advance = (seconds: number) => (clock = new Date(clock.getTime() + seconds * 1000));
  const lastCode = (from: OutgoingMessage[] = wa.sent.length ? wa.sent : sms.sent) => from[from.length - 1].vars!.otp;
  return { deps, store, wa, sms, signIns, advance, lastCode };
}

async function rejectsWith(p: Promise<unknown>, code: string, status?: number) {
  const err = await assertRejects(() => p, HttpError);
  assertEquals(err.code, code);
  if (status) assertEquals(err.status, status);
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Deno.test('phone numbers: only +91 mobiles starting 6-9', () => {
  assertEquals(toE164('98765 43210'), PHONE);
  assertEquals(toE164('+91 98765-43210'), PHONE);
  assertEquals(toE164('919876543210'), PHONE);
  assertEquals(toE164('12345'), null);
  assert(isIndianMobile(PHONE));
  assert(!isIndianMobile('+915876543210'));
  assert(!isIndianMobile('+15551234567'));
  assertEquals(maskPhone(PHONE), '+91******3210');
});

Deno.test('codes are 6 random digits, stored as salted hashes and encrypted copies', async () => {
  const codes = new Set(Array.from({ length: 50 }, generateCode));
  assert([...codes].every((c) => /^\d{6}$/.test(c)));
  assert(codes.size > 40);
  const h1 = await hashCode('123456', 'salt-a');
  const h2 = await hashCode('123456', 'salt-b');
  assertNotEquals(h1, h2, 'salt changes the hash');
  assert(!h1.includes('123456'));
  assert(await codeMatches('123456', { code_hash: h1, salt: 'salt-a' }));
  assert(!(await codeMatches('123457', { code_hash: h1, salt: 'salt-a' })));
  const enc = await encryptCode('654321', 'k');
  assert(!enc.includes('654321'));
  assertEquals(await decryptCode(enc, 'k'), '654321');
  await assertRejects(() => decryptCode(enc, 'other-key'));
});

Deno.test('fallback decision: SMS at once unless WhatsApp accepted the message', () => {
  assertEquals(fallbackDecision({ configured: true, sent: true }), 'wait');
  assertEquals(fallbackDecision({ configured: true, sent: false }), 'sms_now');
  assertEquals(fallbackDecision({ configured: false, sent: false }), 'sms_now');
});

Deno.test('rate limits: 1 per 60 s, 5 per hour, 10 per day, 10 per client per hour', () => {
  const now = new Date('2026-11-14T10:00:00Z');
  const row = { created_at: new Date(now.getTime() - 30_000).toISOString() } as OtpRow;
  const ok = { latest: null, perHour: 0, perDay: 0, clientPerHour: 0 };
  enforceLimits(ok, now);
  assertEquals(assertThrowsCode(() => enforceLimits({ ...ok, latest: row }, now)), 'otp_wait');
  assertEquals(assertThrowsCode(() => enforceLimits({ ...ok, perHour: 5 }, now)), 'otp_rate_limited');
  assertEquals(assertThrowsCode(() => enforceLimits({ ...ok, perDay: 10 }, now)), 'otp_rate_limited');
  assertEquals(assertThrowsCode(() => enforceLimits({ ...ok, clientPerHour: 10 }, now)), 'otp_rate_limited');
});

function assertThrowsCode(fn: () => void): string {
  try {
    fn();
  } catch (e) {
    assert(e instanceof HttpError);
    assertEquals(e.status, 429);
    return e.code;
  }
  throw new Error('did not throw');
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

Deno.test('send goes by WhatsApp; verify signs in once; the code is never stored in clear', async () => {
  const t = setup();
  const sent = await handle({ action: 'send', phone: '9876543210' }, t.deps) as Record<string, unknown>;
  assertEquals(sent.channel, 'whatsapp');
  assertEquals(sent.sms_fallback_after, 20);
  assertEquals(t.sms.sent.length, 0);
  const code = t.lastCode();
  const row = t.store.rows[0];
  assert(!JSON.stringify(row).includes(`"${code}"`));
  assertEquals(row.channel_sent, ['whatsapp']);

  const session = await handle({ action: 'verify', phone: PHONE, code }, t.deps) as Record<string, unknown>;
  assertEquals(session.refresh_token, 'r');
  assertEquals(t.signIns, [PHONE]);
  assertEquals(t.store.rows[0].code_enc, null);
  await rejectsWith(handle({ action: 'verify', phone: PHONE, code }, t.deps), 'otp_expired');
});

Deno.test('WhatsApp refusal sends the same code by SMS at once', async () => {
  const t = setup({}, { waFails: true });
  const sent = await handle({ action: 'send', phone: PHONE }, t.deps) as Record<string, unknown>;
  assertEquals(sent.channel, 'sms');
  assertEquals(t.sms.sent.length, 1);
  assertEquals(t.store.rows[0].channel_sent, ['sms']);
  await rejectsWith(handle({ action: 'resend_sms', phone: PHONE }, t.deps), 'otp_wait');
});

Deno.test('resend_sms: same code, only after 20 s, only once', async () => {
  const t = setup();
  await handle({ action: 'send', phone: PHONE }, t.deps);
  const code = t.lastCode(t.wa.sent);
  await rejectsWith(handle({ action: 'resend_sms', phone: PHONE }, t.deps), 'otp_wait', 429);
  t.advance(21);
  assertEquals(await handle({ action: 'resend_sms', phone: PHONE }, t.deps), { channel: 'sms' });
  assertEquals(t.lastCode(t.sms.sent), code);
  await rejectsWith(handle({ action: 'resend_sms', phone: PHONE }, t.deps), 'sms_already_sent', 409);
});

Deno.test('codes expire after 5 minutes', async () => {
  const t = setup();
  await handle({ action: 'send', phone: PHONE }, t.deps);
  const code = t.lastCode();
  t.advance(5 * 60 + 1);
  await rejectsWith(handle({ action: 'verify', phone: PHONE, code }, t.deps), 'otp_expired');
  await rejectsWith(handle({ action: 'resend_sms', phone: PHONE }, t.deps), 'otp_expired');
});

Deno.test('5 wrong tries cancel the code', async () => {
  const t = setup();
  await handle({ action: 'send', phone: PHONE }, t.deps);
  const code = t.lastCode();
  const wrong = code === '000000' ? '111111' : '000000';
  for (let i = 0; i < 4; i++) await rejectsWith(handle({ action: 'verify', phone: PHONE, code: wrong }, t.deps), 'otp_invalid');
  await rejectsWith(handle({ action: 'verify', phone: PHONE, code: wrong }, t.deps), 'otp_too_many_attempts', 429);
  await rejectsWith(handle({ action: 'verify', phone: PHONE, code }, t.deps), 'otp_expired');
});

Deno.test('a new code replaces the old one; per-phone limits hold', async () => {
  const t = setup();
  await handle({ action: 'send', phone: PHONE }, t.deps);
  const first = t.lastCode();
  await rejectsWith(handle({ action: 'send', phone: PHONE }, t.deps), 'otp_wait');
  t.advance(61);
  await handle({ action: 'send', phone: PHONE }, t.deps);
  // The old code no longer works: it is checked against the new one.
  await rejectsWith(handle({ action: 'verify', phone: PHONE, code: first === t.lastCode() ? '999999' : first }, t.deps), 'otp_invalid');
  for (let i = 0; i < 3; i++) {
    t.advance(61);
    await handle({ action: 'send', phone: PHONE }, t.deps);
  }
  t.advance(61);
  await rejectsWith(handle({ action: 'send', phone: PHONE }, t.deps), 'otp_rate_limited');
});

Deno.test('per-device limit across numbers', async () => {
  const t = setup();
  for (let i = 0; i < 10; i++) await handle({ action: 'send', phone: `98765432${String(i).padStart(2, '0')}` }, t.deps);
  await rejectsWith(handle({ action: 'send', phone: '9876543299' }, t.deps), 'otp_rate_limited');
});

Deno.test('live mode: only Indian mobiles; demo mode: only test numbers (any country)', async () => {
  const live = setup();
  await rejectsWith(handle({ action: 'send', phone: '+15551234567' }, live.deps), 'invalid_phone', 422);
  const demo = setup({ mode: 'demo' });
  await rejectsWith(handle({ action: 'send', phone: '9123456789' }, demo.deps), 'demo_number_not_allowed', 403);
  assertEquals((await handle({ action: 'send', phone: '+15551234567' }, demo.deps) as { channel: string }).channel, 'whatsapp');
});

Deno.test('WhatsApp and SMS both switched off -> mobile codes are refused before anything is stored', async () => {
  const t = setup({ whatsapp: undefined, sms: undefined });
  await rejectsWith(handle({ action: 'send', phone: PHONE }, t.deps), 'phone_otp_disabled', 503);
  assertEquals(t.store.rows.length, 0);
});

Deno.test('a channel that fails -> clear error and the code is cancelled', async () => {
  const t = setup({ optedIn: () => Promise.resolve(false), whatsapp: undefined, sms: recorder('sms', true).sender });
  await rejectsWith(handle({ action: 'send', phone: PHONE }, t.deps), 'otp_send_failed', 502);
  assert(t.store.rows[0].cancelled_at);
});

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

Deno.test('messaging mode defaults to demo; demo builds the mock SMS and gated WhatsApp', () => {
  assertEquals(messagingMode(() => undefined), 'demo');
  assertEquals(messagingMode(() => 'live'), 'live');
  // Switched off (the default): no WhatsApp or SMS sender at all.
  const keys: Record<string, string> = { WHATSAPP_ACCESS_TOKEN: 't', WHATSAPP_PHONE_NUMBER_ID: '1', MSG91_AUTH_KEY: 'k' };
  assertEquals(sendersFromEnv((n) => keys[n], dir), []);
  assertEquals(sendersFromEnv((n) => ({ ...keys, MESSAGING_MODE: 'live' })[n], dir), []);
  const env: Record<string, string> = { ...keys, WHATSAPP_ENABLED: 'true', SMS_ENABLED: 'true' };
  assertEquals(channelEnabled('whatsapp', (n) => env[n]), true);
  assertEquals(channelEnabled('sms', () => 'TRUE '), true);
  assertEquals(channelEnabled('sms', () => 'yes'), false);
  const demo = sendersFromEnv((n) => env[n], dir);
  assertEquals(demo.map((s) => [s.channel, s.constructor.name]), [['whatsapp', 'DemoGateSender'], ['sms', 'DemoMsg91SmsSender']]);
  assertEquals(sendersFromEnv((n) => ({ ...env, MSG91_AUTH_KEY: '' })[n] || undefined, dir).map((s) => s.constructor.name), ['DemoGateSender', 'MockSmsSender']);
  const live = sendersFromEnv((n) => ({ ...env, MESSAGING_MODE: 'live' })[n], dir);
  assertEquals(live.map((s) => s.constructor.name), ['WhatsAppSender', 'Msg91SmsSender']);
  assertEquals(whatsappTemplateFor('otp', () => undefined)?.name, 'hello_world');
  assertEquals(whatsappTemplateFor('otp', (n) => n === 'WHATSAPP_OTP_TEMPLATE' ? 'ck_login' : undefined)?.kind, 'auth');
  assertEquals(whatsappTemplateFor('booking_confirmed', (n) => n === 'MESSAGING_MODE' ? 'live' : undefined), null);
});

Deno.test('WhatsApp sender posts a template to the Graph API; Meta refusals are permanent', async () => {
  const calls: { url: string; body: Record<string, unknown> }[] = [];
  let reply: Response = Response.json({ messages: [{ id: 'wamid.1' }] });
  const fake = ((url: string, init: RequestInit) => {
    calls.push({ url, body: JSON.parse(String(init.body)) });
    return Promise.resolve(reply);
  }) as unknown as typeof fetch;
  const wa = new WhatsAppSender('tok', '1393630467175553', () => ({ name: 'ck_login', language: 'en', kind: 'auth' }), fake);
  assertEquals(await wa.send({ to: PHONE, subject: '', text: '', html: '', template: 'otp', vars: { otp: '123456' } }), 'wamid.1');
  assert(calls[0].url.endsWith('/1393630467175553/messages'));
  assertEquals(calls[0].body.to, '919876543210');
  reply = Response.json({ error: { code: 131026 } }, { status: 400 });
  await assertRejects(() => wa.send({ to: PHONE, subject: '', text: '', html: '', template: 'otp' }), PermanentSendError);
  reply = Response.json({ error: { code: 1 } }, { status: 500 });
  const err = await assertRejects(() => wa.send({ to: PHONE, subject: '', text: '', html: '', template: 'otp' }));
  assert(!(err instanceof PermanentSendError));
});

Deno.test('MSG91 sender uses the flow for the template', async () => {
  let sent: Record<string, unknown> = {};
  const fake = ((_: string, init: RequestInit) => {
    sent = JSON.parse(String(init.body));
    return Promise.resolve(Response.json({ type: 'success', message: 'req-1' }));
  }) as unknown as typeof fetch;
  const s = new Msg91SmsSender('key', 'CHGKRO', (t) => t === 'otp' ? 'flow-otp' : undefined, fake);
  assertEquals(await s.send({ to: PHONE, subject: '', text: '', html: '', template: 'otp', vars: { otp: '1' } }), 'req-1');
  assertEquals(sent.template_id, 'flow-otp');
  assertEquals((sent.recipients as Record<string, string>[])[0], { mobiles: '919876543210', otp: '1' });
  await assertRejects(() => s.send({ to: PHONE, subject: '', text: '', html: '', template: 'booking_confirmed' }), PermanentSendError);
});

Deno.test('dispatcher: a WhatsApp message that cannot be sent queues its SMS fallback at once', async () => {
  const calls: [string, Record<string, unknown>][] = [];
  const db: Db = {
    rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      calls.push([fn, args]);
      if (fn === 'enqueue_whatsapp_fallbacks') return Promise.resolve(1 as T);
      if (fn === 'claim_customer_messages') {
        return Promise.resolve([{ id: 'm1', channel: 'whatsapp', template: 'booking_confirmed', destination: PHONE, payload: {} }] as T);
      }
      if (fn === 'queue_customer_message_fallback') return Promise.resolve(true as T);
      return Promise.resolve(0 as T);
    },
    orderOwner: () => Promise.resolve(null),
  };
  const summary = await dispatchCustomerMessages({ db, senders: [recorder('whatsapp', true).sender] });
  assertEquals(summary.fallbacks, 2);
  assertEquals(calls.find((c) => c[0] === 'complete_customer_message')?.[1].p_status, 'skipped');
  assertEquals(calls.find((c) => c[0] === 'queue_customer_message_fallback')?.[1].p_id, 'm1');
});

// ---------------------------------------------------------------------------
// Webhook
// ---------------------------------------------------------------------------

const payload = {
  entry: [{
    changes: [{
      value: {
        statuses: [
          { id: 'wamid.ok', status: 'delivered' },
          { id: 'wamid.bad', status: 'failed', errors: [{ code: 131026, title: 'Message undeliverable' }] },
        ],
      },
    }],
  }],
};

Deno.test('webhook signature is HMAC-SHA256 of the raw body', async () => {
  const raw = JSON.stringify(payload);
  const sig = `sha256=${await hmacSha256Hex('app-secret', raw)}`;
  assert(await signatureValid(raw, sig, 'app-secret'));
  assert(!(await signatureValid(raw + ' ', sig, 'app-secret')));
  assert(!(await signatureValid(raw, sig, 'other')));
  assert(!(await signatureValid(raw, null, 'app-secret')));
  assert(!(await signatureValid(raw, sig, undefined)), 'no secret configured -> refused');
  assertEquals(statusesFrom(payload).map((s) => s.status), ['delivered', 'failed']);
  assertEquals(statusesFrom({ nonsense: true }), []);
});

Deno.test('webhook: verify handshake, refuses bad signatures, records statuses, SMS for failed codes', async () => {
  const recorded: string[] = [];
  const fallbacks: string[] = [];
  const deps = {
    verifyToken: 'verify-me',
    appSecret: 'app-secret',
    recordStatus: (id: string, status: string) => {
      recorded.push(`${id}:${status}`);
      return Promise.resolve({ otp_id: id === 'wamid.bad' ? 'otp-1' : null });
    },
    otpSmsFallback: (id: string) => {
      fallbacks.push(id);
      return Promise.resolve();
    },
  };
  const base = 'https://x.supabase.co/functions/v1/whatsapp-webhook';
  const ok = await handleWebhook(new Request(`${base}?hub.mode=subscribe&hub.verify_token=verify-me&hub.challenge=42`), deps);
  assertEquals([ok.status, await ok.text()], [200, '42']);
  const no = await handleWebhook(new Request(`${base}?hub.mode=subscribe&hub.verify_token=nope&hub.challenge=42`), deps);
  assertEquals(no.status, 403);

  const raw = JSON.stringify(payload);
  const bad = await handleWebhook(new Request(base, { method: 'POST', body: raw, headers: { 'x-hub-signature-256': 'sha256=00' } }), deps);
  assertEquals(bad.status, 401);
  assertEquals(recorded, []);

  const sig = `sha256=${await hmacSha256Hex('app-secret', raw)}`;
  const good = await handleWebhook(new Request(base, { method: 'POST', body: raw, headers: { 'x-hub-signature-256': sig } }), deps);
  assertEquals(good.status, 200);
  assertEquals(recorded, ['wamid.ok:delivered', 'wamid.bad:failed']);
  assertEquals(fallbacks, ['otp-1']);
});

// ---------------------------------------------------------------------------
// MSG91 in demo mode
// ---------------------------------------------------------------------------

function demoLog() {
  const rows: { phone: string; template?: string; body: string }[] = [];
  const d: MessagingDirectory = {
    isTestNumber: (p) => Promise.resolve(p === PHONE),
    logDev: (e) => {
      rows.push({ phone: e.phone, template: e.template, body: e.body });
      return Promise.resolve();
    },
  };
  return { d, rows };
}

Deno.test('demo + MSG91 without a flow: code goes to the demo log, the key is checked, nothing is sent', async () => {
  const { d, rows } = demoLog();
  let realCalls = 0;
  const real: MessageSender = { channel: 'sms', send: () => (realCalls++, Promise.resolve('x')) };
  const s = new DemoMsg91SmsSender(d, real, () => false, () => Promise.resolve({ ok: true, status: 200 }));
  const id = await s.send({ to: PHONE, subject: '', text: '123456 is your code', html: '', template: 'otp', vars: { otp: '123456' } });
  assert(id.startsWith('mock-'));
  assertEquals(realCalls, 0);
  assertEquals(rows.map((r) => r.template), ['otp', 'msg91_check']);
  assertEquals(rows[0].body, '123456 is your code');
  assert(rows[1].body.startsWith('MSG91 key check: ok (HTTP 200)'));
  await assertRejects(() => s.send({ to: '+919000000000', subject: '', text: '', html: '', template: 'otp' }), PermanentSendError);
});

Deno.test('demo + MSG91 with a flow: also sent through MSG91; a refusal never fails the demo send', async () => {
  const { d, rows } = demoLog();
  let fail = false;
  const real: MessageSender = { channel: 'sms', send: () => fail ? Promise.reject(new PermanentSendError('msg91_400')) : Promise.resolve('req-9') };
  const s = new DemoMsg91SmsSender(d, real, (t) => t === 'otp', () => Promise.resolve({ ok: true, status: 200 }));
  await s.send({ to: PHONE, subject: '', text: 'code', html: '', template: 'otp' });
  assertEquals(rows[1], { phone: PHONE, template: 'msg91_send', body: 'MSG91 send: accepted (request id req-9)' });
  fail = true;
  const id = await s.send({ to: PHONE, subject: '', text: 'code', html: '', template: 'otp' });
  assert(id.startsWith('mock-'));
  assertEquals(rows[3].body, 'MSG91 send: refused (msg91_400)');
});

Deno.test('MSG91 key check sends the key as a header, never in the URL, and reads refusals', async () => {
  let seen: { url: string; key: string | null } = { url: '', key: null };
  const reply = (body: string, status = 200) =>
    ((url: string, init: RequestInit) => {
      seen = { url, key: new Headers(init.headers).get('authkey') };
      return Promise.resolve(new Response(body, { status }));
    }) as unknown as typeof fetch;
  assertEquals(await checkMsg91Key('secret-key', reply('1234.50')), { ok: true, status: 200 });
  assert(!seen.url.includes('secret-key'));
  assertEquals(seen.key, 'secret-key');
  assertEquals((await checkMsg91Key('k', reply('{"msgType":"error","msg":"Authentication failure"}'))).ok, false);
  assertEquals(await checkMsg91Key('k', reply('nope', 401)), { ok: false, status: 401 });
  const boom = (() => Promise.reject(new Error('offline'))) as unknown as typeof fetch;
  assertEquals(await checkMsg91Key('k', boom), { ok: false, status: 0 });
});

// ---------------------------------------------------------------------------
// WhatsApp opt-in decides the channel order
// ---------------------------------------------------------------------------

Deno.test('not opted in: the code goes by SMS only; WhatsApp is never tried', async () => {
  const t = setup({ optedIn: () => Promise.resolve(false) });
  const sent = await handle({ action: 'send', phone: PHONE }, t.deps) as Record<string, unknown>;
  assertEquals(sent.channel, 'sms');
  assertEquals(sent.sms_fallback_after, null);
  assertEquals(t.wa.sent.length, 0);
  assertEquals(t.sms.sent.length, 1);
});

Deno.test('the app checkbox opts a new customer in for this code', async () => {
  const t = setup({ optedIn: () => Promise.resolve(false) });
  const sent = await handle({ action: 'send', phone: PHONE, whatsapp_opt_in: true }, t.deps) as Record<string, unknown>;
  assertEquals(sent.channel, 'whatsapp');
  assertEquals(t.sms.sent.length, 0);
});

Deno.test('not opted in and SMS fails: error by default, WhatsApp only with WHATSAPP_FALLBACK_WITHOUT_OPT_IN', async () => {
  const off = setup({ optedIn: () => Promise.resolve(false), sms: recorder('sms', true).sender });
  await rejectsWith(handle({ action: 'send', phone: PHONE }, off.deps), 'otp_send_failed', 502);
  assertEquals(off.wa.sent.length, 0);
  const on = setup({ optedIn: () => Promise.resolve(false), sms: recorder('sms', true).sender, whatsappWithoutOptIn: true });
  assertEquals((await handle({ action: 'send', phone: PHONE }, on.deps) as { channel: string }).channel, 'whatsapp');
  assertEquals(whatsappFallbackWithoutOptIn(() => undefined), false);
  assertEquals(whatsappFallbackWithoutOptIn(() => 'true'), true);
});

Deno.test('dispatcher passes the opt-in switch to the fallback, and only for final SMS failures', async () => {
  const calls: Record<string, unknown>[] = [];
  let fail: Error = new PermanentSendError('msg91_400');
  const db: Db = {
    rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      if (fn === 'claim_customer_messages') {
        return Promise.resolve([{ id: 's1', channel: 'sms', template: 'booking_confirmed', destination: PHONE, payload: {} }] as T);
      }
      if (fn === 'queue_customer_message_fallback') calls.push(args);
      return Promise.resolve(0 as T);
    },
    orderOwner: () => Promise.resolve(null),
  };
  const sms: MessageSender = { channel: 'sms', send: () => Promise.reject(fail) };
  await dispatchCustomerMessages({ db, senders: [sms], whatsappWithoutOptIn: true });
  assertEquals(calls, [{ p_id: 's1', p_allow_whatsapp_without_opt_in: true }]);
  fail = new Error('timeout');
  await dispatchCustomerMessages({ db, senders: [sms] });
  assertEquals(calls.length, 1, 'a transient SMS error is retried, not replaced');
});

Deno.test('admin or business number: refused before any code is sent', async () => {
  const t = setup();
  t.deps.auth.userIdForPhone = () => Promise.resolve('staff-1');
  t.deps.auth.accountKind = () => Promise.resolve('business');
  await rejectsWith(handle({ action: 'send', phone: PHONE }, t.deps), 'not_customer_account', 403);
  assertEquals([t.wa.sent.length, t.sms.sent.length], [0, 0]);
  assertEquals(t.signIns, []);
});

function linkSetup(owner: string | null) {
  const t = setup();
  const confirmed: string[] = [];
  t.deps.auth.userIdForPhone = () => Promise.resolve(owner);
  t.deps.auth.caller = () => Promise.resolve('me');
  t.deps.auth.confirmPhone = (id, phone) => (confirmed.push(`${id} ${phone}`), Promise.resolve());
  return { ...t, confirmed };
}

Deno.test('verify and link: a signed-in customer confirms a number for their own login, no new session', async () => {
  const t = linkSetup(null);
  await handle({ action: 'link_send', phone: '98765 43210' }, t.deps);
  const r = await handle({ action: 'link_verify', phone: PHONE, code: t.lastCode() }, t.deps);
  assertEquals(r, { phone: PHONE, verified: true });
  assertEquals(t.confirmed, [`me ${PHONE}`]);
  assertEquals(t.signIns, [], 'no sign-in');
  // Single use.
  await rejectsWith(handle({ action: 'link_verify', phone: PHONE, code: t.lastCode() }, t.deps), 'otp_expired');
});

Deno.test('verify and link: a number on another account is refused before any code', async () => {
  const t = linkSetup('someone-else');
  await rejectsWith(handle({ action: 'link_send', phone: PHONE }, t.deps), 'phone_in_use', 409);
  assertEquals([t.wa.sent.length, t.sms.sent.length], [0, 0]);
});

Deno.test('verify and link: a wrong code links nothing; same limits as sign-in', async () => {
  const t = linkSetup(null);
  await handle({ action: 'link_send', phone: PHONE }, t.deps);
  await rejectsWith(handle({ action: 'link_verify', phone: PHONE, code: '000000' === t.lastCode() ? '111111' : '000000' }, t.deps), 'otp_invalid');
  assertEquals(t.confirmed, []);
  await rejectsWith(handle({ action: 'link_send', phone: PHONE }, t.deps), 'otp_wait', 429);
});

Deno.test('verify and link needs a signed-in caller', async () => {
  const t = setup();
  await rejectsWith(handle({ action: 'link_send', phone: PHONE }, t.deps), 'link_unavailable', 503);
});
