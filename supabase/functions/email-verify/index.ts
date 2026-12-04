// Customer email verification (signed-in customer, verify_jwt on). See handler.ts.
import { createClient } from 'npm:@supabase/supabase-js@2.117.3';
import { corsHeaders, type DbError, errorResponse, fromDbError, HttpError, json, readJson } from '../_shared/http.ts';
import { requireUserId, serviceDb } from '../_shared/db.ts';
import { requireEnv } from '../_shared/env.ts';
import { withLogging } from '../_shared/log.ts';
import { dbDirectory, emailMode, sendersFromEnv } from '../_shared/messaging.ts';
import { type EmailCodeRow, type EmailCodeStore, handle } from './handler.ts';

const COLUMNS = 'id, user_id, email, code_hash, salt, attempts, expires_at, used_at, cancelled_at, created_at';

function store(): EmailCodeStore {
  const db = serviceDb();
  const client = createClient(requireEnv('SUPABASE_URL'), requireEnv('SUPABASE_SERVICE_ROLE_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const table = () => client.from('email_verification_codes');
  const check = (error: unknown) => {
    if (error) throw fromDbError(error as DbError);
  };
  return {
    contact: (userId) => db.rpc<{ email: string | null; verified: boolean } | null>('customer_contact_email', { p_user: userId }),
    async latest(userId) {
      const { data, error } = await table().select(COLUMNS).eq('user_id', userId).order('created_at', { ascending: false }).limit(1).maybeSingle();
      check(error);
      return (data as EmailCodeRow | null) ?? null;
    },
    async countSince(userId, since) {
      const { count, error } = await table().select('id', { count: 'exact', head: true }).eq('user_id', userId).gte('created_at', since.toISOString());
      check(error);
      return count ?? 0;
    },
    async insert(row) {
      const { data, error } = await table().insert(row).select('id').single();
      check(error);
      return (data as { id: string }).id;
    },
    async cancelActive(userId) {
      const { error } = await table().update({ cancelled_at: new Date().toISOString() })
        .eq('user_id', userId).is('used_at', null).is('cancelled_at', null);
      check(error);
    },
    async cancel(id) {
      const { error } = await table().update({ cancelled_at: new Date().toISOString() }).eq('id', id);
      check(error);
    },
    registerFailure: (id) => db.rpc<number>('email_code_register_failure', { p_id: id }),
    confirm: async (id) => (await db.rpc<boolean>('confirm_email_code', { p_id: id })) === true,
  };
}

Deno.serve(withLogging('email-verify', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const userId = await requireUserId(req);
    const body = await readJson<Record<string, unknown>>(req);
    // EMAIL_MODE=live: any address, no test list, no demo log.
    const mode = emailMode();
    // The real sender, without the demo gate: the handler applies the demo rule itself.
    const email = sendersFromEnv((n) => (n === 'MESSAGING_MODE' ? 'live' : Deno.env.get(n))).find((s) => s.channel === 'email');
    return json(await handle(body, { userId, store: store(), dir: dbDirectory(serviceDb()), mode, email }));
  } catch (err) {
    return errorResponse(err);
  }
}));
