// Customer sign-in by email code, used while WhatsApp and SMS are switched
// off (WHATSAPP_ENABLED / SMS_ENABLED). verify_jwt off: callers are not
// signed in yet (set_phone checks the caller's own token).
//
//   POST { action: 'send', email, device_id? }                 -> { sent, email (masked), expires_in }
//   POST { action: 'verify', email, code, phone?, name? }      -> Supabase session + { phone_status }
//   POST { action: 'set_phone', phone }   (signed in)           -> { phone_status }
//
// Code rules match email-verify: 6 random digits, salted hash only, 10
// minutes, single use, 5 wrong tries cancel. Limits: per email 1 per 60 s,
// 5 per hour, 10 per day; per IP and per device 10 per hour. A correct code
// signs in the login with that email (created the first time, email
// confirmed; an address already verified as an account's receipt email signs
// in to THAT account, never a second one), marks the email verified and, when a mobile number is given
// and the login has no confirmed one, stores it UNCONFIRMED. Email mode
// (EMAIL_MODE, else MESSAGING_MODE) demo: only messaging_test_emails, and the
// code is also written to dev_message_log. Never logs the code or the address.
import { HttpError } from '../_shared/http.ts';
import { log } from '../_shared/log.ts';
import type { MessageSender, MessagingDirectory, MessagingMode, OutgoingMessage } from '../_shared/messaging.ts';
import { maskEmail } from '../email-verify/handler.ts';
import { randomPassword, requireCustomer, type Session } from '../firebase-phone-auth/handler.ts';
import { codeMatches, generateCode, hashClient, hashCode, isIndianMobile, randomSalt, toE164 } from '../phone-otp/handler.ts';

export const SIGNIN_CODE_TTL_SECONDS = 10 * 60;
export const SIGNIN_LIMITS = { gapSeconds: 60, perHour: 5, perDay: 10, clientPerHour: 10, maxWrongTries: 5 } as const;

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

export interface SigninCodeRow {
  id: string;
  email: string;
  code_hash: string;
  salt: string;
  attempts: number;
  expires_at: string;
  used_at: string | null;
  cancelled_at: string | null;
  created_at: string;
}

export interface SigninCodeStore {
  latest(email: string): Promise<SigninCodeRow | null>;
  countForEmail(email: string, since: Date): Promise<number>;
  countForClient(column: 'ip_hash' | 'device_hash', hash: string, since: Date): Promise<number>;
  insert(row: {
    email: string;
    code_hash: string;
    salt: string;
    expires_at: string;
    created_at: string;
    ip_hash: string | null;
    device_hash: string | null;
  }): Promise<string>;
  cancelActive(email: string): Promise<void>;
  cancel(id: string): Promise<void>;
  registerFailure(id: string): Promise<number>;
  markUsed(id: string): Promise<boolean>;
}

/** 'saved': stored unconfirmed; 'kept': the login already has a confirmed number; 'in_use': another login has it. */
export type PhoneStatus = 'saved' | 'kept' | 'in_use' | 'none';

export interface EmailAuthPort {
  userIdForEmail(email: string): Promise<string | null>;
  /** account_kind_of: 'platform', 'business' or 'customer'. */
  accountKind(userId: string): Promise<string>;
  createUser(email: string, password: string, name: string | null): Promise<string>;
  setPassword(userId: string, password: string): Promise<void>;
  setUnconfirmedPhone(userId: string, phone: string): Promise<PhoneStatus>;
  markEmailVerified(userId: string): Promise<void>;
  /** Signs in that login with the new password (by its own email, else its phone). */
  signIn(userId: string, email: string, password: string): Promise<Session>;
  /** The signed-in caller (set_phone). */
  caller(): Promise<string>;
}

export interface EmailOtpDeps {
  store: SigninCodeStore;
  auth: EmailAuthPort;
  dir: MessagingDirectory;
  /** Email mode: EMAIL_MODE, else MESSAGING_MODE. */
  mode: MessagingMode;
  email?: MessageSender;
  secret: string;
  now?: () => Date;
  client?: { ip?: string | null; device?: string | null };
}

export function normalizeEmail(input: unknown): string | null {
  if (typeof input !== 'string') return null;
  const e = input.trim().toLowerCase();
  return e.length <= 254 && EMAIL.test(e) ? e : null;
}

export function signinCodeMessage(to: string, code: string): OutgoingMessage {
  const text = `${code} is your ChargeKaro sign-in code. It is valid for 10 minutes. Do not share it with anyone.`;
  const html = `<div style="font-family:sans-serif;line-height:1.5"><p>Your ChargeKaro sign-in code is</p>` +
    `<p style="font-size:28px;font-weight:700;letter-spacing:6px">${code}</p>` +
    `<p>It is valid for 10 minutes. Do not share it with anyone. If you did not ask for it, ignore this email.</p></div>`;
  return { to, subject: `${code} is your ChargeKaro sign-in code`, text, html, template: 'email_signin', vars: { code } };
}

function isActive(row: SigninCodeRow, now: Date): boolean {
  return !row.used_at && !row.cancelled_at && new Date(row.expires_at).getTime() > now.getTime();
}

function requireEmail(input: unknown): string {
  const email = normalizeEmail(input);
  if (!email) throw new HttpError(422, 'invalid_email', 'Enter a valid email address.');
  return email;
}

/** Optional mobile: a valid Indian mobile, or nothing. */
function optionalPhone(input: unknown): string | null {
  if (input === undefined || input === null || input === '') return null;
  const phone = toE164(input);
  if (!phone || !isIndianMobile(phone)) throw new HttpError(422, 'invalid_phone', 'Enter a valid 10-digit mobile number.');
  return phone;
}

async function send(body: Record<string, unknown>, deps: EmailOtpDeps) {
  const now = deps.now?.() ?? new Date();
  const email = requireEmail(body.email);
  const demo = deps.mode === 'demo';
  // Admin and business logins don't sign in here: refuse before any email,
  // so their passwords are never touched by a customer sign-in.
  await requireCustomer(await deps.auth.userIdForEmail(email), deps.auth.accountKind, 'email');
  if (demo && !(await deps.dir.isTestEmail?.(email))) {
    throw new HttpError(403, 'demo_email_not_allowed', 'Email is in test mode; this address is not on the test list.');
  }
  const hourAgo = new Date(now.getTime() - 3600_000);
  const device = typeof body.device_id === 'string' ? body.device_id.slice(0, 200) : deps.client?.device ?? null;
  const ipHash = deps.client?.ip ? await hashClient(deps.client.ip, deps.secret) : null;
  const deviceHash = device ? await hashClient(device, deps.secret) : null;
  const [latest, perHour, perDay, ipCount, deviceCount] = await Promise.all([
    deps.store.latest(email),
    deps.store.countForEmail(email, hourAgo),
    deps.store.countForEmail(email, new Date(now.getTime() - 86_400_000)),
    ipHash ? deps.store.countForClient('ip_hash', ipHash, hourAgo) : 0,
    deviceHash ? deps.store.countForClient('device_hash', deviceHash, hourAgo) : 0,
  ]);
  if (latest) {
    const gap = (now.getTime() - new Date(latest.created_at).getTime()) / 1000;
    if (gap < SIGNIN_LIMITS.gapSeconds) {
      throw new HttpError(429, 'otp_wait', `Please wait ${Math.ceil(SIGNIN_LIMITS.gapSeconds - gap)} seconds before asking for another code.`);
    }
  }
  if (perHour >= SIGNIN_LIMITS.perHour || perDay >= SIGNIN_LIMITS.perDay || Math.max(ipCount, deviceCount) >= SIGNIN_LIMITS.clientPerHour) {
    throw new HttpError(429, 'otp_rate_limited', 'Too many codes requested. Please try again later.');
  }

  await deps.store.cancelActive(email);
  const code = generateCode();
  const salt = randomSalt();
  const id = await deps.store.insert({
    email,
    code_hash: await hashCode(code, salt),
    salt,
    expires_at: new Date(now.getTime() + SIGNIN_CODE_TTL_SECONDS * 1000).toISOString(),
    created_at: now.toISOString(),
    ip_hash: ipHash,
    device_hash: deviceHash,
  });
  const message = signinCodeMessage(email, code);
  if (demo) await deps.dir.logDev({ phone: maskEmail(email), channel: 'email', template: 'email_signin', body: message.text });
  if (deps.email) {
    try {
      await deps.email.send(message);
    } catch (err) {
      log('warn', 'email_otp.send_failed', { error: err instanceof Error ? err.message : 'error' });
      await deps.store.cancel(id);
      throw new HttpError(502, 'email_send_failed', 'The email could not be sent. Please try again.');
    }
  } else if (!demo) {
    await deps.store.cancel(id);
    throw new HttpError(503, 'email_unavailable', 'Email is not available right now.');
  }
  log('info', 'email_otp.sent', { demo });
  return { sent: true, email: maskEmail(email), expires_in: SIGNIN_CODE_TTL_SECONDS };
}

async function verify(body: Record<string, unknown>, deps: EmailOtpDeps) {
  const now = deps.now?.() ?? new Date();
  const email = requireEmail(body.email);
  const phone = optionalPhone(body.phone);
  const name = typeof body.name === 'string' && body.name.trim() ? body.name.trim().slice(0, 120) : null;
  const code = typeof body.code === 'string' ? body.code.trim() : '';
  if (!/^\d{6}$/.test(code)) throw new HttpError(422, 'otp_invalid', 'Enter the 6-digit code.');
  const row = await deps.store.latest(email);
  if (!row || !isActive(row, now)) throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');
  if (!(await codeMatches(code, row))) {
    const tries = await deps.store.registerFailure(row.id);
    if (tries >= SIGNIN_LIMITS.maxWrongTries) throw new HttpError(429, 'otp_too_many_attempts', 'Too many wrong codes. Ask for a new code.');
    throw new HttpError(400, 'otp_invalid', 'That code is wrong.');
  }
  if (!(await deps.store.markUsed(row.id))) throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');

  // Same as phone-otp: a fresh random password per sign-in, used once here.
  const password = randomPassword();
  let userId = await deps.auth.userIdForEmail(email);
  await requireCustomer(userId, deps.auth.accountKind, 'email');
  const isNew = !userId;
  if (userId) await deps.auth.setPassword(userId, password);
  else userId = await deps.auth.createUser(email, password, name);
  const phoneStatus: PhoneStatus = phone ? await deps.auth.setUnconfirmedPhone(userId, phone) : 'none';
  await deps.auth.markEmailVerified(userId);
  const session = await deps.auth.signIn(userId, email, password);
  log('info', 'email_otp.verified', { new_user: isNew, phone_status: phoneStatus });
  return { ...session, email, phone_status: phoneStatus };
}

async function setPhone(body: Record<string, unknown>, deps: EmailOtpDeps) {
  const userId = await deps.auth.caller();
  const phone = optionalPhone(body.phone);
  if (!phone) throw new HttpError(422, 'invalid_phone', 'Enter a valid 10-digit mobile number.');
  const status = await deps.auth.setUnconfirmedPhone(userId, phone);
  if (status === 'in_use') throw new HttpError(409, 'phone_in_use', 'This number is already used by another account.');
  return { phone_status: status };
}

export async function handle(body: Record<string, unknown>, deps: EmailOtpDeps): Promise<unknown> {
  switch (body.action) {
    case 'send':
      return await send(body, deps);
    case 'verify':
      return await verify(body, deps);
    case 'set_phone':
      return await setPhone(body, deps);
    default:
      throw new HttpError(400, 'unknown_action');
  }
}
