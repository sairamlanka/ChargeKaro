// Customer sign-in by email code (20261116000100_email_signin.sql).
import { test, after, describe } from 'node:test';
import assert from 'node:assert/strict';
import { as, closePool, createUser, one, rejectsWith, rpc, sql } from './lib/db.mjs';

after(closePool);

const insertCode = async (email, minutes = 10) => (await sql(
  `insert into public.email_otp_codes (email, code_hash, salt, expires_at)
   values ($1, 'h', 's', now() + make_interval(mins => $2)) returning id`, [email, minutes]))[0].id;

describe('email sign-in', () => {
  test('service role only; codes are single use, 5 tries cancel, expired ones fail', async () => {
    const u = await createUser('customer');
    await rejectsWith(as(u.id, (q) => q(`select * from public.email_otp_codes`)), { sqlstate: '42501' });
    await rejectsWith(rpc('anon', 'auth_user_id_for_email', ['x@example.com']), { sqlstate: '42501' });
    await rejectsWith(rpc(u.id, 'email_otp_mark_used', ['00000000-0000-0000-0000-000000000000']), { sqlstate: '42501' });

    const id = await insertCode('ravi@example.com');
    assert.equal(await rpc('service', 'email_otp_mark_used', [id]), true);
    assert.equal(await rpc('service', 'email_otp_mark_used', [id]), false);
    assert.equal((await one(`select code_hash from public.email_otp_codes where id = $1`, [id])).code_hash, '');

    const wrong = await insertCode('ravi@example.com');
    for (let i = 1; i <= 5; i++) assert.equal(await rpc('service', 'email_otp_register_failure', [wrong]), i);
    assert.equal(await rpc('service', 'email_otp_mark_used', [wrong]), false);
    assert.equal(await rpc('service', 'email_otp_mark_used', [await insertCode('ravi@example.com', -1)]), false);
    await rejectsWith(sql(`insert into public.email_otp_codes (email, code_hash, salt, expires_at) values ('Upper@X.com', 'h', 's', now())`),
      { sqlstate: '23514' });
  });

  test('finds the login by email in any case, and marks the sign-in email verified', async () => {
    const u = await createUser('customer');
    assert.equal(await rpc('service', 'auth_user_id_for_email', [u.email.toUpperCase()]), u.id);
    assert.equal(await rpc('service', 'auth_user_id_for_email', ['nobody@example.com']), null);
    await rpc('service', 'mark_signin_email_verified', [u.id]);
    assert.ok((await one(`select email_verified_at from public.profiles where id = $1`, [u.id])).email_verified_at);
  });

  test('retention wipes and deletes sign-in codes', async () => {
    const old = await insertCode('old@example.com', -1);
    await sql(`update public.email_otp_codes set created_at = now() - interval '25 hours' where id = $1`, [old]);
    const expired = await insertCode('exp@example.com', -1);
    const out = await rpc('service', 'run_data_retention', ['frequent']);
    assert.ok(out.signin_codes_deleted >= 1);
    assert.equal((await sql(`select 1 from public.email_otp_codes where id = $1`, [old])).length, 0);
    assert.equal((await one(`select code_hash from public.email_otp_codes where id = $1`, [expired])).code_hash, '');
  });
});
