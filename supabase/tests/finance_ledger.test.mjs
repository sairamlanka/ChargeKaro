// Finance ledger: every stream posts balanced entries into one journal, the
// old ledger is copied exactly, food orders post on their own, reports group
// by the streams registry, GST splits only after registration, and only
// finance staff can read it (only settings managers can change streams).
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, createBusiness, approvedStation, hold, setFee, ist, idemKey, nextPhone,
} from './lib/db.mjs';

before(() => setFee(1200));
after(async () => {
  await sql(`update public.fin_settings set gst_from = null, gstin = null where id`);
  await setFee(0);
  await closePool();
});

const uid = () => randomUUID().replaceAll('-', '').slice(0, 14);
const today = () => new Date(Date.now() + 330 * 60000).toISOString().slice(0, 10);
const city = () => `Ledgertown ${uid().slice(0, 6)}`;

let finance;
let viewerOnly;
let plainAdmin;
let superAdmin;
before(async () => {
  finance = await createStaff('admin', { 'finance.read': true });
  viewerOnly = finance;
  plainAdmin = await createStaff('admin');
  superAdmin = await createStaff('super_admin');
});

async function stationIn(cityName, { price = null } = {}) {
  const st = await approvedStation({ points: ['A', 'B'] });
  await sql(`update public.stations set city = $2 where id = $1`, [st.stationId, cityName]);
  if (price) await sql(`update public.charging_points set price_per_kwh_paise = $2 where station_id = $1`, [st.stationId, price]);
  return st;
}

let slot = 0;
/** A slot booking paid ₹12 with a ₹10 Razorpay fee (₹1.50 of it GST). */
async function paidBooking(st) {
  const customer = await createUser('customer');
  slot += 1;
  const b = await hold(customer, st.pointIds[0], ist(2, 4 + (slot % 18), (slot % 2) * 30), 30);
  const order = `order_${uid()}`;
  await rpc('service', 'record_payment_order', [b.id, order, 1200, 'INR', b.reference]);
  const pay = `pay_${uid()}`;
  await rpc('service', 'record_gateway_payment', [order, pay, 1200, 'INR', 'captured', 'upi', 1000, 150, null, null, new Date().toISOString()]);
  return { booking: b, customer, pay };
}

/** Walk-in prepaid: ₹500 of charging (25 kWh at ₹20) + ₹12, paid in one go. */
async function paidWalkIn(st) {
  const customer = await createUser('customer');
  const booking = await rpc(customer.id, 'create_walk_in_hold', [st.stationId, 60, idemKey(), null, null, 'units', 25, null]);
  const prepared = await rpc('service', 'prepare_payment_order', [booking.id, customer.id]);
  const order = `order_${uid()}`;
  await rpc('service', 'record_payment_order', [booking.id, order, prepared.amount_paise, 'INR', prepared.receipt]);
  if (prepared.transfer) await rpc('service', 'record_payment_order_transfer', [order]);
  await rpc('service', 'record_gateway_payment', [order, `pay_${uid()}`, prepared.amount_paise, 'INR', 'captured', 'upi', 1200, 180, null, null, new Date().toISOString()]);
  return { booking, customer };
}

async function runRefundWorker() {
  const claimed = await as('service', (q) => q(`select * from public.claim_refunds(100)`));
  for (const r of claimed) {
    if (r.reverse_paise > 0 && !r.gateway_reversal_id) await rpc('service', 'record_refund_reversal', [r.refund_id, `rvrsl_${uid()}`]);
    await rpc('service', 'record_refund_result', [r.refund_id, `rfnd_${uid()}`, r.gateway_payment_id, r.amount_paise, 'processed', null, new Date().toISOString()]);
  }
}

/** A restaurant row good enough to take orders (the food tests cover setup). */
async function restaurantIn(cityName) {
  const owner = await createUser('restowner');
  const businessId = await createBusiness(owner, 'Food Co');
  const r = await rpc(owner.id, 'save_restaurant', [businessId, null, {
    name: 'Annapurna Tiffin', cuisine: 'South Indian', contact_phone: nextPhone(), address_line1: '12 Station Road',
    city: cityName, district: 'Rangareddy', state: 'Telangana', postal_code: '500032', latitude: 17.44, longitude: 78.35,
    fssai_number: String(10000000000000 + Math.floor(Math.random() * 89999999999999)).slice(0, 14), gst_percent: 5,
  }]);
  return r;
}

/** Food ₹300, 10% restaurant discount, 5% GST on ₹270, ₹14.99 fee = ₹298.49. */
async function foodOrder(restaurantId) {
  const customer = await createUser('foodie');
  return one(
    `insert into public.food_orders (restaurant_id, customer_id, ready_by, accept_by, food_subtotal_paise, discount_percent,
                                     discount_paise, gst_percent, gst_paise, platform_fee_paise, restaurant_payout_paise, total_paise)
     values ($1, $2, now() + interval '1 hour', now() + interval '10 minutes', 30000, 10, 3000, 5, 1350, 1499, 28350, 29849)
     returning *`, [restaurantId, customer.id]);
}

const orderOf = (sourceId) => one(`select * from public.fin_orders where source_id = $1`, [sourceId]);
const streamRow = (ov, code) => ov.streams.find((s) => s.code === code);

describe('copy of the old ledger', () => {
  test('every ledger row has a journal entry and the totals match to the paisa', async () => {
    const st = await stationIn(city(), { price: 2000 });
    await paidBooking(st);
    await paidWalkIn(st);
    const missing = await one(`select count(*)::int as n from public.ledger_entries le
                                where not exists (select 1 from public.fin_journal j where j.legacy_ledger_id = le.id)
                                  and le.amount_paise <> 0`);
    assert.equal(missing.n, 0);
    const t = await one(`select
      (select coalesce(sum(amount_paise), 0) from public.ledger_entries where entry_type in ('booking_fee_collected', 'booking_fee_refunded')) as fee_ledger,
      (select coalesce(sum(credit_paise - debit_paise), 0) from public.fin_journal_lines where account_code in ('revenue', 'gst_output') and event <> 'adjustment' and stream_code in ('booking_fee', 'prepaid_charging')) as fee_journal,
      (select coalesce(-sum(amount_paise), 0) from public.ledger_entries where entry_type in ('gateway_fee', 'gateway_fee_tax')) as gw_ledger,
      (select coalesce(sum(debit_paise - credit_paise), 0) from public.fin_journal_lines where account_code = 'gateway_fees') as gw_journal,
      (select coalesce(sum(amount_paise), 0) from public.ledger_entries where entry_type::text like 'charging%') as partner_ledger,
      (select coalesce(sum(credit_paise - debit_paise), 0) from public.fin_journal_lines where account_code = 'partner_payable' and stream_code = 'prepaid_charging') as partner_journal,
      (select count(*) from (select journal_id from public.fin_journal_lines group by journal_id having sum(debit_paise - credit_paise) <> 0) x) as unbalanced
`);
    assert.equal(t.fee_journal, t.fee_ledger);
    assert.equal(t.gw_journal, t.gw_ledger);
    assert.equal(t.partner_journal, t.partner_ledger);
    assert.equal(t.unbalanced, 0);
  });
});

describe('streams', () => {
  test('a slot booking is a booking_fee order: paid, fee, Razorpay fee', async () => {
    const c = city();
    const st = await stationIn(c);
    const { booking } = await paidBooking(st);
    const o = await orderOf(booking.id);
    assert.equal(o.stream_code, 'booking_fee');
    assert.equal(o.reference, booking.reference);
    assert.equal(o.city.toLowerCase(), c.toLowerCase());

    const ov = await rpc(finance.id, 'fin_overview', [today(), today(), c]);
    const s = streamRow(ov, 'booking_fee');
    assert.equal(s.orders, 1);
    assert.equal(s.customer_paid_paise, 1200);
    assert.equal(s.revenue_paise, 1200);          // no GST split before registration
    assert.equal(s.gst_paise, 0);
    assert.equal(s.gateway_fees_paise, 1000);
    assert.equal(s.net_paise, 200);
    assert.equal(ov.totals.revenue_paise, 1200);
    // Every active stream shows, even with nothing in it.
    for (const code of ['prepaid_charging', 'food_order', 'roadside', 'partner_pro', 'data_api']) {
      assert.equal(streamRow(ov, code).revenue_paise, 0, code);
    }
  });

  test('walk-in prepaid: partner money is held, unused charge refunded, payout released', async () => {
    const c = city();
    const st = await stationIn(c, { price: 2000 });
    await sql(`update public.businesses set razorpay_account_id = $2 where id = $1`, [st.businessId, `acc_${uid()}`]);
    const { booking } = await paidWalkIn(st);
    const o = await orderOf(booking.id);
    assert.equal(o.stream_code, 'prepaid_charging');
    assert.equal(o.payee_type, 'station');
    assert.equal(o.payee_id, st.businessId);

    let trail = await rpc(finance.id, 'fin_order_trail', [o.id]);
    assert.deepEqual(trail.lines.map((l) => [l.kind, l.amount_paise]), [['partner_amount', 50000], ['platform_fee', 1200]]);
    assert.equal(trail.totals.customer_paid_paise, 51200);
    assert.equal(trail.totals.partner_paise, 50000);
    assert.equal(trail.totals.revenue_paise, 1200);
    for (const e of trail.entries) {
      const d = e.lines.reduce((s, l) => s + l.debit_paise - l.credit_paise, 0);
      assert.equal(d, 0, `entry ${e.event} balances`);
    }

    // Charged 15 of 25 kWh: ₹200 back to the customer, ₹300 to the station.
    for (const s of ['arrived', 'in_progress']) await sql(`update public.bookings set status = $2::public.booking_status where id = $1`, [booking.id, s]);
    await rpc(st.owner.id, 'complete_charging_with_units', [booking.id, 15, idemKey(), null]);
    await runRefundWorker();
    const claimed = await as('service', (q) => q(`select * from public.claim_settlements(100)`));
    for (const s of claimed.filter((x) => x.booking_id === booking.id)) {
      await rpc('service', 'record_settlement_release', [s.booking_id, `trf_${uid()}`, null]);
    }
    trail = await rpc(finance.id, 'fin_order_trail', [o.id]);
    assert.equal(trail.totals.refunded_paise, 20000);
    assert.equal(trail.totals.partner_paise, 30000);
    assert.equal(trail.totals.paid_out_paise, 30000);
    assert.deepEqual(trail.entries.map((e) => e.event).sort(), ['gateway_fee', 'gateway_fee', 'payment', 'payment', 'payout', 'refund'].sort());

    const page = await rpc(finance.id, 'fin_stream_orders', ['prepaid_charging', today(), today(), c, null, null, 50, 0]);
    assert.equal(page.summary.orders, 1);
    assert.equal(page.summary.partner_owed_paise, 0);
    assert.equal(page.rows[0].reference, booking.reference);
    assert.equal(page.rows[0].fee_paise, 1200);
  });

  test('food: paid on placement, reversed on auto-cancel, payout when paid out', async () => {
    const c = city();
    const r = await restaurantIn(c);
    const kept = await foodOrder(r.id);
    const cancelled = await foodOrder(r.id);

    const k = await orderOf(kept.id);
    assert.equal(k.stream_code, 'food_order');
    assert.match(k.reference, /^FO-[0-9A-F]{6}$/);
    assert.equal(k.payee_type, 'restaurant');
    assert.equal(k.payee_name, 'Annapurna Tiffin');

    await sql(`update public.food_orders set status = 'auto_cancelled', closed_at = now() where id = $1`, [cancelled.id]);
    await sql(`update public.food_orders set status = 'accepted' where id = $1`, [kept.id]);
    await sql(`update public.food_orders set status = 'picked_up', picked_up_at = now() where id = $1`, [kept.id]);

    let ov = await rpc(finance.id, 'fin_overview', [today(), today(), c]);
    let f = streamRow(ov, 'food_order');
    assert.equal(f.orders, 2);
    assert.equal(f.customer_paid_paise, 2 * 29849);
    assert.equal(f.refunded_paise, 29849);
    assert.equal(f.revenue_paise, 1499);
    assert.equal(f.partner_paise, 28350);
    assert.equal(ov.totals.partner_held_paise, 28350);

    await sql(`update public.food_orders set paid_out_at = now() where id = $1`, [kept.id]);
    ov = await rpc(finance.id, 'fin_overview', [today(), today(), c]);
    assert.equal(ov.totals.partner_held_paise, 0);

    const page = await rpc(finance.id, 'fin_stream_orders', ['food_order', today(), today(), c, null, 'auto_cancelled', 50, 0]);
    assert.equal(page.total, 1);
    assert.equal(page.rows[0].refunded_paise, 29849);
    assert.equal(page.rows[0].discount_paise, 3000);
    assert.equal(page.summary.discount_paise, 6000);
    assert.equal(page.top_payees[0].name, 'Annapurna Tiffin');

    // Status updates again do not post twice.
    await sql(`update public.food_orders set status = 'picked_up' where id = $1`, [kept.id]);
    const n = await one(`select count(*)::int as n from public.fin_journal where order_id = $1`, [k.id]);
    assert.equal(n.n, 2); // paid + payout

    const found = await rpc(finance.id, 'fin_find_orders', [k.reference.toLowerCase()]);
    assert.equal(found[0].id, k.id);
  });
});

describe('GST after registration', () => {
  test('from the registration day, our ₹12 fee splits into ₹10.17 + ₹1.83 GST', async () => {
    await rpc(superAdmin.id, 'fin_set_gst_registration', ['2000-01-01', '36ABCDE1234F1Z5']);
    try {
      const c = city();
      const { booking } = await paidBooking(await stationIn(c));
      const ov = await rpc(finance.id, 'fin_overview', [today(), today(), c]);
      const s = streamRow(ov, 'booking_fee');
      assert.equal(s.revenue_paise, 1017);
      assert.equal(s.gst_paise, 183);
      assert.equal(s.customer_paid_paise, 1200);
      assert.ok(booking);
    } finally {
      await rpc(superAdmin.id, 'fin_set_gst_registration', [null, null]);
    }
  });
});

describe('journal rules', () => {
  test('unbalanced entries are refused and entries cannot be changed', async () => {
    await assert.rejects(sql(`select private.fin_post('test:${uid()}', 'adjustment', now(), null, 'booking_fee', 'x',
      '[{"a":"bank","d":100},{"a":"revenue","c":90}]'::jsonb)`), /unbalanced_entry/);
    const id = (await one(`select private.fin_post('test:${uid()}', 'adjustment', now(), null, 'booking_fee', 'x',
      '[{"a":"bank","d":100},{"a":"revenue","c":100}]'::jsonb) as id`)).id;
    assert.ok(id);
    await assert.rejects(sql(`update public.fin_journal set memo = 'y' where id = $1`, [id]), /immutable_record/);
    await assert.rejects(sql(`delete from public.fin_journal_lines where journal_id = $1`, [id]), /immutable_record/);
    // Same key again: same entry, nothing new.
    const key = `test:${uid()}`;
    const a = (await one(`select private.fin_post($1, 'adjustment', now(), null, null, null, '[{"a":"bank","d":5},{"a":"revenue","c":5}]'::jsonb) as id`, [key])).id;
    const b = (await one(`select private.fin_post($1, 'adjustment', now(), null, null, null, '[{"a":"bank","d":5},{"a":"revenue","c":5}]'::jsonb) as id`, [key])).id;
    assert.equal(a, b);
    // An adjustment with no stream must not break the all-cities overview.
    const ov = await rpc(finance.id, 'fin_overview', [today(), today(), null]);
    assert.ok(Array.isArray(ov.series));
  });
});

describe('access', () => {
  test('finance.read sees reports; others are refused; tables are closed', async () => {
    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'fin_overview', [today(), today(), null]), { status: 403 });
    await rejectsWith(rpc(plainAdmin.id, 'fin_overview', [today(), today(), null]), { status: 403 });
    await rejectsWith(rpc(plainAdmin.id, 'fin_settings_get'), { status: 403 });
    await rejectsWith(rpc(finance.id, 'fin_overview', [today(), '2000-01-01', null]), { code: 'invalid_range' });
    await assert.rejects(as(finance.id, (q) => q(`select * from public.fin_journal limit 1`)), /permission denied/);
    await assert.rejects(as('anon', (q) => q(`select public.fin_overview(current_date, current_date, null)`)), /permission denied/);
    const settings = await rpc(viewerOnly.id, 'fin_settings_get');
    assert.equal(settings.can_edit, false);
    assert.ok(settings.streams.length >= 6);
  });

  test('only settings managers add streams; a new stream shows in reports with zeros', async () => {
    const code = `test_${uid().slice(0, 8)}`;
    const args = [code, 'EV insurance', 'Add-on per booking', '#0EA5E9', 'customer', 'insurer', '₹29 per booking',
      'Refund if cancelled before start', 'policies', true, 999];
    await rejectsWith(rpc(finance.id, 'fin_save_stream', args), { status: 403 });
    await rejectsWith(rpc(superAdmin.id, 'fin_save_stream', ['Bad Code', ...args.slice(1)]), { code: 'invalid_code' });
    const saved = await rpc(superAdmin.id, 'fin_save_stream', args);
    assert.equal(saved.payee_type, 'insurer');
    assert.equal(saved.color, '#0EA5E9');
    const ov = await rpc(finance.id, 'fin_overview', [today(), today(), city()]);
    assert.equal(streamRow(ov, code).revenue_paise, 0);
    assert.equal(streamRow(ov, code).unit_label, 'policies');
    const pl = await rpc(finance.id, 'fin_profit_and_loss', [today(), today()]);
    assert.ok(pl.revenue.some((r) => r.code === code));
    const audit = await one(`select action from public.audit_logs where entity_type = 'fin_streams' and entity_id = $1`, [code]);
    assert.equal(audit.action, 'fin_stream.created');
    // Turned off: hidden from reports while it has no money.
    await rpc(superAdmin.id, 'fin_save_stream', [code, ...args.slice(1, 9), false, 999]);
    const ov2 = await rpc(finance.id, 'fin_overview', [today(), today(), city()]);
    assert.equal(streamRow(ov2, code), undefined);
    await sql(`delete from public.fin_streams where code = $1`, [code]);
  });
});
