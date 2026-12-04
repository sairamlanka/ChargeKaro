// Prepaid walk-in charging: the bill, one payment for fee + charging, the
// station starting only after payment, and every way a charge can end
// (completed, fewer units, can't start, no-show, auto-complete), with Route
// reversals before refunds and payouts only after refunds settle.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, approvedStation, setFee, idemKey } from './lib/db.mjs';

before(() => setFee(1200));
after(async () => {
  await setFee(0);
  await closePool();
});

const PRICE = 2000; // Rs 20 per kWh
const orderId = () => `order_${randomUUID().replaceAll('-', '').slice(0, 14)}`;
const payId = () => `pay_${randomUUID().replaceAll('-', '').slice(0, 14)}`;

async function prepaidStation({ account = null } = {}) {
  const st = await approvedStation({ points: ['A', 'B', 'C', 'D'] });
  await sql(`update public.charging_points set price_per_kwh_paise = $2 where station_id = $1`, [st.stationId, PRICE]);
  if (account) await sql(`update public.businesses set razorpay_account_id = $2 where id = $1`, [st.businessId, account]);
  return st;
}

const walkIn = (customer, stationId, { type = 'units', value = 25, kwh = null, key = idemKey(), minutes = 60 } = {}) =>
  rpc(customer.id, 'create_walk_in_hold', [stationId, minutes, key, null, null, type, value, kwh]);

/** Walk-in + order (+ Route transfer flag) + captured payment, as the Edge Functions do. */
async function paidWalkIn(st, opts = {}) {
  const customer = await createUser('customer');
  const booking = await walkIn(customer, st.stationId, opts);
  const prepared = await rpc('service', 'prepare_payment_order', [booking.id, customer.id]);
  const order = orderId();
  await rpc('service', 'record_payment_order', [booking.id, order, prepared.amount_paise, 'INR', prepared.receipt]);
  if (prepared.transfer) await rpc('service', 'record_payment_order_transfer', [order]);
  const pay = payId();
  const res = await rpc('service', 'record_gateway_payment', [order, pay, prepared.amount_paise, 'INR', 'captured', 'upi', 1000, 150, null, null, new Date().toISOString()]);
  return { customer, booking, prepared, order, pay, res };
}

const setStatus = async (id, ...statuses) => {
  for (const s of statuses) await sql(`update public.bookings set status = $2::public.booking_status where id = $1`, [id, s]);
};
/** Moves a booking into the past (bypassing the time lock, as a test fixture). */
const movePeriod = (id, from, to) => sql(`begin; set local session_replication_role = replica;
  update public.bookings set period = tstzrange(now() - interval '${from}', now() - interval '${to}'),
         occupancy = tstzrange(now() - interval '${from}', now() - interval '${to}') where id = '${id}'; commit;`);
const ledger = (id) => sql(`select entry_type::text, amount_paise from public.ledger_entries where booking_id = $1 order by entry_type::text, amount_paise`, [id]);
const refunds = (id) => sql(`select amount_paise, charge_paise, status, idempotency_key from public.refunds where booking_id = $1 order by created_at, idempotency_key`, [id]);
const settlement = (id) => one(`select mode, status, amount_paise, payout_paise from public.charge_settlements where booking_id = $1`, [id]);

/** Processes every open refund the way process-refunds does (reversal first, then refund). */
async function runRefundWorker() {
  const claimed = await as('service', (q) => q(`select * from public.claim_refunds(100)`));
  for (const r of claimed) {
    if (r.reverse_paise > 0 && !r.gateway_reversal_id) await rpc('service', 'record_refund_reversal', [r.refund_id, `rvrsl_${randomUUID().slice(0, 12)}`]);
    await rpc('service', 'record_refund_result', [r.refund_id, `rfnd_${randomUUID().slice(0, 12)}`, r.gateway_payment_id, r.amount_paise, 'processed', null, new Date().toISOString()]);
  }
  return claimed;
}

describe('the bill', () => {
  test('units, amount and percentage become one bill: charging + booking fee', async () => {
    const st = await prepaidStation();
    const c = await createUser('customer');
    const units = await walkIn(c, st.stationId, { type: 'units', value: 25 });
    assert.equal(units.status, 'payment_pending');
    assert.equal(units.charge_kwh, 25);
    assert.equal(units.charge_amount_paise, 50000);
    assert.equal(units.total_paise, 51200);
    assert.equal(units.charge_price_per_kwh_paise, PRICE);

    const amount = await walkIn(await createUser('customer'), st.stationId, { type: 'amount', value: 500 });
    assert.equal(amount.charge_amount_paise, 50000);
    assert.equal(amount.charge_kwh, 25);

    const percent = await walkIn(await createUser('customer'), st.stationId, { type: 'percent', value: 80, kwh: 12.34 });
    assert.equal(percent.charge_kwh, 12.34);
    assert.equal(percent.charge_amount_paise, 24700, 'rounded to whole rupees (12.34 x 20 = 246.80)');
  });

  test('bad values are refused; percentage needs the units from the car', async () => {
    const st = await prepaidStation();
    const c = await createUser('customer');
    await rejectsWith(walkIn(c, st.stationId, { type: 'units', value: 0 }), { code: 'invalid_charge_value' });
    await rejectsWith(walkIn(c, st.stationId, { type: 'units', value: 301 }), { code: 'invalid_charge_value' });
    await rejectsWith(walkIn(c, st.stationId, { type: 'amount', value: 5 }), { code: 'invalid_charge_value' });
    await rejectsWith(walkIn(c, st.stationId, { type: 'amount', value: 99.5 }), { code: 'invalid_charge_value' });
    await rejectsWith(walkIn(c, st.stationId, { type: 'percent', value: 80 }), { code: 'invalid_charge_value' });
    await rejectsWith(walkIn(c, st.stationId, { type: 'percent', value: 120, kwh: 10 }), { code: 'invalid_charge_value' });
  });

  test('no price on the charger: nothing prepaid, charging paid at the station', async () => {
    const st = await approvedStation({ points: ['A'] });
    const b = await walkIn(await createUser('customer'), st.stationId);
    assert.equal(b.charge_amount_paise, 0);
    assert.equal(b.total_paise, 1200);
  });

  test('a prepaid charge waits for payment even when the booking fee is zero', async () => {
    await setFee(0);
    try {
      const st = await prepaidStation();
      const b = await walkIn(await createUser('customer'), st.stationId);
      assert.equal(b.status, 'payment_pending');
      assert.equal(b.payment_status, 'pending');
      assert.equal(b.total_paise, 50000);
    } finally {
      await setFee(1200);
    }
  });

  test('the bill cannot be changed after it is made', async () => {
    const st = await prepaidStation();
    const b = await walkIn(await createUser('customer'), st.stationId);
    await rejectsWith(sql(`update public.bookings set charge_amount_paise = 100 where id = $1`, [b.id]), { code: 'protected_field' });
  });
});

describe('paying', () => {
  test('one order for the total; Route transfer only when the business has a linked account', async () => {
    const manual = await prepaidStation();
    const c = await createUser('customer');
    const b = await walkIn(c, manual.stationId);
    const p = await rpc('service', 'prepare_payment_order', [b.id, c.id]);
    assert.equal(p.amount_paise, 51200);
    assert.equal(p.transfer, null);
    await rejectsWith(rpc('service', 'record_payment_order', [b.id, orderId(), 1200, 'INR', p.receipt]), { code: 'amount_mismatch' });

    const route = await prepaidStation({ account: 'acc_TestPartner0001' });
    const c2 = await createUser('customer');
    const b2 = await walkIn(c2, route.stationId);
    const p2 = await rpc('service', 'prepare_payment_order', [b2.id, c2.id]);
    assert.deepEqual(p2.transfer, { account: 'acc_TestPartner0001', amount_paise: 50000 });
  });

  test('payment confirms the booking, splits the ledger and holds the business share', async () => {
    const st = await prepaidStation({ account: 'acc_TestPartner0001' });
    const { booking, res } = await paidWalkIn(st);
    assert.equal(res.result, 'confirmed');
    assert.deepEqual(await ledger(booking.id), [
      { entry_type: 'booking_fee_collected', amount_paise: 1200 },
      { entry_type: 'charging_collected', amount_paise: 50000 },
      { entry_type: 'gateway_fee', amount_paise: -850 },
      { entry_type: 'gateway_fee_tax', amount_paise: -150 },
    ]);
    assert.deepEqual(await settlement(booking.id), { mode: 'route', status: 'on_hold', amount_paise: 50000, payout_paise: null });
    const staff = await rpc(st.owner.id, 'get_station_booking', [booking.id]);
    assert.equal(staff.charge_paid, true);
    assert.equal(staff.charge_amount_paise, 50000);
  });

  test('order made before the linked account was added: paid manually', async () => {
    const st = await prepaidStation();
    const customer = await createUser('customer');
    const booking = await walkIn(customer, st.stationId);
    const prepared = await rpc('service', 'prepare_payment_order', [booking.id, customer.id]);
    const order = orderId();
    await rpc('service', 'record_payment_order', [booking.id, order, prepared.amount_paise, 'INR', prepared.receipt]);
    await sql(`update public.businesses set razorpay_account_id = 'acc_LateAccount0001' where id = $1`, [st.businessId]);
    await rpc('service', 'record_gateway_payment', [order, payId(), 51200, 'INR', 'captured', 'upi', null, null, null, null, new Date().toISOString()]);
    assert.equal((await settlement(booking.id)).mode, 'manual');
  });

  test('unpaid: the station cannot check in or start charging', async () => {
    const st = await prepaidStation();
    const b = await walkIn(await createUser('customer'), st.stationId);
    const r = await rpc(st.owner.id, 'start_charging', [b.id, idemKey(), null]);
    assert.equal(r.result, 'rejected');
    assert.equal((await one(`select status from public.bookings where id = $1`, [b.id])).status, 'payment_pending');
  });

  test('payment after the hold expired and the charger was taken: full refund including the fee', async () => {
    const st = await prepaidStation();
    const customer = await createUser('customer');
    const booking = await walkIn(customer, st.stationId);
    const prepared = await rpc('service', 'prepare_payment_order', [booking.id, customer.id]);
    const order = orderId();
    await rpc('service', 'record_payment_order', [booking.id, order, prepared.amount_paise, 'INR', prepared.receipt]);
    await sql(`update public.bookings set status = 'expired', payment_status = 'abandoned', expired_at = now() where id = $1`, [booking.id]);
    await walkIn(await createUser('customer'), st.stationId); // someone else takes the charger
    const res = await rpc('service', 'record_gateway_payment', [order, payId(), 51200, 'INR', 'captured', 'upi', null, null, null, null, new Date().toISOString()]);
    assert.equal(res.result, 'refund_initiated');
    const r = await refunds(booking.id);
    assert.equal(r.length, 1);
    assert.equal(r[0].amount_paise, 51200);
    assert.equal(r[0].charge_paise, 50000);
  });
});

describe('when charging ends', () => {
  test('completed with every unit: nothing refunded, payout = the charging part', async () => {
    const st = await prepaidStation({ account: 'acc_TestPartner0001' });
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived', 'in_progress');
    const r = await rpc(st.owner.id, 'complete_charging_with_units', [booking.id, 25, idemKey(), null]);
    assert.equal(r.result, 'accepted');
    assert.deepEqual(await refunds(booking.id), []);
    assert.deepEqual(await settlement(booking.id), { mode: 'route', status: 'ready', amount_paise: 50000, payout_paise: 50000 });
  });

  test('battery full early: unused units refunded, reversed from the transfer first, then the rest paid out', async () => {
    const st = await prepaidStation({ account: 'acc_TestPartner0001' });
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived', 'in_progress');
    await rpc(st.owner.id, 'complete_charging_with_units', [booking.id, 15, idemKey(), null]);
    const r = await refunds(booking.id);
    assert.deepEqual(r.map((x) => [x.amount_paise, x.charge_paise]), [[20000, 20000]]);
    assert.equal((await one(`select delivered_kwh from public.bookings where id = $1`, [booking.id])).delivered_kwh, 15);
    assert.deepEqual(await settlement(booking.id), { mode: 'route', status: 'ready', amount_paise: 50000, payout_paise: 30000 });

    // Payout waits until the refund (and its reversal) is done.
    assert.deepEqual(await as('service', (q) => q(`select booking_id from public.claim_settlements(50) where booking_id = $1`, [booking.id])), []);
    const claimed = await runRefundWorker();
    const mine = claimed.find((c) => c.amount_paise === 20000 && c.reverse_paise === 20000);
    assert.ok(mine, 'Route refunds ask for a reversal of the charging part');
    assert.equal((await one(`select payment_status from public.bookings where id = $1`, [booking.id])).payment_status, 'paid',
      'a partial refund leaves the booking paid');

    await sql(`update public.charge_settlements set claimed_at = null where booking_id = $1`, [booking.id]);
    const s = await as('service', (q) => q(`select * from public.claim_settlements(50) where booking_id = $1`, [booking.id]));
    assert.equal(s.length, 1);
    assert.equal(s[0].payout_paise, 30000);
    const done = await rpc('service', 'record_settlement_release', [booking.id, 'trf_Test0001', null]);
    assert.equal(done.result, 'released');
    assert.equal((await rpc('service', 'record_settlement_release', [booking.id, 'trf_Test0001', null])).result, 'duplicate');
    assert.deepEqual(await ledger(booking.id), [
      { entry_type: 'booking_fee_collected', amount_paise: 1200 },
      { entry_type: 'charging_collected', amount_paise: 50000 },
      { entry_type: 'charging_paid_to_partner', amount_paise: -30000 },
      { entry_type: 'charging_refunded', amount_paise: -20000 },
      { entry_type: 'gateway_fee', amount_paise: -850 },
      { entry_type: 'gateway_fee_tax', amount_paise: -150 },
    ]);
  });

  test("station can't start: cancelled, fee and charge refunded in full, nothing paid out", async () => {
    const st = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await rejectsWith(rpc(st.owner.id, 'report_cannot_charge', [booking.id, '']), { code: 'reason_required' });
    const res = await rpc(st.owner.id, 'report_cannot_charge', [booking.id, 'Charger fault']);
    assert.equal(res.status, 'cancelled');
    const r = await refunds(booking.id);
    assert.equal(r.reduce((a, x) => a + x.amount_paise, 0), 51200);
    assert.equal(r.reduce((a, x) => a + x.charge_paise, 0), 50000);
    assert.deepEqual(await settlement(booking.id), { mode: 'manual', status: 'reversed', amount_paise: 50000, payout_paise: 0 });
    await runRefundWorker();
    assert.equal((await one(`select payment_status from public.bookings where id = $1`, [booking.id])).payment_status, 'refunded');
    // Repeated tap is harmless.
    assert.equal((await rpc(st.owner.id, 'report_cannot_charge', [booking.id, 'Charger fault'])).status, 'cancelled');
  });

  test("can't start also works after check-in; not once charging has started", async () => {
    const st = await prepaidStation();
    const a = await paidWalkIn(st);
    await setStatus(a.booking.id, 'arrived');
    assert.equal((await rpc(st.owner.id, 'report_cannot_charge', [a.booking.id, 'Connector broken'])).status, 'cancelled');
    const st2 = await prepaidStation();
    const b = await paidWalkIn(st2);
    await setStatus(b.booking.id, 'arrived', 'in_progress');
    await rejectsWith(rpc(st2.owner.id, 'report_cannot_charge', [b.booking.id, 'Stopped']), { code: 'not_cancellable' });
  });

  test('another business cannot act on the booking', async () => {
    const st = await prepaidStation();
    const other = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await rejectsWith(rpc(other.owner.id, 'report_cannot_charge', [booking.id, 'Charger fault']), { code: 'booking_not_found' });
  });

  test('customer never plugs in: charge refunded, booking fee kept', async () => {
    const st = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await movePeriod(booking.id, '2 hours', '1 hour');
    await rpc('service', 'run_booking_jobs');
    assert.equal((await one(`select status from public.bookings where id = $1`, [booking.id])).status, 'no_show');
    assert.deepEqual((await refunds(booking.id)).map((x) => [x.amount_paise, x.charge_paise]), [[50000, 50000]]);
    assert.equal((await settlement(booking.id)).status, 'reversed');
  });

  test('checked in but never started by the end: everything refunded', async () => {
    const st = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived');
    await movePeriod(booking.id, '2 hours', '1 hour');
    await rpc('service', 'run_booking_jobs');
    assert.equal((await one(`select status from public.bookings where id = $1`, [booking.id])).status, 'cancelled');
    assert.equal((await refunds(booking.id)).reduce((a, x) => a + x.amount_paise, 0), 51200);
  });

  test('station forgets to tap Completed: auto-completed an hour after the end, full payout', async () => {
    const st = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived', 'in_progress');
    await movePeriod(booking.id, '3 hours', '61 minutes');
    const res = await rpc('service', 'run_booking_jobs');
    assert.ok(res.prepaid_auto_completed >= 1);
    assert.equal((await one(`select status from public.bookings where id = $1`, [booking.id])).status, 'completed');
    assert.deepEqual(await settlement(booking.id), { mode: 'manual', status: 'ready', amount_paise: 50000, payout_paise: 50000 });
  });
});

describe('paying the business', () => {
  test('manual payout: admin marks it paid once, with a reference', async () => {
    const st = await prepaidStation();
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived', 'in_progress', 'completed');
    const finance = await createStaff('admin', { 'finance.read': true, 'finance.refunds.issue': true });
    const list = await rpc(finance.id, 'admin_list_settlements', ['ready', 500]);
    assert.ok(list.some((x) => x.booking_id === booking.id && x.payout_paise === 50000));
    await rejectsWith(rpc(finance.id, 'mark_settlement_paid', [booking.id, '']), { code: 'reference_required' });
    assert.equal((await rpc(finance.id, 'mark_settlement_paid', [booking.id, 'UTR123456'])).result, 'paid');
    assert.equal((await rpc(finance.id, 'mark_settlement_paid', [booking.id, 'UTR123456'])).result, 'duplicate');
    assert.equal((await settlement(booking.id)).status, 'paid_manually');
    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'mark_settlement_paid', [booking.id, 'UTR1']), { status: 403 });
  });

  test('a Route payout that keeps failing is marked failed, admins alerted, and can be retried', async () => {
    const st = await prepaidStation({ account: 'acc_TestPartner0001' });
    const { booking } = await paidWalkIn(st);
    await setStatus(booking.id, 'arrived', 'in_progress', 'completed');
    for (let i = 0; i < 6; i++) {
      await sql(`update public.charge_settlements set claimed_at = null where booking_id = $1`, [booking.id]);
      const s = await as('service', (q) => q(`select * from public.claim_settlements(50) where booking_id = $1`, [booking.id]));
      assert.equal(s.length, 1);
      await rpc('service', 'record_settlement_release', [booking.id, 'trf_X', 'Linked account not activated']);
    }
    assert.equal((await settlement(booking.id)).status, 'failed');
    const finance = await createStaff('admin', { 'finance.read': true, 'finance.refunds.issue': true });
    assert.equal((await rpc(finance.id, 'retry_settlement', [booking.id])).result, 'ready');
    assert.equal((await settlement(booking.id)).status, 'ready');
  });

  test('linked account: only finance admins, only acc_ ids', async () => {
    const st = await prepaidStation();
    const finance = await createStaff('admin', { 'finance.read': true, 'finance.refunds.issue': true });
    await rejectsWith(rpc(finance.id, 'set_business_payout_account', [st.businessId, 'bank-123']), { code: 'invalid_account_id' });
    await rpc(finance.id, 'set_business_payout_account', [st.businessId, 'acc_NewAccount0001']);
    const accounts = await rpc(finance.id, 'admin_list_payout_accounts');
    assert.equal(accounts.find((a) => a.business_id === st.businessId).razorpay_account_id, 'acc_NewAccount0001');
    await rejectsWith(rpc(st.owner.id, 'set_business_payout_account', [st.businessId, 'acc_Mine00000001']), { status: 403 });
    await rpc(finance.id, 'set_business_payout_account', [st.businessId, '']);
    assert.equal((await one(`select razorpay_account_id from public.businesses where id = $1`, [st.businessId])).razorpay_account_id, null);
  });
});
