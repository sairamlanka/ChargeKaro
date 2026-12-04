// Security hardening (20261120000100..300): suspicious-activity centre,
// login lockout, new devices, nonces, scraping limits, MFA, grants, dev OTP.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  pool, rpc, sql, one, rejectsWith, closePool, createUser, createStaff, approvedStation, setFee,
} from './lib/db.mjs';

after(closePool);
before(() => setFee(0));

/** Runs one statement as `role` with the given JWT claims and request headers. */
async function asClaims(claims, text, params = [], headers = {}) {
  const client = await pool.connect();
  try {
    await client.query('begin');
    await client.query(`set local role ${claims.role === 'anon' ? 'anon' : claims.role === 'service_role' ? 'service_role' : 'authenticated'}`);
    await client.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
    await client.query(`select set_config('request.headers', $1, true)`, [JSON.stringify(headers)]);
    const rows = (await client.query(text, params)).rows;
    await client.query('commit');
    return rows;
  } catch (err) {
    await client.query('rollback');
    throw err;
  } finally {
    client.release();
  }
}

const service = (fn, args = []) =>
  asClaims({ role: 'service_role' }, `select public.${fn}(${args.map((_, i) => `$${i + 1}`).join(', ')}) as r`, args).then((r) => r[0].r);

describe('login lockout and new devices', () => {
  test('5 failures lock the email for 15 minutes and raise a critical event', async () => {
    const email = `victim-${randomUUID().slice(0, 8)}@example.com`;
    let last;
    for (let i = 0; i < 5; i++) last = await service('security_login_attempt', [email, false, null, '10.0.0.9', 'dev-aaaa', null, 'admin', 'invalid_credentials']);
    assert.equal(last.locked, true);
    assert.equal(last.alert, true);
    const pre = await service('security_login_precheck', [email.toUpperCase(), '10.0.0.10']);
    assert.deepEqual([pre.blocked, pre.kind], [true, 'email']);
    const ev = await one(`select severity, action_taken from public.security_events where kind = 'login.lockout' and subject like $1`, [email.slice(0, 2) + '***@%']);
    assert.deepEqual(ev, { severity: 'critical', action_taken: 'locked' });
  });

  test('20 failures from one IP block the IP', async () => {
    const ip = `10.9.${Math.floor(Math.random() * 200)}.${Math.floor(Math.random() * 200)}`;
    let last;
    for (let i = 0; i < 20; i++) last = await service('security_login_attempt', [`x${i}-${randomUUID().slice(0, 6)}@ex.com`, false, null, ip, null, null, 'business', 'invalid_credentials']);
    assert.equal(last.ip_blocked, true);
    assert.equal((await service('security_check_blocks', [ip])).blocked, true);
  });

  test('a second device is new; the first and repeat devices are not', async () => {
    const u = await createUser('owner');
    const first = await service('security_login_attempt', [u.email, true, u.id, '1.1.1.1', 'device-one', 'Pixel', 'business', null]);
    assert.equal(first.new_device, false);
    const second = await service('security_login_attempt', [u.email, true, u.id, '2.2.2.2', 'device-two', 'Laptop', 'business', null]);
    assert.equal(second.new_device, true);
    const again = await service('security_login_attempt', [u.email, true, u.id, '2.2.2.2', 'device-two', 'Laptop', 'business', null]);
    assert.equal(again.new_device, false);
  });

  test('clients cannot call the service RPCs', async () => {
    const u = await createUser('mallory');
    await rejectsWith(rpc(u.id, 'security_login_attempt', ['a@b.co', true, u.id, null, null, null, null, null]), { sqlstate: '42501' });
    await rejectsWith(rpc('anon', 'security_claim_nonce', ['abcdefghijklmnopqrstuvwxyz', 'x']), { sqlstate: '42501' });
    await rejectsWith(rpc(u.id, 'security_record_event', ['x', 'info', null, null, null, null, null, '{}', 'logged']), { sqlstate: '42501' });
  });
});

describe('nonces and rate limits', () => {
  test('a nonce works once', async () => {
    const n = randomUUID().replaceAll('-', '');
    assert.equal(await service('security_claim_nonce', [n, 'payments']), true);
    assert.equal(await service('security_claim_nonce', [n, 'payments']), false);
    assert.equal(await service('security_claim_nonce', ['short', 'payments']), false);
  });

  test('rate limit allows p_max hits per window', async () => {
    const key = randomUUID();
    const results = [];
    for (let i = 0; i < 4; i++) results.push(await service('security_rate_limit', ['t', key, 3, 60]));
    assert.deepEqual(results, [true, true, true, false]);
  });

  test('public search RPCs are rate limited per IP and blocked IPs get 403', async () => {
    const ip = `10.77.${Math.floor(Math.random() * 200)}.${Math.floor(Math.random() * 200)}`;
    const headers = { 'x-forwarded-for': `${ip}, 172.16.0.1` };
    await sql(`update public.platform_settings set value = value || '{"public_reads_per_minute": 3}' where key = 'security'`);
    try {
      for (let i = 0; i < 3; i++) await asClaims({ role: 'anon' }, `select public.get_booking_terms()`, [], headers);
      await rejectsWith(asClaims({ role: 'anon' }, `select public.get_booking_terms()`, [], headers), { status: 409, code: 'rate_limited' });
      const ev = await one(`select kind, action_taken from public.security_events where kind = 'scraping' and ip = $1`, [ip]);
      assert.deepEqual(ev, { kind: 'scraping', action_taken: 'blocked' });
    } finally {
      await sql(`update public.platform_settings set value = value || '{"public_reads_per_minute": 120}' where key = 'security'`);
    }
    const blocked = `10.78.${Math.floor(Math.random() * 200)}.1`;
    await sql(`insert into public.security_blocks (kind, value, reason) values ('ip', $1, 'test')`, [blocked]);
    await rejectsWith(asClaims({ role: 'anon' }, `select public.get_booking_terms()`, [], { 'cf-connecting-ip': blocked }), { status: 403, code: 'blocked' });
  });
});

describe('admin suspicious activity RPCs', () => {
  test('need security.read / security.manage; block and unblock are audited', async () => {
    const admin = await createStaff('super_admin');
    const nobody = await createUser('nobody');
    await rejectsWith(rpc(nobody.id, 'admin_security_overview'), { status: 403 });
    const overview = await rpc(admin.id, 'admin_security_overview');
    assert.equal(typeof overview.active_blocks, 'number');
    await rejectsWith(rpc(admin.id, 'admin_block', ['ip', 'not an ip', 'bad', 1]), { status: 422, code: 'invalid_value' });
    const phone = `+9190${String(Math.floor(Math.random() * 1e8)).padStart(8, '0')}`;
    const id = await rpc(admin.id, 'admin_block', ['phone', phone, 'OTP bombing', 24]);
    assert.equal((await service('security_check_blocks', [null, null, phone])).blocked, true);
    const blocks = await rpc(admin.id, 'admin_list_security_blocks', [true]);
    assert.ok(blocks.some((b) => b.id === id && b.active));
    await rpc(admin.id, 'admin_unblock', [id]);
    assert.equal((await service('security_check_blocks', [null, null, phone])).blocked, false);
    const audit = await sql(`select action from public.audit_logs where entity_id = $1 order by occurred_at`, [id]);
    assert.deepEqual(audit.map((a) => a.action), ['security.block', 'security.unblock']);
    const events = await rpc(admin.id, 'admin_list_security_events', [null, null, false, 10, 0]);
    assert.ok(Array.isArray(events));
  });
});

describe('access token hook', () => {
  test('blocked users get no token; locked emails cannot sign in with a password', async () => {
    const u = await createUser('owner');
    // The hook runs as supabase_auth_admin in Supabase; run as owner here.
    const run = (ev) => one(`select public.custom_access_token_hook($1) as r`, [JSON.stringify(ev)]).then((x) => x.r);
    assert.deepEqual((await run({ user_id: u.id, claims: { sub: u.id }, authentication_method: 'password' })).claims, { sub: u.id });
    await sql(`insert into public.security_blocks (kind, value, reason, automatic, expires_at) values ('email', lower($1), 'locked', true, now() + interval '15 minutes')`, [u.email]);
    assert.equal((await run({ user_id: u.id, claims: {}, authentication_method: 'password' })).error.http_code, 429);
    assert.ok((await run({ user_id: u.id, claims: {}, authentication_method: 'token_refresh' })).claims, 'existing sessions keep working');
    await sql(`insert into public.security_blocks (kind, value, reason) values ('user', $1, 'fraud')`, [u.id]);
    assert.equal((await run({ user_id: u.id, claims: {}, authentication_method: 'token_refresh' })).error.http_code, 403);
  });
});

describe('MFA for admins and owners', () => {
  test('a verified factor makes platform permissions need aal2', async () => {
    const admin = await createStaff('super_admin');
    const claims1 = { sub: admin.id, role: 'authenticated', aal: 'aal1' };
    const claims2 = { ...claims1, aal: 'aal2' };
    assert.equal(typeof (await asClaims(claims1, `select public.admin_security_overview() as r`))[0].r, 'object');
    await sql(`insert into auth.mfa_factors (user_id, status) values ($1, 'verified')`, [admin.id]);
    await rejectsWith(asClaims(claims1, `select public.admin_security_overview() as r`), { status: 403, code: 'mfa_required' });
    assert.equal(typeof (await asClaims(claims2, `select public.admin_security_overview() as r`))[0].r, 'object');
    const req = (await asClaims(claims1, `select public.my_security_requirements() as r`))[0].r;
    assert.deepEqual([req.is_platform_staff, req.has_verified_factor, req.mfa_satisfied], [true, true, false]);
  });

  test('owners need aal2 once enrolled; staff do not', async () => {
    const owner = await createUser('owner');
    const s = await approvedStation({ owner });
    const count = (claims) => asClaims(claims, `select count(*)::int n from public.stations where id = $1 and private.has_station_permission(id, 'station.edit')`, [s.stationId]).then((r) => r[0].n);
    assert.equal(await count({ sub: owner.id, role: 'authenticated', aal: 'aal1' }), 1);
    await sql(`insert into auth.mfa_factors (user_id, status) values ($1, 'verified')`, [owner.id]);
    assert.equal(await count({ sub: owner.id, role: 'authenticated', aal: 'aal1' }), 0);
    assert.equal(await count({ sub: owner.id, role: 'authenticated', aal: 'aal2' }), 1);
  });

  test('mfa_required makes every admin need aal2, and only an aal2 admin can switch it on', async () => {
    const admin = await createStaff('super_admin');
    await rejectsWith(asClaims({ sub: admin.id, role: 'authenticated', aal: 'aal1' }, `select public.admin_set_mfa_required(true)`), { status: 409, code: 'enrol_first' });
    await asClaims({ sub: admin.id, role: 'authenticated', aal: 'aal2' }, `select public.admin_set_mfa_required(true)`);
    try {
      const other = await createStaff('super_admin');
      await rejectsWith(asClaims({ sub: other.id, role: 'authenticated', aal: 'aal1' }, `select public.admin_security_overview()`), { status: 403, code: 'mfa_required' });
    } finally {
      await sql(`update public.platform_settings set value = value || '{"mfa_required": false}' where key = 'security'`);
    }
  });
});

describe('MFA reset', () => {
  test('another admin can reset a lost authenticator; not your own', async () => {
    const admin = await createStaff('platform_admin');
    const owner = await createUser('owner');
    await sql(`insert into auth.mfa_factors (user_id, status) values ($1, 'verified')`, [owner.id]);
    const aal2 = { sub: admin.id, role: 'authenticated', aal: 'aal2' };
    await rejectsWith(asClaims(aal2, `select public.admin_reset_mfa($1, 'x')`, [owner.id]), { status: 422, code: 'reason_required' });
    const n = (await asClaims(aal2, `select public.admin_reset_mfa($1, 'Lost phone') as r`, [owner.id]))[0].r;
    assert.equal(n, 1);
    await rejectsWith(asClaims(aal2, `select public.admin_reset_mfa($1, 'Lost phone')`, [admin.id]), { status: 422, code: 'cannot_reset_self' });
    const nobody = await createUser('n');
    await rejectsWith(rpc(nobody.id, 'admin_reset_mfa', [owner.id, 'Lost phone']), { status: 403 });
  });
});

describe('grants', () => {
  test('client roles have no TRUNCATE/REFERENCES/TRIGGER and anon cannot write any table', async () => {
    const bad = await sql(`select table_name, grantee, privilege_type from information_schema.role_table_grants
                            where table_schema = 'public' and grantee in ('anon', 'authenticated')
                              and (privilege_type in ('TRUNCATE', 'REFERENCES', 'TRIGGER')
                                   or (grantee = 'anon' and privilege_type in ('INSERT', 'UPDATE', 'DELETE')))`);
    assert.deepEqual(bad, []);
  });

  test('security tables are not readable by clients', async () => {
    const u = await createUser('u');
    await rejectsWith(rpc(u.id, 'admin_list_login_attempts', [null, false, 10]), { status: 403 });
    await rejectsWith(asClaims({ sub: u.id, role: 'authenticated' }, `select * from public.security_events`), { sqlstate: '42501' });
  });
});

describe('dev OTP lookup', () => {
  test('answers only for test numbers when the dev helper is installed', async () => {
    await sql(`create table if not exists private.dev_otp_codes (phone text not null, code text not null, created_at timestamptz not null default now())`);
    // Re-run the lockdown block now that the table exists.
    const fs = await import('node:fs');
    const url = new URL('../migrations/20261120000300_mfa_rls_devotp.sql', import.meta.url);
    await pool.query(fs.readFileSync(url, 'utf8'));
    const test = `+9199${String(Math.floor(Math.random() * 1e8)).padStart(8, '0')}`;
    const other = `+9198${String(Math.floor(Math.random() * 1e8)).padStart(8, '0')}`;
    await sql(`insert into public.messaging_test_numbers (phone, label) values ($1, 'me')`, [test]);
    await sql(`insert into private.dev_otp_codes (phone, code) values ($1, '111111'), ($2, '222222')`,
      [test.replace(/\D/g, ''), other.replace(/\D/g, '')]);
    const look = (p) => asClaims({ role: 'anon' }, `select public.dev_otp_code($1) as r`, [p], { 'x-forwarded-for': '10.55.0.1' }).then((r) => r[0].r);
    assert.equal(await look(test), '111111');
    assert.equal(await look(other), null);
    await sql(`drop function public.dev_otp_code(text)`);
    await sql(`drop table private.dev_otp_codes`);
  });
});
