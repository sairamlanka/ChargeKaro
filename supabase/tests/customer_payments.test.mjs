// Customer app "Payments and refunds": a customer sees what they paid and
// what came back (refunds on their way included) for bookings, walk-ins and
// food, with a receipt per order, and never anyone else's payments or our
// internal split.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, createBusiness, approvedStation, hold, setFee, ist, idemKey, nextPhone,
} from './lib/db.mjs';

before(() => setFee(1200));
after(async () => {
  await setFee(0);
  await closePool();
});

const uid = () => randomUUID().replaceAll('-', '').slice(0, 14);
const today = () => new Date(Date.now() + 330 * 60000).toISOString().slice(0, 10);
const city = () => `Ledgertown ${uid().slice(0, 6)}`;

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
async function foodOrder(restaurantId, customer) {
  customer ??= await createUser('foodie');
  return one(
    `insert into public.food_orders (restaurant_id, customer_id, ready_by, accept_by, food_subtotal_paise, discount_percent,
                                     discount_paise, gst_percent, gst_paise, platform_fee_paise, restaurant_payout_paise, total_paise)
     values ($1, $2, now() + interval '1 hour', now() + interval '10 minutes', 30000, 10, 3000, 5, 1350, 1499, 28350, 29849)
     returning *`, [restaurantId, customer.id]);
}

const orderOf = (sourceId) => one(`select * from public.fin_orders where source_id = $1`, [sourceId]);

describe('payments and refunds', () => {
  test('a slot booking shows the ₹12 fee and a receipt', async () => {
    const st = await stationIn(city());
    const { booking, customer } = await paidBooking(st);
    const mine = await rpc(customer.id, 'my_payments', [50, 0]);
    assert.equal(mine.total, 1);
    const row = mine.rows[0];
    assert.equal(row.reference, booking.reference);
    assert.equal(row.kind, 'booking_fee');
    assert.equal(row.booking_id, booking.id);
    assert.equal(row.paid_paise, 1200);
    assert.equal(row.refund_state, 'none');
    assert.equal(row.place, 'Test Station');
    const r = await rpc(customer.id, 'my_payment', [row.id]);
    assert.deepEqual(r.lines.map((l) => [l.kind, l.amount_paise]), [['platform_fee', 1200]]);
    assert.deepEqual(r.events.map((e) => [e.event, e.amount_paise, e.status]), [['paid', 1200, 'done']]);
    const text = JSON.stringify(r) + JSON.stringify(mine);
    for (const secret of ['gateway', 'revenue', 'partner_payable', 'gst_output', 'razorpay_clearing']) {
      assert.equal(text.includes(secret), false, `no ${secret} for customers`);
    }
  });

  test('walk-in: unused charge shows as a refund on its way, then refunded', async () => {
    const st = await stationIn(city(), { price: 2000 });
    await sql(`update public.businesses set razorpay_account_id = $2 where id = $1`, [st.businessId, `acc_${uid()}`]);
    const { booking, customer } = await paidWalkIn(st);
    for (const s of ['arrived', 'in_progress']) await sql(`update public.bookings set status = $2::public.booking_status where id = $1`, [booking.id, s]);
    await rpc(st.owner.id, 'complete_charging_with_units', [booking.id, 15, idemKey(), null]);

    let mine = await rpc(customer.id, 'my_payments', [50, 0]);
    assert.equal(mine.rows[0].kind, 'prepaid_charging');
    assert.equal(mine.rows[0].paid_paise, 51200);
    assert.equal(mine.rows[0].refund_state, 'pending');
    assert.equal(mine.rows[0].refund_pending_paise, 20000);
    assert.equal(mine.totals.refund_pending_paise, 20000);
    let r = await rpc(customer.id, 'my_payment', [mine.rows[0].id]);
    assert.deepEqual(r.lines.map((l) => [l.kind, l.amount_paise]), [['partner_amount', 50000], ['platform_fee', 1200]]);
    assert.deepEqual(r.events.map((e) => [e.event, e.status]), [['paid', 'done'], ['refund', 'pending']]);

    await runRefundWorker();
    mine = await rpc(customer.id, 'my_payments', [50, 0]);
    assert.equal(mine.rows[0].refund_state, 'part');
    assert.equal(mine.rows[0].refunded_paise, 20000);
    assert.equal(mine.rows[0].refund_pending_paise, 0);
    r = await rpc(customer.id, 'my_payment', [mine.rows[0].id]);
    assert.deepEqual(r.events.map((e) => [e.event, e.amount_paise, e.status]), [['paid', 51200, 'done'], ['refund', 20000, 'done']]);
    assert.ok(r.events[1].reason, 'booking refunds say why');
  });

  test('food: a rejected order is a full refund with the reason; savings shown', async () => {
    const r0 = await restaurantIn(city());
    const customer = await createUser('foodie');
    const f = await foodOrder(r0.id, customer);
    await sql(`update public.food_orders set status = 'rejected', closed_at = now() where id = $1`, [f.id]);
    const mine = await rpc(customer.id, 'my_payments', [50, 0]);
    const row = mine.rows.find((x) => x.kind === 'food_order');
    assert.equal(row.paid_paise, 29849);
    assert.equal(row.refund_state, 'full');
    assert.equal(row.place, 'Annapurna Tiffin');
    assert.equal(row.booking_id, null);
    const r = await rpc(customer.id, 'my_payment', [row.id]);
    assert.deepEqual(r.lines.map((l) => [l.kind, l.amount_paise]), [['partner_amount', 28350], ['platform_fee', 1499], ['discount', 3000]]);
    const refund = r.events.find((e) => e.event === 'refund');
    assert.equal(refund.amount_paise, 29849);
    assert.match(refund.reason, /Rejected by restaurant/);
  });

  test('customers see only their own payments', async () => {
    const st = await stationIn(city());
    const { customer } = await paidBooking(st);
    const other = await createUser('customer');
    const theirs = (await rpc(customer.id, 'my_payments', [50, 0])).rows[0];
    await rejectsWith(rpc(other.id, 'my_payment', [theirs.id]), { status: 404 });
    assert.equal((await rpc(other.id, 'my_payments', [50, 0])).total, 0);
    await assert.rejects(as('anon', (q) => q(`select public.my_payments(10, 0)`)), /permission denied/);
    // Station owners do not get customers' payment lists through this.
    assert.equal((await rpc(st.owner.id, 'my_payments', [50, 0])).total, 0);
  });
});
