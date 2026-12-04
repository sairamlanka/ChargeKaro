// Shared security checks for Edge Functions (2026-11-20 hardening):
// CORS allow-list, client IP, blocks, rate limits, replay protection
// (nonce + timestamp), security events and alert emails.
//
// Secrets / settings (all optional):
//   CORS_ALLOWED_ORIGINS   comma list of web origins allowed to call functions.
//                          Default: the Netlify admin site. Add the website
//                          domain here once it exists.
//   CORS_ALLOW_LOCALHOST   'false' to refuse http://localhost:* (default allowed,
//                          for `flutter run -d chrome`).
//   REPLAY_PROTECTION      'enforce' rejects requests without a fresh
//                          x-ck-nonce / x-ck-ts; anything else only logs them.
//   SECURITY_ALERT_EMAIL   where failed-login / new-device / suspicious
//                          activity alerts go.

import { createClient } from 'npm:@supabase/supabase-js@2.117.3';
import { HttpError } from './http.ts';
import { log } from './log.ts';
import { BrevoEmailSender, type MessageSender, ResendEmailSender } from './messaging.ts';

type Env = (name: string) => string | undefined;
const denoEnv: Env = (n) => Deno.env.get(n);

export { allowedOrigins, corsFor, DEFAULT_ALLOWED_ORIGINS, originAllowed } from './cors.ts';

/** Client IP as forwarded by the Supabase edge (Cloudflare header first). */
export function clientIp(req: Request): string | null {
  const ip = req.headers.get('cf-connecting-ip') ||
    req.headers.get('x-forwarded-for')?.split(',')[0]?.trim() ||
    req.headers.get('x-real-ip') || null;
  return ip ? ip.slice(0, 64) : null;
}

export function deviceId(req: Request, body?: Record<string, unknown>): string | null {
  const v = (typeof body?.device_id === 'string' ? body.device_id : null) ?? req.headers.get('x-ck-device');
  return v && /^[A-Za-z0-9._:-]{4,100}$/.test(v) ? v : null;
}

/** The service-role RPCs from 20261120000200_security_center.sql. */
export interface SecurityPort {
  rpc<T = unknown>(fn: string, args?: Record<string, unknown>): Promise<T>;
}

let cached: SecurityPort | null = null;
export function securityDb(): SecurityPort {
  if (cached) return cached;
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) throw new Error('Missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY');
  const client = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  cached = {
    async rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      const { data, error } = await client.rpc(fn, args);
      if (error) throw new Error(`${fn}: ${error.message}`);
      return data as T;
    },
  };
  return cached;
}

export interface SecurityEvent {
  kind: string;
  severity?: 'info' | 'warning' | 'critical';
  userId?: string | null;
  subject?: string | null;
  ip?: string | null;
  device?: string | null;
  app?: string | null;
  details?: Record<string, unknown>;
  action?: 'logged' | 'blocked' | 'locked' | 'captcha' | 'alerted';
}

/** Records a security event. Never throws: logging must not break the request. */
export async function recordEvent(e: SecurityEvent, db: SecurityPort = securityDb()): Promise<void> {
  try {
    await db.rpc('security_record_event', {
      p_kind: e.kind,
      p_severity: e.severity ?? 'warning',
      p_user: e.userId ?? null,
      p_subject: e.subject ?? null,
      p_ip: e.ip ?? null,
      p_device: e.device ?? null,
      p_app: e.app ?? null,
      p_details: e.details ?? {},
      p_action: e.action ?? 'logged',
    });
  } catch (err) {
    log('error', 'security.event_failed', { kind: e.kind, error: String(err) });
  }
}

/** Throws 403 blocked when any of the values is blocked. */
export async function requireNotBlocked(
  v: { ip?: string | null; email?: string | null; phone?: string | null; userId?: string | null; device?: string | null },
  db: SecurityPort = securityDb(),
): Promise<void> {
  const r = await db.rpc<{ blocked: boolean; kind?: string; until?: string | null }>('security_check_blocks', {
    p_ip: v.ip ?? null,
    p_email: v.email?.toLowerCase() ?? null,
    p_phone: v.phone ?? null,
    p_user: v.userId ?? null,
    p_device: v.device ?? null,
  });
  if (r?.blocked) {
    throw new HttpError(403, 'blocked', r.kind === 'email' && r.until
      ? 'Too many failed attempts. Try again in 15 minutes.'
      : 'This request is blocked. Contact ChargeKaro support.');
  }
}

/** Throws 409 rate_limited (and logs an event) past `max` calls per window. */
export async function rateLimit(
  bucket: string,
  key: string | null,
  max: number,
  windowSeconds: number,
  event: Omit<SecurityEvent, 'kind'> = {},
  db: SecurityPort = securityDb(),
): Promise<void> {
  if (!key) return;
  const ok = await db.rpc<boolean>('security_rate_limit', { p_bucket: bucket, p_key: key, p_max: max, p_window_seconds: windowSeconds });
  if (!ok) {
    await recordEvent({ ...event, kind: `rate_limit.${bucket}`, action: 'blocked', details: { ...(event.details ?? {}), max, windowSeconds } }, db);
    throw new HttpError(409, 'rate_limited', 'Too many requests. Please wait and try again.');
  }
}

export const REPLAY_WINDOW_MS = 5 * 60 * 1000;

/**
 * Replay protection: the apps send x-ck-nonce (random, used once) and
 * x-ck-ts (milliseconds since epoch). A request outside ±5 minutes or with
 * a nonce seen before is a replay. In 'log' mode (default) it is only
 * recorded; with REPLAY_PROTECTION=enforce it is refused with 401.
 */
export async function checkReplay(
  req: Request,
  scope: string,
  opts: { env?: Env; db?: SecurityPort; now?: number; userId?: string | null } = {},
): Promise<'ok' | 'missing' | 'stale' | 'replayed'> {
  const env = opts.env ?? denoEnv;
  const db = opts.db ?? securityDb();
  const enforce = env('REPLAY_PROTECTION') === 'enforce';
  const nonce = req.headers.get('x-ck-nonce');
  const ts = Number(req.headers.get('x-ck-ts'));
  const now = opts.now ?? Date.now();
  let verdict: 'ok' | 'missing' | 'stale' | 'replayed' = 'ok';
  if (!nonce || !Number.isFinite(ts) || ts <= 0) verdict = 'missing';
  else if (Math.abs(now - ts) > REPLAY_WINDOW_MS) verdict = 'stale';
  else if (!(await db.rpc<boolean>('security_claim_nonce', { p_nonce: nonce, p_scope: scope }))) verdict = 'replayed';
  if (verdict !== 'ok') {
    // Old app versions send no headers: log those quietly until enforcement.
    await recordEvent({
      kind: `replay.${verdict}`,
      severity: verdict === 'replayed' ? 'critical' : verdict === 'stale' ? 'warning' : 'info',
      userId: opts.userId ?? null,
      ip: clientIp(req),
      device: deviceId(req),
      details: { scope },
      action: enforce ? 'blocked' : 'logged',
    }, db);
    if (enforce) throw new HttpError(401, 'replay_rejected', 'This request has expired. Please try again.');
  }
  return verdict;
}

/** Email sender for internal alerts (bypasses the customer demo gate). */
export function alertSender(env: Env = denoEnv): MessageSender | null {
  const brevoKey = env('BREVO_API_KEY');
  const brevoFrom = env('BREVO_SENDER_EMAIL');
  if (brevoKey && brevoFrom) return new BrevoEmailSender(brevoKey, { email: brevoFrom, name: 'ChargeKaro Security' });
  const key = env('RESEND_API_KEY');
  const from = env('EMAIL_FROM');
  if (key && from) return new ResendEmailSender(key, from);
  return null;
}

const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

/** Sends an alert to SECURITY_ALERT_EMAIL (and optionally the affected user). Never throws. */
export async function sendAlert(
  subject: string,
  lines: string[],
  opts: { alsoTo?: string | null; env?: Env; sender?: MessageSender | null } = {},
): Promise<number> {
  const env = opts.env ?? denoEnv;
  const sender = opts.sender === undefined ? alertSender(env) : opts.sender;
  const to = [env('SECURITY_ALERT_EMAIL'), opts.alsoTo].filter((x): x is string => !!x && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(x));
  if (!sender || to.length === 0) {
    log('warn', 'security.alert_not_sent', { subject, reason: !sender ? 'no_email_provider' : 'no_recipient' });
    return 0;
  }
  const text = [...lines, '', 'If this was not you, change your password and contact ChargeKaro support.'].join('\n');
  const html = `<p>${lines.map(escapeHtml).join('<br>')}</p><p>If this was not you, change your password and contact ChargeKaro support.</p>`;
  let sent = 0;
  for (const addr of [...new Set(to.map((t) => t.toLowerCase()))]) {
    try {
      await sender.send({ to: addr, subject: `[ChargeKaro] ${subject}`, text, html });
      sent++;
    } catch (err) {
      log('error', 'security.alert_failed', { subject, error: String(err) });
    }
  }
  return sent;
}

/** Small input validators (injection-safe: strict shapes, length caps). */
export const valid = {
  uuid: (v: unknown) => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v),
  email: (v: unknown) => typeof v === 'string' && v.length <= 254 && /^[^@\s<>"']+@[^@\s<>"']+\.[^@\s<>"']{2,}$/.test(v),
  // deno-lint-ignore no-control-regex
  text: (v: unknown, max: number) => typeof v === 'string' && v.length <= max && !/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(v),
};

/** Cloudflare Turnstile check. True when the token is valid. */
export async function verifyCaptcha(token: unknown, ip: string | null, secret: string, fetchFn: typeof fetch = fetch): Promise<boolean> {
  if (typeof token !== 'string' || token.length < 10 || token.length > 2048) return false;
  try {
    const res = await fetchFn('https://challenges.cloudflare.com/turnstile/v0/siteverify', {
      method: 'POST',
      body: new URLSearchParams({ secret, response: token, ...(ip ? { remoteip: ip } : {}) }),
    });
    const body = await res.json().catch(() => ({})) as { success?: boolean };
    return body.success === true;
  } catch {
    return false;
  }
}

/**
 * Wraps the customer sign-in code endpoints (phone-otp, email-otp) with:
 *  * blocks: blocked IP, device, phone or email get 403;
 *  * captcha: after 3 code requests from one IP in an hour, a Turnstile
 *    token is required when CAPTCHA_SECRET is set (answer captcha_required);
 *    without the secret this is only logged;
 *  * signup bombing: more than 10 successful sign-ins from one IP in a day
 *    are refused and logged;
 *  * OTP bombing / brute force: the handler's own limits are logged as
 *    security events.
 */
export function withOtpGuard(
  channel: 'phone' | 'email',
  handler: (req: Request, body: Record<string, unknown>) => Promise<Response>,
  opts: { env?: Env; db?: SecurityPort; fetchFn?: typeof fetch } = {},
) {
  return async (req: Request, body: Record<string, unknown>): Promise<Response> => {
    const env = opts.env ?? denoEnv;
    const db = opts.db ?? securityDb();
    const ip = clientIp(req);
    const device = deviceId(req, body);
    const action = typeof body.action === 'string' ? body.action : '';
    const phone = channel === 'phone' && typeof body.phone === 'string' ? body.phone.replace(/[^\d+]/g, '').slice(0, 16) : null;
    const email = channel === 'email' && typeof body.email === 'string' ? body.email.trim().toLowerCase().slice(0, 254) : null;
    const subject = phone ?? email;
    const app = 'retail';

    await requireNotBlocked({ ip, phone, email, device }, db);

    if (action === 'send') {
      const soft = await db.rpc<boolean>('security_rate_limit', {
        p_bucket: `otp_soft_${channel}`, p_key: ip ?? device ?? 'unknown', p_max: 3, p_window_seconds: 3600,
      });
      if (!soft) {
        const secret = env('CAPTCHA_SECRET');
        if (secret) {
          if (!(await verifyCaptcha(body.captcha_token, ip, secret, opts.fetchFn))) {
            await recordEvent({ kind: 'otp.captcha_required', severity: 'warning', subject, ip, device, app, action: 'captcha' }, db);
            throw new HttpError(429, 'captcha_required', 'Please confirm you are not a robot.');
          }
        } else {
          await recordEvent({ kind: 'otp.many_requests', severity: 'info', subject, ip, device, app, details: { channel } }, db);
        }
      }
    }

    const res = await handler(req, body);
    const out = await res.clone().json().catch(() => null) as { error?: string } | null;
    const code = out?.error;
    if (code === 'otp_rate_limited' || code === 'rate_limited') {
      await recordEvent({ kind: 'otp.bombing', severity: 'warning', subject, ip, device, app, action: 'blocked', details: { channel } }, db);
    } else if (code === 'otp_too_many_attempts') {
      await recordEvent({ kind: 'otp.brute_force', severity: 'warning', subject, ip, device, app, action: 'blocked', details: { channel } }, db);
    } else if (res.ok && action === 'verify') {
      const ok = await db.rpc<boolean>('security_rate_limit', {
        p_bucket: 'signin_ip_day', p_key: ip ?? device ?? 'unknown', p_max: 10, p_window_seconds: 86400,
      });
      if (!ok) {
        await recordEvent({ kind: 'signup.bombing', severity: 'critical', subject, ip, device, app, action: 'blocked', details: { channel } }, db);
        throw new HttpError(429, 'rate_limited', 'Too many sign-ins from this network today. Please try again tomorrow.');
      }
    }
    return res;
  };
}
