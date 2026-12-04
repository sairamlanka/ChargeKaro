// Customer sign-in by email code (verify_jwt off). See handler.ts.
import { createClient } from 'npm:@supabase/supabase-js@2.117.3';
import { corsHeaders, type DbError, errorResponse, fromDbError, HttpError, json, readJson } from '../_shared/http.ts';
import { requireUserId, serviceDb } from '../_shared/db.ts';
import { requireEnv } from '../_shared/env.ts';
import { log, withLogging } from '../_shared/log.ts';
import { clientIp, deviceId, withOtpGuard } from '../_shared/security.ts';
import { dbDirectory, emailMode, sendersFromEnv } from '../_shared/messaging.ts';
import { type EmailAuthPort, handle, type SigninCodeRow, type SigninCodeStore } from './handler.ts';

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const COLUMNS = 'id, email, code_hash, salt, attempts, expires_at, used_at, cancelled_at, created_at';

function store(): SigninCodeStore {
  const db = serviceDb();
  const client = createClient(requireEnv('SUPABASE_URL'), requireEnv('SUPABASE_SERVICE_ROLE_KEY'), opts);
  const table = () => client.from('email_otp_codes');
  const check = (error: unknown) => {
    if (error) throw fromDbError(error as DbError);
  };
  return {
    async latest(email) {
      const { data, error } = await table().select(COLUMNS).eq('email', email).order('created_at', { ascending: false }).limit(1).maybeSingle();
      check(error);
      return (data as SigninCodeRow | null) ?? null;
    },
    async countForEmail(email, since) {
      const { count, error } = await table().select('id', { count: 'exact', head: true }).eq('email', email).gte('created_at', since.toISOString());
      check(error);
      return count ?? 0;
    },
    async countForClient(column, hash, since) {
      const { count, error } = await table().select('id', { count: 'exact', head: true }).eq(column, hash).gte('created_at', since.toISOString());
      check(error);
      return count ?? 0;
    },
    async insert(row) {
      const { data, error } = await table().insert(row).select('id').single();
      check(error);
      return (data as { id: string }).id;
    },
    async cancelActive(email) {
      const { error } = await table().update({ cancelled_at: new Date().toISOString() })
        .eq('email', email).is('used_at', null).is('cancelled_at', null);
      check(error);
    },
    async cancel(id) {
      const { error } = await table().update({ cancelled_at: new Date().toISOString() }).eq('id', id);
      check(error);
    },
    registerFailure: (id) => db.rpc<number>('email_otp_register_failure', { p_id: id }),
    markUsed: async (id) => (await db.rpc<boolean>('email_otp_mark_used', { p_id: id })) === true,
  };
}

function auth(req: Request): EmailAuthPort {
  const url = requireEnv('SUPABASE_URL');
  const admin = createClient(url, requireEnv('SUPABASE_SERVICE_ROLE_KEY'), opts);
  const db = serviceDb();
  const fail = (what: string, error: { message: string }) => {
    log('error', `email_otp.${what}_failed`, { error: error.message });
    return new HttpError(502, 'sign_in_unavailable', 'Sign-in is not available right now. Please try again.');
  };
  return {
    userIdForEmail: (email) => db.rpc<string | null>('auth_user_id_for_email', { p_email: email }),
    accountKind: (userId) => db.rpc<string>('account_kind_of', { p_user: userId }),
    async createUser(email, password, name) {
      const { data, error } = await admin.auth.admin.createUser({
        email, password, email_confirm: true, user_metadata: name ? { full_name: name } : {},
      });
      if (error || !data.user) throw fail('create_user', error ?? { message: 'no user' });
      return data.user.id;
    },
    async setPassword(userId, password) {
      const { error } = await admin.auth.admin.updateUserById(userId, { password, email_confirm: true });
      if (error) throw fail('set_password', error);
    },
    async setUnconfirmedPhone(userId, phone) {
      const { data } = await admin.auth.admin.getUserById(userId);
      const current = data?.user;
      if (current?.phone && current.phone_confirmed_at) return 'kept';
      if (current?.phone && `+${current.phone.replace(/^\+/, '')}` === phone) return 'saved';
      // Another login already has this number: Auth answers that with a bare
      // 500 "Error updating user" (users_phone_key), so check first.
      const owner = async () => await db.rpc<string | null>('auth_user_id_for_phone', { p_phone: phone });
      const before = await owner();
      if (before && before !== userId) return 'in_use';
      const { error } = await admin.auth.admin.updateUserById(userId, { phone });
      if (!error) return 'saved';
      if (/already|exists|registered|unique|duplicate|users_phone_key/i.test(error.message)) return 'in_use';
      const after = await owner().catch(() => null);
      if (after && after !== userId) return 'in_use';
      throw fail('set_phone', error);
    },
    markEmailVerified: (userId) => db.rpc('mark_signin_email_verified', { p_user: userId }).then(() => {}),
    async signIn(userId, email, password) {
      const anon = createClient(url, requireEnv('SUPABASE_ANON_KEY'), opts);
      // The account may own this address as its verified receipt email and
      // sign in with something else: use the login's own email, else phone.
      const { data: found } = await admin.auth.admin.getUserById(userId);
      const user = found?.user;
      const credentials = user?.email
        ? { email: user.email, password }
        : user?.phone
        ? { phone: user.phone, password }
        : { email, password };
      const { data, error } = await anon.auth.signInWithPassword(credentials);
      if (error || !data.session) throw fail('sign_in', error ?? { message: 'no session' });
      return {
        access_token: data.session.access_token,
        refresh_token: data.session.refresh_token,
        expires_in: data.session.expires_in,
        user_id: data.session.user.id,
      };
    },
    caller: () => requireUserId(req),
  };
}

Deno.serve(withLogging('email-otp', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const body = await readJson<Record<string, unknown>>(req);
    // The real sender: the handler applies the email demo rule itself.
    const email = sendersFromEnv((n) => (n === 'EMAIL_MODE' || n === 'MESSAGING_MODE' ? 'live' : Deno.env.get(n)))
      .find((s) => s.channel === 'email');
    const ip = clientIp(req);
    return await withOtpGuard('email', async (req, body) => {
      try {
        return json(await handle(body, {
          store: store(),
          auth: auth(req),
          dir: dbDirectory(serviceDb()),
          mode: emailMode(),
          email,
          secret: Deno.env.get('OTP_SECRET') || requireEnv('SUPABASE_SERVICE_ROLE_KEY'),
          client: { ip, device: deviceId(req, body) },
        }));
      } catch (err) {
        return errorResponse(err);
      }
    })(req, body);
  } catch (err) {
    return errorResponse(err);
  }
}));
