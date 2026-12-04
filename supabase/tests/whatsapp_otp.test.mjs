// WhatsApp + MSG91 OTP tables and WhatsApp-first customer messages (20261114000100_whatsapp_otp.sql).
import { test, after, describe } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { approvedStation, as, closePool, createUser, insertBooking, ist, nextPhone, rejectsWith, rpc, sql } from './lib/db.mjs';

after(closePool);

/** A customer with a verified phone; opted in to WhatsApp unless optIn is false. */
async function phoneCustomer({ optIn = true } = {}) {
  const u = await createUser('customer');
  const phone = nextPhone();
  await sql(`update public.profiles set phone = $2, whatsapp_opt_in = $3 where id = $1`, [u.id, phone, optIn]);
  return { ...u, phone };
}

// Phone messages only (test users also have an email, which is unchanged).
const messages = (bookingId) =>
  sql(`select id, channel::text, template, status::text, dedupe_key, delivery_status from public.customer_messages
        where booking_id = $1 and channel <> 'email' order by channel, created_at`, [bookingId]);

describe('OTP tables', () => {
  test('service role only: customers and guests cannot read codes, test numbers or the demo log', async () => {
    const u = await createUser('customer');
    for (const t of ['phone_otp_codes', 'messaging_test_numbers', 'dev_message_log']) {
      await rejectsWith(as(u.id, (q) => q(`select * from public.${t}`)), { sqlstate: '42501' });
      await rejectsWith(as('anon', (q) => q(`select * from public.${t}`)), { sqlstate: '42501' });
    }
    await rejectsWith(rpc(u.id, 'phone_otp_mark_used', [randomUUID()]), { sqlstate: '42501' });
    await rejectsWith(rpc('anon', 'record_whatsapp_status', ['wamid.x', 'failed', null]), { sqlstate: '42501' });
  });

  test('wrong tries cancel at 5; a code is used once; test-number lookup and demo log', async () => {
    const phone = nextPhone();
    const [row] = await as('service', (q) => q(
      `insert into public.phone_otp_codes (phone, code_hash, salt, code_enc, expires_at)
       values ($1, 'h', 's', 'enc', now() + interval '5 minutes') returning id`, [phone]));
    for (let i = 1; i <= 4; i++) assert.equal(await rpc('service', 'phone_otp_register_failure', [row.id]), i);
    assert.equal(await rpc('service', 'phone_otp_register_failure', [row.id]), 5);
    const [cancelled] = await sql(`select cancelled_at, code_enc from public.phone_otp_codes where id = $1`, [row.id]);
    assert.ok(cancelled.cancelled_at);
    assert.equal(cancelled.code_enc, null);
    assert.equal(await rpc('service', 'phone_otp_mark_used', [row.id]), false);

    const [fresh] = await as('service', (q) => q(
      `insert into public.phone_otp_codes (phone, code_hash, salt, code_enc, expires_at)
       values ($1, 'h', 's', 'enc', now() + interval '5 minutes') returning id`, [phone]));
    assert.equal(await rpc('service', 'phone_otp_mark_used', [fresh.id]), true);
    assert.equal(await rpc('service', 'phone_otp_mark_used', [fresh.id]), false);

    await sql(`delete from public.messaging_test_numbers where phone = $1`, [phone]);
    assert.equal(await rpc('service', 'messaging_is_test_number', [phone]), false);
    await sql(`insert into public.messaging_test_numbers (phone, label) values ($1, 'test')`, [phone]);
    assert.equal(await rpc('service', 'messaging_is_test_number', [phone]), true);
    await rpc('service', 'log_dev_message', ['+91******0000', 'sms', 'otp', 'body', 'mock-1']);
    assert.ok((await sql(`select 1 from public.dev_message_log where provider_message_id = 'mock-1'`)).length === 1);
  });
});

describe('WhatsApp-first customer messages', () => {
  test('confirmation goes by WhatsApp; failure queues one SMS fallback', async () => {
    const s = await approvedStation({ points: ['A'] });
    const c = await phoneCustomer();
    const b = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: ist(1, 10) });
    let rows = await messages(b.id);
    assert.deepEqual(rows.map((r) => [r.channel, r.template]), [['whatsapp', 'booking_confirmed']]);
    assert.equal(await rpc('service', 'queue_customer_message_fallback', [rows[0].id]), true);
    assert.equal(await rpc('service', 'queue_customer_message_fallback', [rows[0].id]), false, 'only once');
    rows = await messages(b.id);
    assert.deepEqual(rows.map((r) => r.channel), ['sms', 'whatsapp']);
    assert.equal(rows[0].dedupe_key, `sms:booking_confirmed:${b.id}`);
  });

  test('not delivered within 2 minutes, or reported failed -> SMS; delivered -> nothing', async () => {
    const s = await approvedStation({ points: ['A', 'B', 'C'] });
    const make = async (point) => {
      const c = await phoneCustomer();
      const b = await insertBooking({ customer: c, stationId: s.stationId, pointId: point, start: ist(1, 11) });
      const [m] = await messages(b.id);
      const wamid = `wamid.${randomUUID()}`;
      await sql(`update public.customer_messages set status = 'sent', sent_at = now() - interval '3 minutes', provider_message_id = $2 where id = $1`, [m.id, wamid]);
      return { b, wamid };
    };
    const slow = await make(s.pointIds[0]);
    const delivered = await make(s.pointIds[1]);
    const failed = await make(s.pointIds[2]);
    await rpc('service', 'record_whatsapp_status', [delivered.wamid, 'delivered', null]);
    await rpc('service', 'record_whatsapp_status', [delivered.wamid, 'sent', null]); // never moves backwards
    await sql(`update public.customer_messages set sent_at = now() where provider_message_id = $1`, [failed.wamid]);
    await rpc('service', 'record_whatsapp_status', [failed.wamid, 'failed', '131026 Message undeliverable']);

    await rpc('service', 'enqueue_whatsapp_fallbacks');
    const channels = async (b) => (await messages(b.id)).map((r) => r.channel);
    assert.deepEqual(await channels(slow.b), ['sms', 'whatsapp']);
    assert.deepEqual(await channels(failed.b), ['sms', 'whatsapp']);
    assert.deepEqual(await channels(delivered.b), ['whatsapp']);
    assert.equal((await messages(delivered.b.id))[0].delivery_status, 'delivered');
  });

  test('reminder: none by phone when the customer has a push token; WhatsApp only (no SMS fallback) otherwise', async () => {
    const s = await approvedStation({ points: ['A', 'B'] });
    const start = new Date(Math.ceil((Date.now() + 30 * 60000) / 60000) * 60000);
    const withPush = await phoneCustomer();
    await sql(`insert into public.device_tokens (user_id, token, platform, app) values ($1, $2, 'android', 'retailer')`,
      [withPush.id, `tok-${randomUUID()}`]);
    const b1 = await insertBooking({ customer: withPush, stationId: s.stationId, pointId: s.pointIds[0], start });
    const noPush = await phoneCustomer();
    const b2 = await insertBooking({ customer: noPush, stationId: s.stationId, pointId: s.pointIds[1], start });
    await rpc('service', 'enqueue_booking_reminders');
    const reminder = async (b) => (await messages(b.id)).filter((m) => m.template === 'booking_reminder');
    assert.deepEqual(await reminder(b1), []);
    const [r2] = await reminder(b2);
    assert.equal(r2.channel, 'whatsapp');
    assert.equal(await rpc('service', 'queue_customer_message_fallback', [r2.id]), false);
  });
});

describe('WhatsApp opt-in (20261115000100_whatsapp_opt_in.sql)', () => {
  test('customers switch their own opt-in through the RPC only; the service reads it by phone', async () => {
    const c = await phoneCustomer({ optIn: false });
    assert.equal(await rpc('service', 'whatsapp_opt_in_for_phone', [c.phone]), false);
    await rejectsWith(as(c.id, (q) => q(`update public.profiles set whatsapp_opt_in = true where id = $1`, [c.id])), { sqlstate: '42501' });
    await rejectsWith(rpc('anon', 'set_whatsapp_opt_in', [true]), { sqlstate: '42501' });
    await rejectsWith(rpc(c.id, 'whatsapp_opt_in_for_phone', [c.phone]), { sqlstate: '42501' });

    const other = await phoneCustomer({ optIn: false });
    assert.deepEqual(await rpc(c.id, 'set_whatsapp_opt_in', [true]), { whatsapp_opt_in: true });
    const [row] = await sql(`select whatsapp_opt_in, whatsapp_opt_in_at from public.profiles where id = $1`, [c.id]);
    assert.equal(row.whatsapp_opt_in, true);
    assert.ok(row.whatsapp_opt_in_at);
    assert.equal((await sql(`select whatsapp_opt_in from public.profiles where id = $1`, [other.id]))[0].whatsapp_opt_in, false);

    await sql(`update auth.users set phone = $2 where id = $1`, [c.id, c.phone.slice(1)]);
    assert.equal(await rpc('service', 'whatsapp_opt_in_for_phone', [c.phone]), true);
    await rpc(c.id, 'set_whatsapp_opt_in', [false]);
    assert.equal(await rpc('service', 'whatsapp_opt_in_for_phone', [c.phone]), false);
  });

  test('not opted in: SMS first, and no WhatsApp fallback unless the dispatcher allows it', async () => {
    const s = await approvedStation({ points: ['A'] });
    const c = await phoneCustomer({ optIn: false });
    const b = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: ist(1, 14) });
    let rows = await messages(b.id);
    assert.deepEqual(rows.map((r) => [r.channel, r.template]), [['sms', 'booking_confirmed']]);
    assert.equal(await rpc('service', 'queue_customer_message_fallback', [rows[0].id, false]), false);
    assert.deepEqual((await messages(b.id)).map((r) => r.channel), ['sms']);
    assert.equal(await rpc('service', 'queue_customer_message_fallback', [rows[0].id, true]), true);
    rows = await messages(b.id);
    assert.deepEqual(rows.map((r) => r.channel), ['sms', 'whatsapp']);
    assert.equal(rows[1].dedupe_key, `whatsapp:booking_confirmed:${b.id}`);
  });

  test('not opted in and no push token: the reminder goes by SMS', async () => {
    const s = await approvedStation({ points: ['A'] });
    const start = new Date(Math.ceil((Date.now() + 30 * 60000) / 60000) * 60000);
    const c = await phoneCustomer({ optIn: false });
    const b = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start });
    await rpc('service', 'enqueue_booking_reminders');
    const reminders = (await messages(b.id)).filter((m) => m.template === 'booking_reminder');
    assert.deepEqual(reminders.map((m) => m.channel), ['sms']);
  });
});

describe('email test list (20261115000300_messaging_test_emails.sql)', () => {
  test('service role only; matching ignores case and spaces', async () => {
    const u = await createUser('customer');
    const email = `tester-${randomUUID().slice(0, 8)}@example.com`;
    await rejectsWith(as(u.id, (q) => q(`select * from public.messaging_test_emails`)), { sqlstate: '42501' });
    await rejectsWith(rpc(u.id, 'messaging_is_test_email', [email]), { sqlstate: '42501' });
    assert.equal(await rpc('service', 'messaging_is_test_email', [email]), false);
    await sql(`insert into public.messaging_test_emails (email, label) values ($1, 'test')`, [email]);
    assert.equal(await rpc('service', 'messaging_is_test_email', [`  ${email.toUpperCase()} `]), true);
    await rejectsWith(sql(`insert into public.messaging_test_emails (email) values ('Not@Lower.com')`), { sqlstate: '23514' });
  });
});
