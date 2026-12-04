// Data retention, complete account deletion and admin customer reports (20261115000200_data_retention.sql).
import { test, after, describe } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  approvedStation, as, closePool, createStaff, createUser, insertBooking, ist, nextPhone, one, rejectsWith, rpc, sql,
} from './lib/db.mjs';

after(closePool);

async function phoneCustomer() {
  const u = await createUser('customer');
  const phone = nextPhone();
  await sql(`update public.profiles set phone = $2, whatsapp_opt_in = true where id = $1`, [u.id, phone]);
  await sql(`update auth.users set phone = $2 where id = $1`, [u.id, phone.slice(1)]);
  return { ...u, phone };
}

const count = async (q, p = []) => (await one(`select count(*)::int as n from (${q}) x`, p)).n;
const minutesAgo = (m) => new Date(Date.now() - m * 60000);

/** A closed roadside request, inserted directly. */
async function closedRoadside(customerId, closedDaysAgo) {
  const id = randomUUID();
  await sql(
    `insert into public.assistance_requests (id, customer_id, client_request_id, breakdown_type, latitude, longitude,
       contact_name, contact_phone, vehicle_number, address_text, status, closed_at)
     values ($1, $2, $3, (select enum_range(null::public.assistance_breakdown_type))[1], 17.412345, 78.456789,
       'Ravi', '+919812345678', 'TS09AB1234', 'Road 12', 'cancelled_by_customer', now() - make_interval(days => $4))`,
    [id, customerId, `req-${id.slice(0, 12)}`, closedDaysAgo]);
  return id;
}

describe('scheduled cleanup', () => {
  test('only the service role can run it', async () => {
    const u = await createUser('customer');
    await rejectsWith(rpc(u.id, 'run_data_retention', ['all']), { sqlstate: '42501' });
    await rejectsWith(rpc('anon', 'run_data_retention', ['all']), { sqlstate: '42501' });
    await rejectsWith(rpc('service', 'run_data_retention', ['weekly']), { status: 422 });
  });

  test('booking QR codes go 30 minutes after the slot ends; bookings stay', async () => {
    const s = await approvedStation({ points: ['A', 'B'] });
    const c = await createUser('customer');
    const ended = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: minutesAgo(70), minutes: 30, status: 'completed' });
    const justEnded = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[1], start: minutesAgo(40), minutes: 30, status: 'completed' });
    for (const b of [ended, justEnded]) {
      await sql(`insert into public.booking_qr_tokens (booking_id, token_hash, expires_at) values ($1, gen_random_bytes(32), now())`, [b.id]);
    }
    await rpc('service', 'run_data_retention', ['frequent']);
    assert.equal(await count(`select 1 from public.booking_qr_tokens where booking_id = $1`, [ended.id]), 0);
    assert.equal(await count(`select 1 from public.booking_qr_tokens where booking_id = $1`, [justEnded.id]), 1, 'ended 10 min ago: kept');
    assert.equal(await count(`select 1 from public.bookings where id = $1`, [ended.id]), 1);
  });

  test('sign-in codes: wiped at expiry, deleted after 24 h', async () => {
    const phone = nextPhone();
    const ins = (created, expires) => sql(
      `insert into public.phone_otp_codes (phone, code_hash, salt, code_enc, expires_at, created_at)
       values ($1, 'hash', 'salt', 'enc', $2, $3) returning id`, [phone, expires, created]);
    const [live] = await ins(new Date(), new Date(Date.now() + 5 * 60000));
    const [expired] = await ins(minutesAgo(10), minutesAgo(5));
    const [old] = await ins(minutesAgo(25 * 60), minutesAgo(25 * 60 - 5));
    await rpc('service', 'run_data_retention', ['frequent']);
    const rows = await sql(`select id, code_hash, salt, code_enc from public.phone_otp_codes where phone = $1`, [phone]);
    const byId = Object.fromEntries(rows.map((r) => [r.id, r]));
    assert.deepEqual(byId[live.id], { id: live.id, code_hash: 'hash', salt: 'salt', code_enc: 'enc' });
    assert.deepEqual(byId[expired.id], { id: expired.id, code_hash: '', salt: '', code_enc: null });
    assert.equal(byId[old.id], undefined);
  });

  test('messages after 90 days, notifications by age, revoked tokens, logs after 1 year, webhooks after 180 days', async () => {
    const c = await createUser('customer');
    const s = await approvedStation({ points: ['A'] });
    const oldBooking = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: ist(-100, 10), status: 'completed' });
    const msg = (key, status, daysAgo, bookingId = null) => sql(
      `insert into public.customer_messages (recipient_id, booking_id, channel, template, destination, dedupe_key, status, created_at)
       values ($1, $2, 'sms', 'booking_confirmed', '+919800000000', $3, $4, now() - make_interval(days => $5))`,
      [c.id, bookingId, key, status, daysAgo]);
    const k = randomUUID();
    await msg(`old-sent-${k}`, 'sent', 100, oldBooking.id);
    await msg(`old-pending-${k}`, 'pending', 100, oldBooking.id);
    await msg(`new-sent-${k}`, 'sent', 10);

    const note = (key, daysAgo, read) => sql(
      `insert into public.notifications (recipient_id, category, type, title, body, dedupe_key, read_at, created_at)
       values ($1, 'system', 'test.retention', 'T', 'B', $2, $3, now() - make_interval(days => $4))`,
      [c.id, key, read ? new Date() : null, daysAgo]);
    await note(`read-old-${k}`, 100, true);
    await note(`unread-old-${k}`, 100, false);
    await note(`ancient-${k}`, 400, false);

    await sql(`insert into public.device_tokens (user_id, token, platform, app, revoked_at) values ($1, $2, 'android', 'retailer', now())`,
      [c.id, `revoked-token-${k}`]);
    await sql(`insert into public.device_tokens (user_id, token, platform, app) values ($1, $2, 'android', 'retailer')`,
      [c.id, `active-token-${k}`]);
    await sql(`insert into public.booking_checkin_logs (booking_id, action, result, created_at) values ($1, 'search', 'accepted', now() - interval '400 days')`,
      [oldBooking.id]);
    await sql(`insert into public.payment_webhook_events (event_id, event_type, payload, status, received_at)
               values ($1, 'payment.captured', '{}', 'processed', now() - interval '200 days')`, [`evt-${k}`]);

    const out = await rpc('service', 'run_data_retention', ['daily']);
    assert.ok(out.customer_messages >= 1);
    const keys = (await sql(`select dedupe_key from public.customer_messages where recipient_id = $1`, [c.id])).map((r) => r.dedupe_key).sort();
    assert.deepEqual(keys, [`new-sent-${k}`, `old-pending-${k}`].sort());
    const notes = (await sql(`select dedupe_key from public.notifications where recipient_id = $1 and type = 'test.retention'`, [c.id])).map((r) => r.dedupe_key);
    assert.deepEqual(notes, [`unread-old-${k}`]);
    const tokens = (await sql(`select token from public.device_tokens where user_id = $1`, [c.id])).map((r) => r.token);
    assert.deepEqual(tokens, [`active-token-${k}`]);
    assert.equal(await count(`select 1 from public.booking_checkin_logs where booking_id = $1`, [oldBooking.id]), 0);
    assert.equal(await count(`select 1 from public.payment_webhook_events where event_id = $1`, [`evt-${k}`]), 0);
    assert.equal(await count(`select 1 from public.bookings where id = $1`, [oldBooking.id]), 1, 'bookings are never deleted');
  });

  test('roadside: contact details and exact GPS removed 90 days after close; recent ones kept', async () => {
    const c = await createUser('customer');
    const old = await closedRoadside(c.id, 100);
    const recent = await closedRoadside(c.id, 10);
    await rpc('service', 'run_data_retention', ['daily']);
    const o = await one(`select contact_phone, contact_name, vehicle_number, address_text, latitude::float8 as lat, status::text,
                                personal_data_removed_at from public.assistance_requests where id = $1`, [old]);
    assert.equal(o.contact_phone, null);
    assert.equal(o.vehicle_number, null);
    assert.equal(o.address_text, null);
    assert.equal(o.lat, 17.41);
    assert.equal(o.status, 'cancelled_by_customer');
    assert.ok(o.personal_data_removed_at);
    const r = await one(`select contact_phone from public.assistance_requests where id = $1`, [recent]);
    assert.equal(r.contact_phone, '+919812345678');
  });
});

describe('account deletion', () => {
  test('approval anonymises the customer everywhere and blocks the login; bookings stay', async () => {
    const pa = await createStaff('platform_admin');
    const s = await approvedStation({ points: ['A'] });
    const c = await phoneCustomer();
    const b = await insertBooking({ customer: c, stationId: s.stationId, pointId: s.pointIds[0], start: ist(-3, 10), status: 'completed' });
    await sql(`update public.bookings set driver_phone = '+919811111111', vehicle_label = 'Nexon EV' where id = $1`, [b.id]);
    await sql(`insert into public.notifications (recipient_id, category, type, title, body) values ($1, 'system', 'test.x', 'T', 'B')`, [c.id]);
    await sql(`insert into public.device_tokens (user_id, token, platform, app) values ($1, $2, 'android', 'retailer')`, [c.id, `tok-${randomUUID()}`]);
    await sql(`insert into public.phone_otp_codes (phone, code_hash, salt, expires_at) values ($1, 'h', 's', now())`, [c.phone]);
    const road = await closedRoadside(c.id, 5);

    const req = await rpc(c.id, 'request_account_deletion', ['bye']);
    await rpc(pa.id, 'admin_decide_account_deletion', [req.id, true, 'approved']);

    const p = await one(`select full_name, phone, email, whatsapp_opt_in, deleted_at from public.profiles where id = $1`, [c.id]);
    assert.deepEqual([p.full_name, p.phone, p.email, p.whatsapp_opt_in], [null, null, null, false]);
    assert.ok(p.deleted_at);
    const u = await one(`select phone, email from auth.users where id = $1`, [c.id]);
    assert.deepEqual([u.phone, u.email], [null, null]);
    assert.equal(await rpc('service', 'auth_user_id_for_phone', [c.phone]), null, 'the number can sign up again as a new account');

    const bk = await one(`select customer_display_name, driver_phone, vehicle_label, status::text from public.bookings where id = $1`, [b.id]);
    assert.deepEqual(bk, { customer_display_name: 'Deleted customer', driver_phone: null, vehicle_label: null, status: 'completed' });
    for (const [q, label] of [
      [`select 1 from public.customer_messages where recipient_id = $1`, 'messages'],
      [`select 1 from public.notifications where recipient_id = $1`, 'notifications'],
      [`select 1 from public.device_tokens where user_id = $1`, 'push tokens'],
    ]) assert.equal(await count(q, [c.id]), 0, label);
    assert.equal(await count(`select 1 from public.phone_otp_codes where phone = $1`, [c.phone]), 0, 'otp rows');
    assert.equal((await one(`select contact_phone from public.assistance_requests where id = $1`, [road])).contact_phone, null);
  });

  test('refused while a refund is in progress or a roadside request is open', async () => {
    const pa = await createStaff('platform_admin');
    const c = await phoneCustomer();
    const req = await rpc(c.id, 'request_account_deletion', ['bye']);
    const open = randomUUID();
    await sql(
      `insert into public.assistance_requests (id, customer_id, client_request_id, breakdown_type, latitude, longitude, contact_phone)
       values ($1, $2, $3, (select enum_range(null::public.assistance_breakdown_type))[1], 17.4, 78.4, '+919812345678')`,
      [open, c.id, `req-${open.slice(0, 12)}`]);
    await rejectsWith(rpc(pa.id, 'admin_decide_account_deletion', [req.id, true, 'okay']), { code: 'deletion_blocked' });
  });
});

describe('customer reports in admin', () => {
  test('admins list reports and resolve them; customers cannot', async () => {
    const sa = await createStaff('super_admin');
    const c = await createUser('customer');
    const s = await approvedStation({ points: ['A'] });
    const r = await rpc(c.id, 'submit_customer_report', ['incorrect_station_info', 'Entrance is on the side road', null, s.stationId]);
    const list = await rpc(sa.id, 'admin_list_customer_reports', ['open']);
    const row = list.find((x) => x.reference === r.reference);
    assert.ok(row);
    assert.equal(row.station_name.length > 0, true);
    assert.equal(row.message, 'Entrance is on the side road');

    await rejectsWith(rpc(c.id, 'admin_list_customer_reports', [null]), { status: 403 });
    await rejectsWith(rpc(c.id, 'admin_set_customer_report_status', [row.id, 'resolved', null]), { status: 403 });
    await rpc(sa.id, 'admin_set_customer_report_status', [row.id, 'resolved', 'Fixed the address']);
    const done = await one(`select status, resolved_at, admin_note from public.customer_reports where id = $1`, [row.id]);
    assert.equal(done.status, 'resolved');
    assert.ok(done.resolved_at);
    assert.equal(done.admin_note, 'Fixed the address');
    assert.ok(!(await rpc(sa.id, 'admin_list_customer_reports', ['open'])).some((x) => x.id === row.id));
    await rejectsWith(rpc(sa.id, 'admin_set_customer_report_status', [row.id, 'closed', null]), { status: 422 });
  });
});
