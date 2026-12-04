import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { HttpError } from '../_shared/http.ts';
import { type MessageSender, type MessagingDirectory, type OutgoingMessage, PermanentSendError } from '../_shared/messaging.ts';
import {
  type EmailAuthPort,
  type EmailOtpDeps,
  handle,
  normalizeEmail,
  type PhoneStatus,
  type SigninCodeRow,
  type SigninCodeStore,
} from '../email-otp/handler.ts';

class Store implements SigninCodeStore {
  rows: (SigninCodeRow & { ip_hash: string | null; device_hash: string | null })[] = [];
  latest(email: string) {
    const r = this.rows.filter((x) => x.email === email).sort((a, b) => b.created_at.localeCompare(a.created_at))[0];
    return Promise.resolve(r ? { ...r } : null);
  }
  countForEmail(email: string, since: Date) {
    return Promise.resolve(this.rows.filter((x) => x.email === email && new Date(x.created_at) >= since).length);
  }
  countForClient(column: 'ip_hash' | 'device_hash', hash: string, since: Date) {
    return Promise.resolve(this.rows.filter((x) => x[column] === hash && new Date(x.created_at) >= since).length);
  }
  insert(row: Parameters<SigninCodeStore['insert']>[0]) {
    const id = crypto.randomUUID();
    this.rows.push({ ...row, id, attempts: 0, used_at: null, cancelled_at: null });
    return Promise.resolve(id);
  }
  cancelActive(email: string) {
    for (const r of this.rows) if (r.email === email && !r.used_at && !r.cancelled_at) r.cancelled_at = 'x';
    return Promise.resolve();
  }
  cancel(id: string) {
    this.rows.find((r) => r.id === id)!.cancelled_at = 'x';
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
    return Promise.resolve(true);
  }
}

function setup(over: Partial<EmailOtpDeps> = {}, opts: { fail?: boolean; existing?: string; phoneStatus?: PhoneStatus; kind?: string } = {}) {
  let clock = new Date('2026-11-16T10:00:00Z');
  const store = new Store();
  const sent: OutgoingMessage[] = [];
  const logged: string[] = [];
  const calls: string[] = [];
  const email: MessageSender = {
    channel: 'email',
    send: (m) => opts.fail ? Promise.reject(new PermanentSendError('brevo_400')) : (sent.push(m), Promise.resolve('m1')),
  };
  const dir: MessagingDirectory = {
    isTestNumber: () => Promise.resolve(false),
    isTestEmail: (e) => Promise.resolve(e === 'asha@example.com'),
    logDev: (e) => (logged.push(e.body), Promise.resolve()),
  };
  const auth: EmailAuthPort = {
    userIdForEmail: (e) => Promise.resolve(e === opts.existing ? 'user-old' : null),
    accountKind: () => Promise.resolve(opts.kind ?? 'customer'),
    createUser: (e, _p, name) => (calls.push(`create:${e}:${name}`), Promise.resolve('user-new')),
    setPassword: (id) => (calls.push(`password:${id}`), Promise.resolve()),
    setUnconfirmedPhone: (id, phone) => (calls.push(`phone:${id}:${phone}`), Promise.resolve(opts.phoneStatus ?? 'saved')),
    markEmailVerified: (id) => (calls.push(`verified:${id}`), Promise.resolve()),
    signIn: (id) => (calls.push(`signin:${id}`), Promise.resolve({ access_token: 'a', refresh_token: 'r', user_id: id })),
    caller: () => Promise.resolve('user-me'),
  };
  const deps: EmailOtpDeps = {
    store, auth, dir, mode: 'live', email, secret: 's', now: () => clock, client: { ip: '10.0.0.1' }, ...over,
  };
  const advance = (s: number) => (clock = new Date(clock.getTime() + s * 1000));
  const code = () => sent[sent.length - 1].vars!.code;
  return { deps, store, sent, logged, calls, advance, code };
}

async function rejectsWith(p: Promise<unknown>, code: string, status?: number) {
  const err = await assertRejects(() => p, HttpError);
  assertEquals(err.code, code);
  if (status) assertEquals(err.status, status);
}

Deno.test('emails are normalised and checked', () => {
  assertEquals(normalizeEmail('  Asha@Example.COM '), 'asha@example.com');
  assertEquals(normalizeEmail('not-an-email'), null);
  assertEquals(normalizeEmail(42), null);
});

Deno.test('new customer: code by email, then a new login with the mobile stored unconfirmed', async () => {
  const t = setup();
  const sent = await handle({ action: 'send', email: 'Ravi@Example.com' }, t.deps) as Record<string, unknown>;
  assertEquals(sent.sent, true);
  assertEquals(t.sent[0].to, 'ravi@example.com');
  assert(!JSON.stringify(t.store.rows).includes(`"${t.code()}"`), 'only the hash is stored');
  const r = await handle({ action: 'verify', email: 'ravi@example.com', code: t.code(), phone: '98765 43210', name: 'Ravi' }, t.deps) as
    Record<string, unknown>;
  assertEquals([r.refresh_token, r.email, r.phone_status], ['r', 'ravi@example.com', 'saved']);
  assertEquals(t.calls, ['create:ravi@example.com:Ravi', 'phone:user-new:+919876543210', 'verified:user-new', 'signin:user-new']);
  await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: t.code() }, t.deps), 'otp_expired');
});

Deno.test('returning customer: same login, fresh password; a confirmed number is kept', async () => {
  const t = setup({}, { existing: 'ravi@example.com', phoneStatus: 'kept' });
  await handle({ action: 'send', email: 'ravi@example.com' }, t.deps);
  const r = await handle({ action: 'verify', email: 'ravi@example.com', code: t.code(), phone: '9876543210' }, t.deps) as Record<string, unknown>;
  assertEquals(r.phone_status, 'kept');
  assertEquals(t.calls[0], 'password:user-old');
  assert(t.calls.includes('signin:user-old'), 'the existing account, never a new one');
  assert(!t.calls.some((c) => c.startsWith('create:')));
});

Deno.test('expiry (10 min), 5 wrong tries, and bad input', async () => {
  const a = setup();
  await handle({ action: 'send', email: 'ravi@example.com' }, a.deps);
  a.advance(601);
  await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: a.code() }, a.deps), 'otp_expired');

  const b = setup();
  await handle({ action: 'send', email: 'ravi@example.com' }, b.deps);
  const wrong = b.code() === '000000' ? '111111' : '000000';
  for (let i = 0; i < 4; i++) await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: wrong }, b.deps), 'otp_invalid');
  await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: wrong }, b.deps), 'otp_too_many_attempts', 429);

  await rejectsWith(handle({ action: 'send', email: 'nope' }, b.deps), 'invalid_email', 422);
  const c = setup();
  await handle({ action: 'send', email: 'ravi@example.com' }, c.deps);
  await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: c.code(), phone: '12345' }, c.deps), 'invalid_phone', 422);
});

Deno.test('limits: per email 1 per 60 s and 5 per hour; per IP 10 per hour', async () => {
  const t = setup();
  await handle({ action: 'send', email: 'ravi@example.com' }, t.deps);
  await rejectsWith(handle({ action: 'send', email: 'ravi@example.com' }, t.deps), 'otp_wait', 429);
  for (let i = 0; i < 4; i++) {
    t.advance(61);
    await handle({ action: 'send', email: 'ravi@example.com' }, t.deps);
  }
  t.advance(61);
  await rejectsWith(handle({ action: 'send', email: 'ravi@example.com' }, t.deps), 'otp_rate_limited');

  const ip = setup();
  for (let i = 0; i < 10; i++) await handle({ action: 'send', email: `u${i}@example.com` }, ip.deps);
  await rejectsWith(handle({ action: 'send', email: 'u99@example.com' }, ip.deps), 'otp_rate_limited');
});

Deno.test('email demo mode: test addresses only, code also in the demo log; live: none of that', async () => {
  const demo = setup({ mode: 'demo' });
  await rejectsWith(handle({ action: 'send', email: 'someone@example.com' }, demo.deps), 'demo_email_not_allowed', 403);
  await handle({ action: 'send', email: 'asha@example.com' }, demo.deps);
  assert(demo.logged[0].includes(demo.code()));
  const live = setup();
  await handle({ action: 'send', email: 'someone@example.com' }, live.deps);
  assertEquals(live.logged.length, 0);
});

Deno.test('a refused email cancels the code; set_phone stores a number for the caller', async () => {
  const t = setup({}, { fail: true });
  await rejectsWith(handle({ action: 'send', email: 'ravi@example.com' }, t.deps), 'email_send_failed', 502);
  assert(t.store.rows[0].cancelled_at);

  const p = setup();
  assertEquals(await handle({ action: 'set_phone', phone: '+919876543210' }, p.deps), { phone_status: 'saved' });
  assertEquals(p.calls, ['phone:user-me:+919876543210']);
  const used = setup({}, { phoneStatus: 'in_use' });
  await rejectsWith(handle({ action: 'set_phone', phone: '9876543210' }, used.deps), 'phone_in_use', 409);
});

Deno.test('admin or business email: refused before any code is sent; the login is never touched', async () => {
  for (const kind of ['platform', 'business']) {
    const t = setup({}, { existing: 'boss@example.com', kind });
    await rejectsWith(handle({ action: 'send', email: 'Boss@Example.com' }, t.deps), 'not_customer_account', 403);
    assertEquals(t.sent.length, 0, 'no email');
    assertEquals(t.store.rows.length, 0, 'no code stored');
    assertEquals(t.calls, [], 'no password change, no session');
  }
});

Deno.test('a code issued before the login became staff still cannot sign it in', async () => {
  let kind = 'customer';
  const t = setup({}, { existing: 'ravi@example.com' });
  t.deps.auth.accountKind = () => Promise.resolve(kind);
  await handle({ action: 'send', email: 'ravi@example.com' }, t.deps);
  kind = 'business';
  await rejectsWith(handle({ action: 'verify', email: 'ravi@example.com', code: t.code() }, t.deps), 'not_customer_account', 403);
  assertEquals(t.calls, []);
});
