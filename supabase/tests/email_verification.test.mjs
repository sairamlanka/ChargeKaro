// Customer email verification (20261115000400_email_verification.sql).
import { test, after, describe } from 'node:test';
import assert from 'node:assert/strict';
import { approvedStation, as, closePool, createUser, insertBooking, ist, one, rejectsWith, rpc, sql } from './lib/db.mjs';

after(closePool);

const codeRow = async (userId, email, minutes = 10) => (await sql(
  `insert into public.email_verification_codes (user_id, email, code_hash, salt, expires_at)
   values ($1, $2, 'h', 's', now() + make_interval(mins => $3)) returning id`, [userId, email, minutes]))[0].id;

describe('email verification', () => {
  test('codes are service-role only; confirming verifies the current contact email once', async () => {
    const c = await createUser('customer');
    await as(c.id, (q) => q(`update public.profiles set receipt_email = 'asha@example.com' where id = $1`, [c.id]));
    await rejectsWith(as(c.id, (q) => q(`select * from public.email_verification_codes`)), { sqlstate: '42501' });
    await rejectsWith(rpc(c.id, 'confirm_email_code', ['00000000-0000-0000-0000-000000000000']), { sqlstate: '42501' });
    await rejectsWith(as(c.id, (q) => q(`update public.profiles set email_verified_at = now() where id = $1`, [c.id])), { sqlstate: '42501' });

    assert.deepEqual(await rpc('service', 'customer_contact_email', [c.id]), { email: 'asha@example.com', verified: false });
    const id = await codeRow(c.id, 'asha@example.com');
    assert.equal(await rpc('service', 'confirm_email_code', [id]), true);
    assert.equal(await rpc('service', 'confirm_email_code', [id]), false, 'single use');
    assert.deepEqual(await rpc('service', 'customer_contact_email', [c.id]), { email: 'asha@example.com', verified: true });

    // Changing the address clears the verification.
    await as(c.id, (q) => q(`update public.profiles set receipt_email = 'new@example.com' where id = $1`, [c.id]));
    assert.equal((await one(`select email_verified_at from public.profiles where id = $1`, [c.id])).email_verified_at, null);
    // A code sent to the old address does not verify the new one.
    const stale = await codeRow(c.id, 'asha@example.com');
    assert.equal(await rpc('service', 'confirm_email_code', [stale]), false);
  });

  test('5 wrong tries cancel; expired codes cannot be confirmed; retention wipes and deletes', async () => {
    const c = await createUser('customer');
    const id = await codeRow(c.id, 'x@example.com');
    for (let i = 1; i <= 5; i++) assert.equal(await rpc('service', 'email_code_register_failure', [id]), i);
    assert.equal(await rpc('service', 'confirm_email_code', [id]), false);
    const expired = await codeRow(c.id, 'x@example.com', -1);
    assert.equal(await rpc('service', 'confirm_email_code', [expired]), false);
    await sql(`update public.email_verification_codes set created_at = now() - interval '25 hours' where id = $1`, [id]);
    const out = await rpc('service', 'run_data_retention', ['frequent']);
    assert.ok(out.email_codes_deleted >= 1);
    assert.equal((await one(`select code_hash from public.email_verification_codes where id = $1`, [expired])).code_hash, '');
  });

  test('booking emails go only to a verified address; the booking works either way', async () => {
    const s = await approvedStation({ points: ['A', 'B'] });
    const c = await createUser('customer');
    await as(c.id, (q) => q(`update public.profiles set receipt_email = 'asha.booking@example.com' where id = $1`, [c.id]));
    const b1 = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: ist(1, 10) });
    const emails = async (b) => (await sql(`select destination from public.customer_messages where booking_id = $1 and channel = 'email'`, [b.id])).length;
    assert.equal(await emails(b1), 0);
    assert.equal((await one(`select status::text from public.bookings where id = $1`, [b1.id])).status, 'confirmed');
    assert.deepEqual(await rpc(c.id, 'resend_booking_email', [b1.id, null]), { queued: false, reason: 'email_not_verified' });

    await sql(`update public.profiles set email_verified_at = now() where id = $1`, [c.id]);
    const b2 = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[1], start: ist(1, 12) });
    assert.equal(await emails(b2), 1);
  });
});
