// Supabase-backed ports for phone-otp and whatsapp-webhook (service role).
import { clientIp } from './security.ts';
import { createClient } from 'npm:@supabase/supabase-js@2.117.3';
import { type DbError, fromDbError, HttpError } from './http.ts';
import { requireEnv } from './env.ts';
import type { Db } from './db.ts';
import { log } from './log.ts';
import type { OtpDeps, OtpRow, OtpStore, SignInPort } from '../phone-otp/handler.ts';
import { dbDirectory, messagingMode, sendersFromEnv, whatsappFallbackWithoutOptIn } from './messaging.ts';
import { requireUserId, serviceDb } from './db.ts';

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const COLUMNS = 'id, phone, code_hash, salt, code_enc, channel_sent, attempts, expires_at, used_at, cancelled_at, sms_resent_at, created_at';

export function supabaseOtpStore(db: Db): OtpStore {
  const client = createClient(requireEnv('SUPABASE_URL'), requireEnv('SUPABASE_SERVICE_ROLE_KEY'), opts);
  const table = () => client.from('phone_otp_codes');
  const check = (error: unknown) => {
    if (error) throw fromDbError(error as DbError);
  };
  return {
    async latest(phone) {
      const { data, error } = await table().select(COLUMNS).eq('phone', phone).order('created_at', { ascending: false }).limit(1).maybeSingle();
      check(error);
      return (data as OtpRow | null) ?? null;
    },
    async byId(id) {
      const { data, error } = await table().select(COLUMNS).eq('id', id).maybeSingle();
      check(error);
      return (data as OtpRow | null) ?? null;
    },
    async countForPhone(phone, since) {
      const { count, error } = await table().select('id', { count: 'exact', head: true }).eq('phone', phone).gte('created_at', since.toISOString());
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
    async update(id, fields) {
      const { error } = await table().update(fields).eq('id', id);
      check(error);
    },
    async cancelActive(phone) {
      const { error } = await table()
        .update({ cancelled_at: new Date().toISOString(), code_enc: null })
        .eq('phone', phone).is('used_at', null).is('cancelled_at', null).gt('expires_at', new Date().toISOString());
      check(error);
    },
    registerFailure: (id) => db.rpc<number>('phone_otp_register_failure', { p_id: id }),
    markUsed: async (id) => (await db.rpc<boolean>('phone_otp_mark_used', { p_id: id })) === true,
  };
}

/** Finds or creates the login for a phone and signs in server-side (as firebase-phone-auth does). */
export function supabaseSignInPort(db: Db, req?: Request): SignInPort {
  const url = requireEnv('SUPABASE_URL');
  const admin = createClient(url, requireEnv('SUPABASE_SERVICE_ROLE_KEY'), opts);
  const fail = (what: string, error: { message: string }) => {
    log('error', `phone_otp.${what}_failed`, { error: error.message });
    return new HttpError(502, 'sign_in_unavailable', 'Sign-in is not available right now. Please try again.');
  };
  return {
    userIdForPhone: (phone) => db.rpc<string | null>('auth_user_id_for_phone', { p_phone: phone }),
    accountKind: (userId) => db.rpc<string>('account_kind_of', { p_user: userId }),
    caller: req ? () => requireUserId(req) : undefined,
    async confirmPhone(userId, phone) {
      // Auth reports a number taken by another login as a bare 500
      // "Error updating user" (users_phone_key), so check first.
      const owner = await db.rpc<string | null>('auth_user_id_for_phone', { p_phone: phone });
      if (owner && owner !== userId) throw new HttpError(409, 'phone_in_use', 'This number is linked to another account.');
      const { error } = await admin.auth.admin.updateUserById(userId, { phone, phone_confirm: true });
      if (!error) return;
      if (/already|exists|registered|unique|duplicate|users_phone_key/i.test(error.message)) {
        throw new HttpError(409, 'phone_in_use', 'This number is linked to another account.');
      }
      throw fail('confirm_phone', error);
    },
    async createUser(phone, password) {
      const { data, error } = await admin.auth.admin.createUser({ phone, password, phone_confirm: true });
      if (error || !data.user) throw fail('create_user', error ?? { message: 'no user' });
      return data.user.id;
    },
    async setPassword(userId, password) {
      const { error } = await admin.auth.admin.updateUserById(userId, { password, phone_confirm: true });
      if (error) throw fail('set_password', error);
    },
    async signIn(phone, password) {
      const anon = createClient(url, requireEnv('SUPABASE_ANON_KEY'), opts);
      const { data, error } = await anon.auth.signInWithPassword({ phone, password });
      if (error || !data.session) throw fail('sign_in', error ?? { message: 'no session' });
      return {
        access_token: data.session.access_token,
        refresh_token: data.session.refresh_token,
        expires_in: data.session.expires_in,
        user_id: data.session.user.id,
      };
    },
  };
}

/** Production wiring for phone-otp (and the webhook's SMS fallback). */
export function otpDeps(req?: Request, body: Record<string, unknown> = {}): OtpDeps {
  const db = serviceDb();
  const dir = dbDirectory(db);
  const senders = sendersFromEnv(undefined, dir);
  const device = typeof body.device_id === 'string' ? body.device_id.slice(0, 200) : null;
  const ip = req ? clientIp(req) : null;
  return {
    store: supabaseOtpStore(db),
    auth: supabaseSignInPort(db, req),
    dir,
    mode: messagingMode(),
    whatsapp: senders.find((s) => s.channel === 'whatsapp'),
    sms: senders.find((s) => s.channel === 'sms'),
    optedIn: async (phone) => (await db.rpc<boolean>('whatsapp_opt_in_for_phone', { p_phone: phone })) === true,
    whatsappWithoutOptIn: whatsappFallbackWithoutOptIn(),
    secret: Deno.env.get('OTP_SECRET') || requireEnv('SUPABASE_SERVICE_ROLE_KEY'),
    client: { ip, device },
  };
}

