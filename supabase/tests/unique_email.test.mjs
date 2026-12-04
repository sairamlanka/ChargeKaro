// One email = one account (20261116000200_unique_customer_email.sql).
import { test, after, describe } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { as, closePool, createUser, one, rejectsWith, rpc, sql } from './lib/db.mjs';

after(closePool);

const setReceipt = (u, email) => as(u.id, (q) => q(`update public.profiles set receipt_email = $2 where id = $1`, [u.id, email]));
const receipt = async (u) => (await one(`select receipt_email from public.profiles where id = $1`, [u.id])).receipt_email;

describe('one email per account', () => {
  test("another account's sign-in email cannot be saved as a receipt email, in any case or spacing", async () => {
    const bhavya = await createUser('bhavya');
    const sai = await createUser('sai');
    await rejectsWith(setReceipt(sai, bhavya.email), { status: 409, code: 'email_in_use' });
    await rejectsWith(setReceipt(sai, `  ${bhavya.email.toUpperCase()} `), { status: 409, code: 'email_in_use' });
    assert.equal(await receipt(sai), null);
    // Your own sign-in email is fine.
    await setReceipt(bhavya, bhavya.email.toUpperCase());
    assert.equal(await receipt(bhavya), bhavya.email.toLowerCase());
  });

  test('a receipt email is on one account only; the message never says which', async () => {
    const a = await createUser('first');
    const b = await createUser('second');
    const addr = `shared-${randomUUID().slice(0, 8)}@example.com`;
    await setReceipt(a, addr);
    const err = await setReceipt(b, addr.toUpperCase()).catch((e) => e);
    assert.equal(err.message, 'email_in_use');
    assert.ok(!String(err.detail).includes(a.id));
    await rejectsWith(sql(`update public.profiles set receipt_email = $2 where id = $1`, [b.id, addr]), { sqlstate: 'PT409' });
  });

  test('a new login with an address takes it from an unverified receipt email elsewhere (audited)', async () => {
    const holder = await createUser('holder');
    const addr = `claimed-${randomUUID().slice(0, 8)}@example.com`;
    await setReceipt(holder, addr);
    const id = randomUUID();
    await sql(`insert into auth.users (id, email, raw_user_meta_data) values ($1, $2, '{}')`, [id, addr]);
    assert.equal(await receipt(holder), null);
    const a = await one(`select metadata from public.audit_logs where action = 'profiles.duplicate_email_cleared' and entity_id = $1
                         order by occurred_at desc limit 1`, [holder.id]);
    assert.ok(a.metadata.email.includes('***@example.com'));
    assert.ok(!JSON.stringify(a).includes(addr), 'address masked in the audit log');
  });

  test('email sign-in finds the account by sign-in email, else by VERIFIED receipt email only', async () => {
    const u = await createUser('owner');
    assert.equal(await rpc('service', 'auth_user_id_for_email', [u.email.toUpperCase()]), u.id);
    const r = await createUser('receipt');
    const addr = `verified-${randomUUID().slice(0, 8)}@example.com`;
    await setReceipt(r, addr);
    assert.equal(await rpc('service', 'auth_user_id_for_email', [addr]), null, 'unverified: not a claim');
    await sql(`update public.profiles set email_verified_at = now() where id = $1`, [r.id]);
    assert.equal(await rpc('service', 'auth_user_id_for_email', [addr.toUpperCase()]), r.id);
  });

  test('phone numbers are unique across accounts too', async () => {
    const idx = await sql(`select 1 from pg_indexes where indexname in ('profiles_phone_unique', 'profiles_receipt_email_unique')`);
    assert.equal(idx.length, 2);
  });
});
