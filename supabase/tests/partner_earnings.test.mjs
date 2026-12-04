// Partner earnings in the Business app: owners see their own walk-in and food
// money from the finance journal, managers with Reports see only their
// stations, restaurant staff see nothing, and no partner sees another's.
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

async function addMember(businessId, role, permissions, stationIds = []) {
  const user = await createUser(role.replace('_', ''));
  const m = await one(`insert into public.business_members (business_id, user_id, role, permissions)
                       values ($1, $2, $3::public.business_member_role, $4) returning id`, [businessId, user.id, role, permissions]);
  for (const s of stationIds) await sql(`insert into public.station_assignments (member_id, station_id) values ($1, $2)`, [m.id, s]);
  return user;
}

async function settle(bookingId) {
  const claimed = await as('service', (q) => q(`select * from public.claim_settlements(100)`));
  for (const s of claimed.filter((x) => x.booking_id === bookingId)) {
    await rpc('service', 'record_settlement_release', [s.booking_id, `trf_${uid()}`, null]);
  }
}

describe('station partner', () => {
  let st;
  let other;
  let kept;
  let waiting;
  before(async () => {
    const c = city();
    st = await stationIn(c, { price: 2000 });
    other = await stationIn(c, { price: 2000 });
    await sql(`update public.businesses set razorpay_account_id = $2 where id = any($1)`, [[st.businessId, other.businessId], `acc_${uid()}`]);
    // One walk-in charged 15 of 25 kWh and paid out; one still on hold.
    kept = (await paidWalkIn(st)).booking;
    for (const s of ['arrived', 'in_progress']) await sql(`update public.bookings set status = $2::public.booking_status where id = $1`, [kept.id, s]);
    await rpc(st.owner.id, 'complete_charging_with_units', [kept.id, 15, idemKey(), null]);
    await runRefundWorker();
    await settle(kept.id);
    waiting = (await paidWalkIn(st)).booking;
    await paidWalkIn(other);
    // A plain slot booking: ChargeKaro's ₹12 only, not partner money.
    await paidBooking(st);
  });

  test('owner sees earnings, money waiting, payouts and a monthly statement', async () => {
    const e = await rpc(st.owner.id, 'fin_partner_earnings', [st.businessId, today(), today()]);
    assert.equal(e.is_owner, true);
    assert.deepEqual(e.streams.map((s) => s.code), ['prepaid_charging']);
    const p = e.streams[0];
    assert.equal(p.orders, 2);
    assert.equal(p.customer_paid_paise, 2 * 51200);
    assert.equal(p.refunded_paise, 20000);
    assert.equal(p.our_fee_paise, 2 * 1200);
    assert.equal(p.earned_paise, 30000 + 50000);
    assert.equal(p.paid_out_paise, 30000);
    assert.equal(e.waiting_paise, 50000);
    assert.equal(e.paid_in_period_paise, 30000);
    assert.equal(e.payouts.length, 1);
    assert.equal(e.payouts[0].amount_paise, 30000);
    assert.equal(e.payouts[0].method, 'Razorpay Route');
    assert.match(e.payouts[0].transfer_ref, /^trf_/);
    assert.equal(e.statement.length, 6);
    assert.equal(e.statement[0].earned_paise, 80000);
    assert.equal(e.statement[0].paid_out_paise, 30000);
  });

  test('order list and order detail speak in partner terms', async () => {
    const list = await rpc(st.owner.id, 'fin_partner_order_list', [st.businessId, today(), today(), null, null, 50, 0]);
    assert.equal(list.total, 2);
    const byRef = Object.fromEntries(list.rows.map((r) => [r.reference, r]));
    assert.equal(byRef[kept.reference].payout_state, 'paid');
    assert.equal(byRef[kept.reference].earned_paise, 30000);
    assert.equal(byRef[waiting.reference].payout_state, 'waiting');
    const search = await rpc(st.owner.id, 'fin_partner_order_list', [st.businessId, today(), today(), 'prepaid_charging', waiting.reference.slice(2, 8), 50, 0]);
    assert.equal(search.total, 1);

    const o = await orderOf(kept.id);
    const d = await rpc(st.owner.id, 'fin_partner_order', [st.businessId, o.id]);
    assert.equal(d.order.reference, kept.reference);
    assert.equal(d.money.earned_paise, 30000);
    assert.equal(d.money.waiting_paise, 0);
    assert.deepEqual(d.events.map((x) => x.event).sort(), ['payment', 'payout', 'refund']);
    assert.equal(d.events.find((x) => x.event === 'payment').customer_paise, 51200);
    assert.equal(d.events.filter((x) => x.event === 'payout')[0].to_you_paise, 30000);
    assert.equal(d.events.filter((x) => x.event === 'refund')[0].to_you_paise, -20000);
    assert.equal(JSON.stringify(d).includes('razorpay_clearing'), false, 'no account codes for partners');
  });

  test('no partner sees another partner\'s money', async () => {
    const theirs = await orderOf(waiting.id);
    await rejectsWith(rpc(other.owner.id, 'fin_partner_order', [other.businessId, theirs.id]), { status: 404 });
    await rejectsWith(rpc(other.owner.id, 'fin_partner_earnings', [st.businessId, today(), today()]), { status: 403 });
    const e = await rpc(other.owner.id, 'fin_partner_earnings', [other.businessId, today(), today()]);
    assert.equal(e.totals.orders, 1);
    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'fin_partner_earnings', [st.businessId, today(), today()]), { status: 403 });
    await assert.rejects(as('anon', (q) => q(`select public.fin_partner_earnings($1, current_date, current_date)`, [st.businessId])), /permission denied/);
    await rejectsWith(rpc(st.owner.id, 'fin_partner_earnings', [st.businessId, today(), '2000-01-01']), { code: 'invalid_range' });
  });

  test('managers with Reports see only their stations; staff without it see nothing', async () => {
    const st2 = await createStation2(st);
    const manager = await addMember(st.businessId, 'station_manager', ['reports.view', 'bookings.view'], [st.stationId]);
    const elsewhere = await addMember(st.businessId, 'station_manager', ['reports.view'], [st2]);
    const staff = await addMember(st.businessId, 'station_staff', ['bookings.view'], [st.stationId]);
    const m = await rpc(manager.id, 'fin_partner_earnings', [st.businessId, today(), today()]);
    assert.equal(m.is_owner, false);
    assert.equal(m.totals.orders, 2);
    const x = await rpc(elsewhere.id, 'fin_partner_earnings', [st.businessId, today(), today()]);
    assert.equal(x.totals.orders, 0);
    const s = await rpc(staff.id, 'fin_partner_earnings', [st.businessId, today(), today()]);
    assert.equal(s.totals.orders, 0);
  });
});

/** A second station row for the same business (no approval needed). */
async function createStation2(st) {
  const row = await one(`insert into public.stations
                         select (jsonb_populate_record(null::public.stations,
                                   to_jsonb(s) || jsonb_build_object('id', gen_random_uuid(), 'name', 'Second Hub'))).*
                           from public.stations s where s.id = $1 returning id`, [st.stationId]);
  return row.id;
}

describe('restaurant partner', () => {
  test('owner sees food earnings; restaurant staff are refused', async () => {
    const r = await restaurantIn(city());
    const kept = await foodOrder(r.id);
    const rejected = await foodOrder(r.id);
    await sql(`update public.food_orders set status = 'rejected', closed_at = now() where id = $1`, [rejected.id]);
    await sql(`update public.food_orders set status = 'accepted' where id = $1`, [kept.id]);
    await sql(`update public.food_orders set status = 'picked_up', picked_up_at = now() where id = $1`, [kept.id]);
    const biz = await one(`select r.business_id, m.user_id from public.restaurants r
                             join public.business_members m on m.business_id = r.business_id and m.role = 'owner' where r.id = $1`, [r.id]);
    const e = await rpc(biz.user_id, 'fin_partner_earnings', [biz.business_id, today(), today()]);
    const f = e.streams.find((s) => s.code === 'food_order');
    assert.equal(f.orders, 2);
    assert.equal(f.earned_paise, 28350);
    assert.equal(f.our_fee_paise, 1499);
    assert.equal(f.refunded_paise, 29849);
    assert.equal(e.waiting_paise, 28350);

    await sql(`update public.food_orders set paid_out_at = now() where id = $1`, [kept.id]);
    const after = await rpc(biz.user_id, 'fin_partner_earnings', [biz.business_id, today(), today()]);
    assert.equal(after.waiting_paise, 0);
    assert.equal(after.payouts[0].method, 'Bank transfer');

    const list = await rpc(biz.user_id, 'fin_partner_order_list', [biz.business_id, today(), today(), 'food_order', null, 50, 0]);
    const states = list.rows.map((x) => x.payout_state).sort();
    assert.deepEqual(states, ['paid', 'refunded']);

    const cook = await addMember(biz.business_id, 'restaurant_staff', ['food.orders']);
    await rejectsWith(rpc(cook.id, 'fin_partner_earnings', [biz.business_id, today(), today()]), { status: 403 });
  });
});
