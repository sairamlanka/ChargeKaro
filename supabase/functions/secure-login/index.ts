// Admin / business app password sign-in (verify_jwt off). See handler.ts.
import { createClient } from 'npm:@supabase/supabase-js@2.117.3';
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { requireEnv } from '../_shared/env.ts';
import { log, withLogging } from '../_shared/log.ts';
import { clientIp, securityDb, sendAlert } from '../_shared/security.ts';
import { handleLogin, type LoginSession } from './handler.ts';

const opts = { auth: { persistSession: false, autoRefreshToken: false } };

Deno.serve(withLogging('secure-login', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const body = await readJson<Record<string, unknown>>(req);
    const db = securityDb();
    const ip = clientIp(req);
    const session = await handleLogin(body, {
      ip,
      checkBlocks: (v) => db.rpc('security_check_blocks', { p_ip: v.ip, p_email: v.email, p_device: v.device }),
      rateLimitOk: (key) => db.rpc<boolean>('security_rate_limit', { p_bucket: 'login_ip', p_key: key, p_max: 30, p_window_seconds: 600 }),
      async signIn(email, password) {
        const anon = createClient(requireEnv('SUPABASE_URL'), requireEnv('SUPABASE_ANON_KEY'), opts);
        const { data, error } = await anon.auth.signInWithPassword({ email, password });
        if (error || !data.session) {
          // 400 = wrong credentials; anything else is an outage, not a failed try.
          if (error && error.status && error.status >= 500) {
            log('error', 'secure_login.auth_unavailable', { status: error.status });
            throw new HttpError(502, 'sign_in_unavailable', 'Sign-in is not available right now. Please try again.');
          }
          if (error && /locked|too many/i.test(error.message)) {
            throw new HttpError(429, 'account_locked', 'Too many failed sign-ins. Try again in 15 minutes.');
          }
          return null;
        }
        return data.session as unknown as LoginSession;
      },
      recordAttempt: (a) => db.rpc('security_login_attempt', {
        p_email: a.email, p_success: a.success, p_user: a.userId, p_ip: ip, p_device: a.device,
        p_device_name: a.deviceName, p_app: a.app, p_reason: a.reason,
      }),
      isUserBlocked: async (id) => (await db.rpc<{ blocked: boolean }>('security_check_blocks', { p_user: id })).blocked,
      alert: async (subject, lines, alsoTo) => {
        await sendAlert(subject, lines, { alsoTo });
      },
    });
    return json(session);
  } catch (err) {
    return errorResponse(err);
  }
}));
