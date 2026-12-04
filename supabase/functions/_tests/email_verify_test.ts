import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { HttpError } from '../_shared/http.ts';
import { type MessageSender, type MessagingDirectory, type OutgoingMessage, PermanentSendError } from '../_shared/messaging.ts';
import { type EmailCodeRow, type EmailCodeStore, type EmailVerifyDeps, handle, maskEmail } from '../email-verify/handler.ts';

const USER = 'user-1';

class Store implements EmailCodeStore {
  email: string | null = 'asha@example.com';
  verified = false;
  rows: EmailCodeRow[] = [];
  contact() {
    return Promise.resolve({ email: this.email, verified: this.verified });
  }
  latest(userId: string) {
    const r = this.rows.filter((x) => x.user_id === userId).sort((a, b) => b.created_at.localeCompare(a.created_at))[0];
    return Promise.resolve(r ? { ...r } : null);
  }
  countSince(userId: string, since: Date) {
    return Promise.resolve(this.rows.filter((x) => x.user_id === userId && new Date(x.created_at) >= since).length);
  }
  insert(row: Parameters<EmailCodeStore['insert']>[0]) {
    const id = crypto.randomUUID();
    this.rows.push({ ...row, id, attempts: 0, used_at: null, cancelled_at: null });
    return Promise.resolve(id);
  }
  cancelActive(userId: string) {
    for (const r of this.rows) if (r.user_id === userId && !r.used_at && !r.cancelled_at) r.cancelled_at = 'x';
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
  confirm(id: string) {
    const r = this.rows.find((x) => x.id === id)!;
    if (r.used_at || r.cancelled_at) return Promise.resolve(false);
    r.used_at = 'now';
    if (this.email === r.email) this.verified = true;
    return Promise.resolve(true);
  }
}

function setup(over: Partial<EmailVerifyDeps> = {}, opts: { fail?: boolean; testEmails?: string[] } = {}) {
  let clock = new Date('2026-11-15T10:00:00Z');
  const store = new Store();
  const sent: OutgoingMessage[] = [];
  const logged: string[] = [];
  const email: MessageSender = {
    channel: 'email',
    send: (m) => opts.fail ? Promise.reject(new PermanentSendError('brevo_400')) : (sent.push(m), Promise.resolve('msg-1')),
  };
  const dir: MessagingDirectory = {
    isTestNumber: () => Promise.resolve(false),
    isTestEmail: (e) => Promise.resolve((opts.testEmails ?? ['asha@example.com']).includes(e)),
    logDev: (e) => (logged.push(e.body), Promise.resolve()),
  };
  const deps: EmailVerifyDeps = { userId: USER, store, dir, mode: 'live', email, now: () => clock, ...over };
  const advance = (s: number) => (clock = new Date(clock.getTime() + s * 1000));
  const code = () => sent[sent.length - 1].vars!.code;
  return { deps, store, sent, logged, advance, code };
}

async function rejectsWith(p: Promise<unknown>, code: string, status?: number) {
  const err = await assertRejects(() => p, HttpError);
  assertEquals(err.code, code);
  if (status) assertEquals(err.status, status);
}

Deno.test('send emails a 6-digit code; only its salted hash is stored; confirm verifies once', async () => {
  const t = setup();
  const r = await handle({ action: 'send' }, t.deps) as Record<string, unknown>;
  assertEquals(r, { sent: true, email: maskEmail('asha@example.com'), expires_in: 600 });
  const code = t.code();
  assert(/^\d{6}$/.test(code));
  assert(t.sent[0].subject.includes(code));
  assert(!JSON.stringify(t.store.rows).includes(`"${code}"`));
  assertEquals(await handle({ action: 'confirm', code }, t.deps), { verified: true });
  assert(t.store.verified);
  await rejectsWith(handle({ action: 'confirm', code }, t.deps), 'otp_expired');
  assertEquals(await handle({ action: 'send' }, t.deps), { verified: true }, 'already verified: nothing sent');
});

Deno.test('codes expire after 10 minutes; 5 wrong tries cancel; a changed email voids the code', async () => {
  const a = setup();
  await handle({ action: 'send' }, a.deps);
  a.advance(601);
  await rejectsWith(handle({ action: 'confirm', code: a.code() }, a.deps), 'otp_expired');

  const b = setup();
  await handle({ action: 'send' }, b.deps);
  const wrong = b.code() === '000000' ? '111111' : '000000';
  for (let i = 0; i < 4; i++) await rejectsWith(handle({ action: 'confirm', code: wrong }, b.deps), 'otp_invalid', 400);
  await rejectsWith(handle({ action: 'confirm', code: wrong }, b.deps), 'otp_too_many_attempts', 429);
  await rejectsWith(handle({ action: 'confirm', code: b.code() }, b.deps), 'otp_expired');

  const c = setup();
  await handle({ action: 'send' }, c.deps);
  c.store.email = 'new@example.com';
  await rejectsWith(handle({ action: 'confirm', code: c.code() }, c.deps), 'otp_expired');
});

Deno.test('limits: 1 per 60 s and 5 per hour', async () => {
  const t = setup();
  await handle({ action: 'send' }, t.deps);
  await rejectsWith(handle({ action: 'send' }, t.deps), 'otp_wait', 429);
  for (let i = 0; i < 4; i++) {
    t.advance(61);
    await handle({ action: 'send' }, t.deps);
  }
  t.advance(61);
  await rejectsWith(handle({ action: 'send' }, t.deps), 'otp_rate_limited', 429);
});

Deno.test('demo: only test addresses; the email is also written to the demo log', async () => {
  const off = setup({ mode: 'demo' }, { testEmails: [] });
  await rejectsWith(handle({ action: 'send' }, off.deps), 'demo_email_not_allowed', 403);
  assertEquals(off.sent.length, 0);

  const on = setup({ mode: 'demo' });
  await handle({ action: 'send' }, on.deps);
  assertEquals(on.sent.length, 1);
  assert(on.logged[0].includes(on.code()));

  const noSender = setup({ mode: 'demo', email: undefined });
  assertEquals((await handle({ action: 'send' }, noSender.deps) as { sent: boolean }).sent, true);
  assertEquals(noSender.logged.length, 1, 'demo without Brevo: log only');
});

Deno.test('live: any address, no test list, nothing written to the demo log', async () => {
  const t = setup({ mode: 'live' }, { testEmails: [] });
  await handle({ action: 'send' }, t.deps);
  assertEquals(t.sent.length, 1);
  assertEquals(t.logged.length, 0);
});

Deno.test('no email, live without a sender, and a refused email are clear errors', async () => {
  const none = setup();
  none.store.email = null;
  await rejectsWith(handle({ action: 'send' }, none.deps), 'email_missing', 422);
  await rejectsWith(handle({ action: 'send' }, setup({ email: undefined }).deps), 'email_unavailable', 503);
  const refused = setup({}, { fail: true });
  await rejectsWith(handle({ action: 'send' }, refused.deps), 'email_send_failed', 502);
  assert(refused.store.rows[0].cancelled_at);
  assertEquals(maskEmail('asha.rao@example.com'), 'as******@example.com');
});
