// Customer email verification (signed-in customers; verify_jwt on).
//
//   POST { action: 'send' }           -> { sent: true, email (masked), expires_in }   or { verified: true }
//   POST { action: 'confirm', code }  -> { verified: true }
//
// The code is a random 6-digit number, stored only as a salted SHA-256 hash.
// It lasts 10 minutes, works once, and 5 wrong tries cancel it. Each customer
// gets at most 1 code per 60 s and 5 per hour. The email goes through the
// configured email sender (Brevo). In email demo mode (EMAIL_MODE, else
// MESSAGING_MODE) only addresses in messaging_test_emails are emailed, and
// the message is also written to dev_message_log so the code can be read
// there. In live mode any address is emailed and nothing is logged. Never logs the code or the
// full address.
import { HttpError } from '../_shared/http.ts';
import { log } from '../_shared/log.ts';
import type { MessageSender, MessagingDirectory, MessagingMode, OutgoingMessage } from '../_shared/messaging.ts';
import { codeMatches, generateCode, hashCode, randomSalt } from '../phone-otp/handler.ts';

export const EMAIL_CODE_TTL_SECONDS = 10 * 60;
export const EMAIL_LIMITS = { gapSeconds: 60, perHour: 5, maxWrongTries: 5 } as const;

export interface EmailCodeRow {
  id: string;
  user_id: string;
  email: string;
  code_hash: string;
  salt: string;
  attempts: number;
  expires_at: string;
  used_at: string | null;
  cancelled_at: string | null;
  created_at: string;
}

export interface EmailCodeStore {
  contact(userId: string): Promise<{ email: string | null; verified: boolean } | null>;
  latest(userId: string): Promise<EmailCodeRow | null>;
  countSince(userId: string, since: Date): Promise<number>;
  insert(row: { user_id: string; email: string; code_hash: string; salt: string; expires_at: string; created_at: string }): Promise<string>;
  cancelActive(userId: string): Promise<void>;
  cancel(id: string): Promise<void>;
  registerFailure(id: string): Promise<number>;
  /** Single use; also marks the email verified if it is still the contact email. */
  confirm(id: string): Promise<boolean>;
}

export interface EmailVerifyDeps {
  userId: string;
  store: EmailCodeStore;
  dir: MessagingDirectory;
  mode: MessagingMode;
  /** The real email sender (not demo-gated; this handler applies the demo rule itself). */
  email?: MessageSender;
  now?: () => Date;
}

/** asha.rao@example.com -> as******@example.com */
export function maskEmail(email: string): string {
  const [user, domain] = email.split('@');
  if (!domain) return '***';
  return `${user.slice(0, 2)}${'*'.repeat(Math.max(user.length - 2, 3))}@${domain}`;
}

export function emailCodeMessage(to: string, code: string): OutgoingMessage {
  const text = `Your ChargeKaro email code is ${code}. It is valid for 10 minutes. If you did not ask for it, ignore this email.`;
  const html = `<div style="font-family:sans-serif;line-height:1.5"><p>Your ChargeKaro email code is</p>` +
    `<p style="font-size:28px;font-weight:700;letter-spacing:6px">${code}</p>` +
    `<p>It is valid for 10 minutes. If you did not ask for it, ignore this email.</p></div>`;
  return { to, subject: `${code} is your ChargeKaro email code`, text, html, template: 'email_verification', vars: { code } };
}

function isActive(row: EmailCodeRow, now: Date): boolean {
  return !row.used_at && !row.cancelled_at && new Date(row.expires_at).getTime() > now.getTime();
}

async function send(deps: EmailVerifyDeps) {
  const now = deps.now?.() ?? new Date();
  const contact = await deps.store.contact(deps.userId);
  const email = contact?.email?.trim().toLowerCase();
  if (!email) throw new HttpError(422, 'email_missing', 'Add an email address first.');
  if (contact!.verified) return { verified: true };

  const demo = deps.mode === 'demo';
  if (demo && !(await deps.dir.isTestEmail?.(email))) {
    throw new HttpError(403, 'demo_email_not_allowed', 'Email is in test mode; this address is not on the test list.');
  }
  const latest = await deps.store.latest(deps.userId);
  if (latest) {
    const gap = (now.getTime() - new Date(latest.created_at).getTime()) / 1000;
    if (gap < EMAIL_LIMITS.gapSeconds) {
      throw new HttpError(429, 'otp_wait', `Please wait ${Math.ceil(EMAIL_LIMITS.gapSeconds - gap)} seconds before asking for another code.`);
    }
  }
  if ((await deps.store.countSince(deps.userId, new Date(now.getTime() - 3600_000))) >= EMAIL_LIMITS.perHour) {
    throw new HttpError(429, 'otp_rate_limited', 'Too many codes requested. Please try again later.');
  }

  await deps.store.cancelActive(deps.userId);
  const code = generateCode();
  const salt = randomSalt();
  const id = await deps.store.insert({
    user_id: deps.userId,
    email,
    code_hash: await hashCode(code, salt),
    salt,
    expires_at: new Date(now.getTime() + EMAIL_CODE_TTL_SECONDS * 1000).toISOString(),
    created_at: now.toISOString(),
  });
  const message = emailCodeMessage(email, code);
  if (demo) {
    await deps.dir.logDev({ phone: maskEmail(email), channel: 'email', template: 'email_verification', body: message.text });
  }
  if (deps.email) {
    try {
      await deps.email.send(message);
    } catch (err) {
      log('warn', 'email_verify.send_failed', { error: err instanceof Error ? err.message : 'error' });
      await deps.store.cancel(id);
      throw new HttpError(502, 'email_send_failed', 'The email could not be sent. Please try again.');
    }
  } else if (!demo) {
    await deps.store.cancel(id);
    throw new HttpError(503, 'email_unavailable', 'Email is not available right now.');
  }
  log('info', 'email_verify.sent', { demo, sender: deps.email ? 'configured' : 'demo_log_only' });
  return { sent: true, email: maskEmail(email), expires_in: EMAIL_CODE_TTL_SECONDS };
}

async function confirm(body: Record<string, unknown>, deps: EmailVerifyDeps) {
  const now = deps.now?.() ?? new Date();
  const code = typeof body.code === 'string' ? body.code.trim() : '';
  if (!/^\d{6}$/.test(code)) throw new HttpError(422, 'otp_invalid', 'Enter the 6-digit code.');
  const contact = await deps.store.contact(deps.userId);
  const row = await deps.store.latest(deps.userId);
  if (!row || !isActive(row, now) || row.email !== contact?.email?.trim().toLowerCase()) {
    throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');
  }
  if (!(await codeMatches(code, row))) {
    const tries = await deps.store.registerFailure(row.id);
    if (tries >= EMAIL_LIMITS.maxWrongTries) throw new HttpError(429, 'otp_too_many_attempts', 'Too many wrong codes. Ask for a new code.');
    throw new HttpError(400, 'otp_invalid', 'That code is wrong.');
  }
  if (!(await deps.store.confirm(row.id))) throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');
  log('info', 'email_verify.confirmed', {});
  return { verified: true };
}

export async function handle(body: Record<string, unknown>, deps: EmailVerifyDeps): Promise<unknown> {
  switch (body.action) {
    case 'send':
      return await send(deps);
    case 'confirm':
      return await confirm(body, deps);
    default:
      throw new HttpError(400, 'unknown_action');
  }
}
