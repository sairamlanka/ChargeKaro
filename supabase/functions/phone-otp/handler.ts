// Phone sign-in codes sent by ChargeKaro itself. Customers who opted in to WhatsApp
// (profiles.whatsapp_opt_in or the app's checkbox) get WhatsApp first and SMS as fallback;
// everyone else gets SMS only (see WHATSAPP_FALLBACK_WITHOUT_OPT_IN). WhatsApp goes through
// Meta's Cloud API, SMS through MSG91.
//
//   POST { action: 'send', phone, device_id? }        -> { channel, expires_in, sms_fallback_after }
//   POST { action: 'resend_sms', phone, device_id? }  -> { channel: 'sms' }   same code, once, after 20 s
//   POST { action: 'verify', phone, code }            -> Supabase session (like firebase-phone-auth)
//
// The code is made here (crypto random, 6 digits), stored only as a salted
// SHA-256 hash plus an AES-GCM copy (for the SMS resend) that is cleared once
// the code is used or cancelled. Codes last 5 minutes, work once, and 5 wrong
// tries cancel them. Limits: per phone 1 per 60 s, 5 per hour, 10 per day;
// per IP and per device 10 per hour. Only +91 mobiles (10 digits, 6-9 first)
// are accepted; in MESSAGING_MODE=demo only numbers in messaging_test_numbers
// (which may be non-Indian test numbers) are messaged at all.
// Never log the code or a full phone number.
import { HttpError, timingSafeEqual } from '../_shared/http.ts';
import { log } from '../_shared/log.ts';
import { maskPhone, type MessageSender, type MessagingDirectory, type MessagingMode, otpMessage } from '../_shared/messaging.ts';
import { randomPassword, requireCustomer, type Session } from '../firebase-phone-auth/handler.ts';

export const OTP_TTL_SECONDS = 5 * 60;
export const MAX_WRONG_TRIES = 5;
export const SMS_FALLBACK_AFTER_SECONDS = 20;
export const LIMITS = {
  phoneGapSeconds: 60,
  phonePerHour: 5,
  phonePerDay: 10,
  clientPerHour: 10,
} as const;

export interface OtpRow {
  id: string;
  phone: string;
  code_hash: string;
  salt: string;
  code_enc: string | null;
  channel_sent: string[];
  attempts: number;
  expires_at: string;
  used_at: string | null;
  cancelled_at: string | null;
  sms_resent_at: string | null;
  created_at: string;
}

export interface OtpStore {
  /** Newest code for the phone, or null. */
  latest(phone: string): Promise<OtpRow | null>;
  byId(id: string): Promise<OtpRow | null>;
  countForPhone(phone: string, since: Date): Promise<number>;
  countForClient(column: 'ip_hash' | 'device_hash', hash: string, since: Date): Promise<number>;
  insert(row: Omit<OtpRow, 'id' | 'created_at' | 'used_at' | 'cancelled_at' | 'sms_resent_at' | 'attempts' | 'channel_sent'> & {
    created_at: string;
    ip_hash: string | null;
    device_hash: string | null;
  }): Promise<string>;
  update(id: string, fields: Record<string, unknown>): Promise<void>;
  /** Cancels any still-active codes for the phone (a new one replaces them). */
  cancelActive(phone: string): Promise<void>;
  /** +1 wrong try; cancels at 5. Returns the new count. */
  registerFailure(id: string): Promise<number>;
  /** Single use: false if it was already used, cancelled or expired. */
  markUsed(id: string): Promise<boolean>;
}

export interface SignInPort {
  userIdForPhone(phone: string): Promise<string | null>;
  /** account_kind_of: 'platform', 'business' or 'customer'. */
  accountKind(userId: string): Promise<string>;
  createUser(phone: string, password: string): Promise<string>;
  setPassword(userId: string, password: string): Promise<void>;
  signIn(phone: string, password: string): Promise<Session>;
  /** link_*: the signed-in caller (from the request's JWT). */
  caller?(): Promise<string>;
  /** link_verify: sets [phone] on that login, confirmed. Throws phone_in_use if another login has it. */
  confirmPhone?(userId: string, phone: string): Promise<void>;
}

export interface OtpDeps {
  store: OtpStore;
  auth: SignInPort;
  dir: MessagingDirectory;
  mode: MessagingMode;
  whatsapp?: MessageSender;
  sms?: MessageSender;
  /** Has the login with this phone opted in to WhatsApp (profiles.whatsapp_opt_in)? */
  optedIn?: (phone: string) => Promise<boolean>;
  /** WHATSAPP_FALLBACK_WITHOUT_OPT_IN: WhatsApp when SMS fails even without opt-in (default off). */
  whatsappWithoutOptIn?: boolean;
  /** Server-side secret for the encrypted code copy and the IP/device hashes. */
  secret: string;
  now?: () => Date;
  client?: { ip?: string | null; device?: string | null };
}

// ---------------------------------------------------------------------------
// Pure helpers (unit-tested)
// ---------------------------------------------------------------------------

const INDIAN_MOBILE = /^\+91[6-9]\d{9}$/;
const E164 = /^\+[1-9]\d{7,14}$/;

/** "98765 43210", "919876543210", "+91 98765-43210" -> "+919876543210"; other input as +digits or null. */
export function toE164(input: unknown): string | null {
  if (typeof input !== 'string') return null;
  const raw = input.trim().replace(/[\s()-]/g, '');
  if (!raw) return null;
  if (raw.startsWith('+')) return E164.test(raw) ? raw : null;
  const digits = raw.replace(/^0+/, '');
  if (!/^\d+$/.test(digits)) return null;
  if (digits.length === 10) return `+91${digits}`;
  if (digits.length === 12 && digits.startsWith('91')) return `+${digits}`;
  return null;
}

export function isIndianMobile(phone: string): boolean {
  return INDIAN_MOBILE.test(phone);
}

/** Uniform random 6-digit code (rejection sampling, no modulo bias). */
export function generateCode(): string {
  const limit = Math.floor(0x1_0000_0000 / 1_000_000) * 1_000_000;
  const buf = new Uint32Array(1);
  for (;;) {
    crypto.getRandomValues(buf);
    if (buf[0] < limit) return String(buf[0] % 1_000_000).padStart(6, '0');
  }
}

export function randomSalt(): string {
  return toHex(crypto.getRandomValues(new Uint8Array(16)));
}

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

export async function sha256Hex(text: string): Promise<string> {
  return toHex(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))));
}

/** SHA-256 of salt + code. */
export function hashCode(code: string, salt: string): Promise<string> {
  return sha256Hex(`${salt}:${code}`);
}

export async function codeMatches(code: string, row: Pick<OtpRow, 'code_hash' | 'salt'>): Promise<boolean> {
  return timingSafeEqual(await hashCode(code, row.salt), row.code_hash);
}

/** IP / device id -> keyed hash (never stored in the clear). */
export function hashClient(value: string, secret: string): Promise<string> {
  return sha256Hex(`client:${secret}:${value}`);
}

async function aesKey(secret: string): Promise<CryptoKey> {
  const raw = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`phone-otp:${secret}`));
  return crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

function b64(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes));
}

function unb64(s: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}

export async function encryptCode(code: string, secret: string): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await aesKey(secret), new TextEncoder().encode(code)));
  return `${b64(iv)}.${b64(ct)}`;
}

export async function decryptCode(enc: string, secret: string): Promise<string> {
  const [iv, ct] = enc.split('.');
  const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: unb64(iv) }, await aesKey(secret), unb64(ct));
  return new TextDecoder().decode(pt);
}

export function isActive(row: OtpRow, now: Date): boolean {
  return !row.used_at && !row.cancelled_at && new Date(row.expires_at).getTime() > now.getTime();
}

/**
 * After the WhatsApp attempt: SMS straight away when WhatsApp is not set up or
 * Meta refused the message; otherwise wait (the app offers "Send by SMS
 * instead" after 20 s, and the webhook sends SMS if Meta reports a failure).
 */
export function fallbackDecision(whatsapp: { configured: boolean; sent: boolean }): 'sms_now' | 'wait' {
  return whatsapp.configured && whatsapp.sent ? 'wait' : 'sms_now';
}

export interface RateCheck {
  latest: OtpRow | null;
  perHour: number;
  perDay: number;
  clientPerHour: number;
}

/** Throws 429 with a code the app explains, or returns normally. */
export function enforceLimits(c: RateCheck, now: Date): void {
  if (c.latest) {
    const gap = (now.getTime() - new Date(c.latest.created_at).getTime()) / 1000;
    if (gap < LIMITS.phoneGapSeconds) {
      throw new HttpError(429, 'otp_wait', `Please wait ${Math.ceil(LIMITS.phoneGapSeconds - gap)} seconds before asking for another code.`);
    }
  }
  if (c.perHour >= LIMITS.phonePerHour || c.perDay >= LIMITS.phonePerDay) {
    throw new HttpError(429, 'otp_rate_limited', 'Too many codes requested for this number. Please try again later.');
  }
  if (c.clientPerHour >= LIMITS.clientPerHour) {
    throw new HttpError(429, 'otp_rate_limited', 'Too many codes requested from this device. Please try again later.');
  }
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

async function resolvePhone(input: unknown, deps: OtpDeps): Promise<string> {
  const phone = toE164(input);
  if (!phone) throw new HttpError(422, 'invalid_phone', 'Enter a valid 10-digit mobile number.');
  if (deps.mode === 'demo') {
    if (!(await deps.dir.isTestNumber(phone))) {
      throw new HttpError(403, 'demo_number_not_allowed', 'Sign-in by code is in test mode; this number is not on the test list.');
    }
    return phone;
  }
  if (!isIndianMobile(phone)) throw new HttpError(422, 'invalid_phone', 'Enter a valid 10-digit Indian mobile number.');
  return phone;
}

async function trySend(sender: MessageSender | undefined, phone: string, code: string): Promise<string | null> {
  if (!sender) return null;
  try {
    return await sender.send(otpMessage(phone, code));
  } catch (err) {
    log('warn', 'phone_otp.send_failed', { channel: sender.channel, phone_masked: maskPhone(phone), error: err instanceof Error ? err.message : 'error' });
    return null;
  }
}

/** Sends the stored code by SMS (resend_sms and the webhook's failure fallback). */
export async function sendStoredCodeBySms(row: OtpRow, deps: OtpDeps): Promise<{ channel: 'sms' }> {
  const now = deps.now?.() ?? new Date();
  if (!isActive(row, now) || !row.code_enc) throw new HttpError(400, 'otp_expired', 'The code has expired. Ask for a new one.');
  if (row.channel_sent.includes('sms')) throw new HttpError(409, 'sms_already_sent', 'The code was already sent by SMS.');
  if (!deps.sms) throw new HttpError(503, 'sms_unavailable', 'SMS is not available right now.');
  const code = await decryptCode(row.code_enc, deps.secret);
  const id = await trySend(deps.sms, row.phone, code);
  if (!id) throw new HttpError(502, 'otp_send_failed', 'The code could not be sent. Please try again.');
  await deps.store.update(row.id, { channel_sent: [...row.channel_sent, 'sms'], sms_message_id: id, sms_resent_at: now.toISOString() });
  return { channel: 'sms' };
}

async function send(body: Record<string, unknown>, deps: OtpDeps) {
  const now = deps.now?.() ?? new Date();
  if (!deps.whatsapp && !deps.sms) {
    // WHATSAPP_ENABLED and SMS_ENABLED are off: sign-in is by email (email-otp).
    throw new HttpError(503, 'phone_otp_disabled', 'Sign-in by mobile code is not available yet. Use your email.');
  }
  const phone = await resolvePhone(body.phone, deps);
  // Admin and business logins don't sign in here: refuse before any code.
  await requireCustomer(await deps.auth.userIdForPhone(phone), deps.auth.accountKind, 'number');
  const hourAgo = new Date(now.getTime() - 3600_000);
  const ipHash = deps.client?.ip ? await hashClient(deps.client.ip, deps.secret) : null;
  const deviceHash = deps.client?.device ? await hashClient(deps.client.device, deps.secret) : null;
  const [latest, perHour, perDay, ipCount, deviceCount] = await Promise.all([
    deps.store.latest(phone),
    deps.store.countForPhone(phone, hourAgo),
    deps.store.countForPhone(phone, new Date(now.getTime() - 86_400_000)),
    ipHash ? deps.store.countForClient('ip_hash', ipHash, hourAgo) : 0,
    deviceHash ? deps.store.countForClient('device_hash', deviceHash, hourAgo) : 0,
  ]);
  enforceLimits({ latest, perHour, perDay, clientPerHour: Math.max(ipCount, deviceCount) }, now);

  await deps.store.cancelActive(phone);
  const code = generateCode();
  const salt = randomSalt();
  const id = await deps.store.insert({
    phone,
    code_hash: await hashCode(code, salt),
    salt,
    code_enc: await encryptCode(code, deps.secret),
    expires_at: new Date(now.getTime() + OTP_TTL_SECONDS * 1000).toISOString(),
    created_at: now.toISOString(),
    ip_hash: ipHash,
    device_hash: deviceHash,
  });

  const failed = async () => {
    await deps.store.update(id, { cancelled_at: now.toISOString(), code_enc: null });
    throw new HttpError(502, 'otp_send_failed', 'The code could not be sent. Please try again.');
  };
  const viaWhatsApp = async (waId: string) => {
    await deps.store.update(id, { channel_sent: ['whatsapp'], whatsapp_message_id: waId, delivery_status: 'sent' });
    log('info', 'phone_otp.sent', { channel: 'whatsapp', phone_masked: maskPhone(phone) });
  };
  const viaSms = async (smsId: string, note: string) => {
    await deps.store.update(id, { channel_sent: ['sms'], sms_message_id: smsId, sms_resent_at: now.toISOString() });
    log('info', 'phone_otp.sent', { channel: 'sms', phone_masked: maskPhone(phone), note });
  };

  // Opted in (the app's checkbox, or the saved profile): WhatsApp first.
  const optedIn = body.whatsapp_opt_in === true || (await deps.optedIn?.(phone).catch(() => false)) === true;
  if (optedIn) {
    const waId = await trySend(deps.whatsapp, phone, code);
    if (fallbackDecision({ configured: !!deps.whatsapp, sent: !!waId }) === 'wait') {
      await viaWhatsApp(waId!);
      return { channel: 'whatsapp', expires_in: OTP_TTL_SECONDS, sms_fallback_after: deps.sms ? SMS_FALLBACK_AFTER_SECONDS : null };
    }
    const smsId = await trySend(deps.sms, phone, code);
    if (!smsId) return await failed();
    await viaSms(smsId, deps.whatsapp ? 'whatsapp_failed' : 'whatsapp_not_configured');
    return { channel: 'sms', expires_in: OTP_TTL_SECONDS, sms_fallback_after: null };
  }

  // Not opted in: SMS only (Meta needs opt-in), unless WHATSAPP_FALLBACK_WITHOUT_OPT_IN.
  const smsId = await trySend(deps.sms, phone, code);
  if (smsId) {
    await viaSms(smsId, 'not_opted_in');
    return { channel: 'sms', expires_in: OTP_TTL_SECONDS, sms_fallback_after: null };
  }
  if (deps.whatsappWithoutOptIn) {
    const waId = await trySend(deps.whatsapp, phone, code);
    if (waId) {
      await viaWhatsApp(waId);
      return { channel: 'whatsapp', expires_in: OTP_TTL_SECONDS, sms_fallback_after: null };
    }
  }
  return await failed();
}

async function resendSms(body: Record<string, unknown>, deps: OtpDeps) {
  const now = deps.now?.() ?? new Date();
  const phone = await resolvePhone(body.phone, deps);
  const row = await deps.store.latest(phone);
  if (!row || !isActive(row, now)) throw new HttpError(400, 'otp_expired', 'The code has expired. Ask for a new one.');
  const age = (now.getTime() - new Date(row.created_at).getTime()) / 1000;
  if (age < SMS_FALLBACK_AFTER_SECONDS) {
    throw new HttpError(429, 'otp_wait', `Please wait ${Math.ceil(SMS_FALLBACK_AFTER_SECONDS - age)} seconds.`);
  }
  return sendStoredCodeBySms(row, deps);
}

/** The code for [phone] is right: marks it used (single use) or throws. */
async function useCode(phone: string, body: Record<string, unknown>, deps: OtpDeps, now: Date): Promise<void> {
  const code = typeof body.code === 'string' ? body.code.trim() : '';
  if (!/^\d{6}$/.test(code)) throw new HttpError(422, 'otp_invalid', 'Enter the 6-digit code.');
  const row = await deps.store.latest(phone);
  if (!row || !isActive(row, now)) throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');
  if (!(await codeMatches(code, row))) {
    const tries = await deps.store.registerFailure(row.id);
    if (tries >= MAX_WRONG_TRIES) {
      throw new HttpError(429, 'otp_too_many_attempts', 'Too many wrong codes. Ask for a new code.');
    }
    throw new HttpError(400, 'otp_invalid', 'That code is wrong.');
  }
  if (!(await deps.store.markUsed(row.id))) throw new HttpError(400, 'otp_expired', 'The code is wrong or has expired.');
}

async function verify(body: Record<string, unknown>, deps: OtpDeps) {
  const now = deps.now?.() ?? new Date();
  const phone = await resolvePhone(body.phone, deps);
  await useCode(phone, body, deps, now);

  // Same sign-in as firebase-phone-auth: a fresh random password per sign-in.
  const password = randomPassword();
  const userId = await deps.auth.userIdForPhone(phone);
  await requireCustomer(userId, deps.auth.accountKind, 'number');
  if (userId) await deps.auth.setPassword(userId, password);
  else await deps.auth.createUser(phone, password);
  const session = await deps.auth.signIn(phone, password);
  log('info', 'phone_otp.verified', { phone_masked: maskPhone(phone), new_user: !userId });
  return { ...session, phone };
}

// ---------------------------------------------------------------------------
// Verify and link: a signed-in customer confirms a mobile number for their
// own login (e.g. an account made by email). Same codes, channels and limits
// as sign-in; no new session and never a new login.
// ---------------------------------------------------------------------------

const linkedElsewhere = () => new HttpError(409, 'phone_in_use', 'This number is linked to another account.');

async function linkCaller(deps: OtpDeps): Promise<string> {
  if (!deps.auth.caller || !deps.auth.confirmPhone) throw new HttpError(503, 'link_unavailable', 'Verifying a number is not available right now.');
  return await deps.auth.caller();
}

async function linkSend(body: Record<string, unknown>, deps: OtpDeps) {
  const userId = await linkCaller(deps);
  const phone = await resolvePhone(body.phone, deps);
  const owner = await deps.auth.userIdForPhone(phone);
  if (owner && owner !== userId) throw linkedElsewhere();
  return await send({ ...body, phone }, deps);
}

async function linkVerify(body: Record<string, unknown>, deps: OtpDeps) {
  const now = deps.now?.() ?? new Date();
  const userId = await linkCaller(deps);
  const phone = await resolvePhone(body.phone, deps);
  await useCode(phone, body, deps, now);
  const owner = await deps.auth.userIdForPhone(phone);
  if (owner && owner !== userId) throw linkedElsewhere();
  await deps.auth.confirmPhone!(userId, phone);
  log('info', 'phone_otp.linked', { phone_masked: maskPhone(phone) });
  return { phone, verified: true };
}

export async function handle(body: Record<string, unknown>, deps: OtpDeps): Promise<unknown> {
  switch (body.action) {
    case 'link_send':
      return await linkSend(body, deps);
    case 'link_verify':
      return await linkVerify(body, deps);
    case 'send':
      return await send(body, deps);
    case 'resend_sms':
      return await resendSms(body, deps);
    case 'verify':
      return await verify(body, deps);
    default:
      throw new HttpError(400, 'unknown_action');
  }
}
