// Password sign-in for the admin and business apps, with:
//  * lockout: 5 wrong passwords for an email within 15 minutes lock it for
//    15 minutes (the access-token hook enforces the lock even against
//    direct Supabase Auth calls);
//  * an IP with 20 failures in an hour is blocked for an hour;
//  * blocked IPs, emails, users and devices are refused;
//  * alert emails: lockouts and IP blocks go to SECURITY_ALERT_EMAIL; a
//    sign-in from a new device goes to the user and SECURITY_ALERT_EMAIL.
// The answer never says whether the email exists.

import { HttpError } from '../_shared/http.ts';
import { valid } from '../_shared/security.ts';

export interface LoginSession {
  access_token: string;
  refresh_token: string;
  expires_in: number;
  expires_at?: number;
  token_type?: string;
  user: { id: string; email?: string | null; [k: string]: unknown };
}

export interface LoginDeps {
  ip: string | null;
  checkBlocks(v: { ip: string | null; email: string; device: string | null }): Promise<{ blocked: boolean; kind?: string; until?: string | null }>;
  rateLimitOk(key: string): Promise<boolean>;
  signIn(email: string, password: string): Promise<LoginSession | null>;
  recordAttempt(a: {
    email: string; success: boolean; userId: string | null; device: string | null; deviceName: string | null; app: string; reason: string | null;
  }): Promise<{ locked?: boolean; ip_blocked?: boolean; new_device?: boolean; failures?: number }>;
  isUserBlocked(userId: string): Promise<boolean>;
  alert(subject: string, lines: string[], alsoTo?: string | null): Promise<void>;
  now?: () => Date;
}

const APPS = new Set(['admin', 'business']);

export async function handleLogin(body: Record<string, unknown>, deps: LoginDeps): Promise<LoginSession> {
  const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : '';
  const password = typeof body.password === 'string' ? body.password : '';
  const app = typeof body.app === 'string' && APPS.has(body.app) ? body.app : null;
  const device = typeof body.device_id === 'string' && /^[A-Za-z0-9._:-]{4,100}$/.test(body.device_id) ? body.device_id : null;
  const deviceName = typeof body.device_name === 'string' && valid.text(body.device_name, 100) ? body.device_name.trim() : null;
  if (!valid.email(email) || password.length < 1 || password.length > 200 || !app) {
    throw new HttpError(422, 'invalid_request', 'Enter your email and password.');
  }

  const block = await deps.checkBlocks({ ip: deps.ip, email, device });
  if (block.blocked) {
    if (block.kind === 'email') throw new HttpError(429, 'account_locked', 'Too many failed sign-ins. Try again in 15 minutes.');
    throw new HttpError(403, 'blocked', 'Sign-in from here is blocked. Contact ChargeKaro support.');
  }
  if (deps.ip && !(await deps.rateLimitOk(deps.ip))) {
    throw new HttpError(429, 'rate_limited', 'Too many sign-in attempts. Please wait a few minutes.');
  }

  const session = await deps.signIn(email, password);
  const when = (deps.now?.() ?? new Date()).toISOString();
  if (!session) {
    const r = await deps.recordAttempt({ email, success: false, userId: null, device, deviceName, app, reason: 'invalid_credentials' });
    if (r.locked) {
      await deps.alert(`Account locked: ${app} sign-in`, [
        `5 wrong passwords were entered for ${email} in the ${app} app.`,
        `The account is locked for 15 minutes.`,
        `Time: ${when}`, `IP: ${deps.ip ?? 'unknown'}`, `Device: ${deviceName ?? device ?? 'unknown'}`,
      ], email);
      throw new HttpError(429, 'account_locked', 'Too many failed sign-ins. Try again in 15 minutes.');
    }
    if (r.ip_blocked) {
      await deps.alert('IP blocked after many failed sign-ins', [
        `IP ${deps.ip} had 20+ failed sign-ins in an hour (latest for ${email}, ${app} app). Blocked for 1 hour.`, `Time: ${when}`,
      ]);
    }
    throw new HttpError(400, 'invalid_credentials', 'Wrong email or password.');
  }

  if (await deps.isUserBlocked(session.user.id)) {
    throw new HttpError(403, 'blocked', 'This account is blocked. Contact ChargeKaro support.');
  }
  const r = await deps.recordAttempt({ email, success: true, userId: session.user.id, device, deviceName, app, reason: null });
  if (r.new_device) {
    await deps.alert(`New device signed in to the ${app} app`, [
      `${email} signed in to the ChargeKaro ${app} app from a new device.`,
      `Device: ${deviceName ?? device}`, `IP: ${deps.ip ?? 'unknown'}`, `Time: ${when}`,
    ], email);
  }
  return session;
}
