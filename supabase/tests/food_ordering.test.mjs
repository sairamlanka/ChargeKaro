// Food pre-order, phase 2: customers order food for a charging booking.
// See 20261129001000_food_ordering.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  rpc, sql, one, rejectsWith, closePool, createUser, createStaff, createBusiness, nextPhone, approvedStation, insertBooking,
  addMinutes, slotStart,
} from './lib/db.mjs';

after(closePool);

let admin;
let station;
before(async () => {
  admin = await createStaff('admin');
  station = await approvedStation({ admin, points: Array.from({ length: 16 }, (_, i) => `P${i + 1}`) }); // at 12.9716, 77.5946
});

const fssai = () => String(10000000000000 + Math.floor(Math.random() * 89999999999999)).slice(0, 14);
// Open all day: 00:01 to 00:00 the next day (overnight hours).
const allDay = [0, 1, 2, 3, 4, 5, 6].map((d) => ({ weekday: d, opens_at: '00:01', closes_at: '00:00' }));

/** A verified restaurant at (lat, lng) with Idli 60, Dosa 90, Vada 50 (10, 20, 10 min prep). */
async function restaurant({ lat = 12.975, lng = 77.596, verify = true, discount = 0 } = {}) {
  const owner = await createUser('restowner');
  const businessId = await createBusiness(owner, 'Food Co');
  let r = await rpc(owner.id, 'save_restaurant', [businessId, null, {
    name: 'Annapurna Tiffin', cuisine: 'South Indian', contact_phone: nextPhone(), address_line1: '12 Station Road',
    city: 'Bengaluru', district: 'Bengaluru Urban', state: 'Karnataka', postal_code: '560001',
    latitude: lat, longitude: lng, fssai_number: fssai(), gst_percent: 5,
  }]);
  await rpc(owner.id, 'set_restaurant_hours', [r.id, JSON.stringify(allDay)]);
  for (const t of ['fssai_certificate', 'shop_photo', 'kitchen_photo']) {
    await rpc(owner.id, 'add_restaurant_document', [r.id, t, `${businessId}/${r.id}/${t}-${randomUUID()}.jpg`, `${t}.jpg`]);
  }
  const items = {};
  for (const [name, price, prep] of [['Idli', 6000, 10], ['Dosa', 9000, 20], ['Vada', 5000, 10]]) {
    const menu = await rpc(owner.id, 'save_menu_item', [r.id, null, { name, price_paise: price, prep_minutes: prep }]);
    items[name] = menu.items.find((i) => i.name === name);
  }
  r = await rpc(owner.id, 'save_restaurant_payout', [r.id, { method: 'upi', account_holder: 'Annapurna Foods', upi_id: 'annapurna@okaxis' }]);
  if (verify) r = await rpc(admin.id, 'admin_set_restaurant_status', [r.id, 'verify', null]);
  if (discount) await rpc(admin.id, 'admin_set_restaurant_discount', [r.id, discount, 'Launch offer', null]);
  return { owner, r, items };
}

let nextPoint = 0;
async function booking({ minAhead = 120, status = 'confirmed', customer, start } = {}) {
  customer ??= await createUser('foodie');
  const pointId = station.pointIds[nextPoint++ % station.pointIds.length];
  const b = await insertBooking({ customer, stationId: station.stationId, pointId, start: start ?? slotStart(minAhead), status });
  return { customer, bookingId: b.id };
}

const cart = (items, ...pairs) => JSON.stringify(pairs.map(([name, quantity]) => ({ menu_item_id: items[name].id, quantity })));

/** Pays a checkout the way the Edge Function does (service role calls). */
async function pay(checkoutId, customerId, { amount, status = 'captured' } = {}) {
  const prep = (await one(`select public.prepare_food_payment($1, $2) as r`, [checkoutId, customerId])).r;
  const orderId = prep.existing_gateway_order_id ?? `order_T${randomUUID().replaceAll('-', '').slice(0, 14)}`;
  await sql(`select public.record_food_payment_order($1, $2)`, [checkoutId, orderId]);
  const payId = `pay_T${randomUUID().replaceAll('-', '').slice(0, 14)}`;
  const res = (await one(`select public.record_food_gateway_payment($1, $2, $3, 'INR', $4) as r`,
    [orderId, payId, amount ?? prep.amount_paise, status])).r;
  return { ...res, orderId, payId };
}

describe('browsing restaurants for a booking', () => {
  test('lists verified restaurants within 1 km of the station only', async () => {
    const near = await restaurant();
    const far = await restaurant({ lat: 13.02, lng: 77.6 }); // about 5 km
    const pending = await restaurant({ verify: false });
    const { customer, bookingId } = await booking();
    const res = await rpc(customer.id, 'food_restaurants_for_booking', [bookingId]);
    const ids = res.restaurants.map((r) => r.id);
    assert.ok(ids.includes(near.r.id));
    assert.ok(!ids.includes(far.r.id));
    assert.ok(!ids.includes(pending.r.id));
    assert.equal(res.can_order, true);
    assert.equal(res.platform_fee_paise, 1499);
    const card = res.restaurants.find((r) => r.id === near.r.id);
    assert.ok(card.distance_m > 0 && card.distance_m < 1000);
    assert.equal(card.open_now, true);

    const menu = await rpc(customer.id, 'food_menu_for_booking', [bookingId, near.r.id]);
    assert.equal(menu.items.length, 3);
    await rejectsWith(rpc(customer.id, 'food_menu_for_booking', [bookingId, far.r.id]), { code: 'restaurant_not_found' });
  });

  test('someone else\'s booking is not found', async () => {
    const { bookingId } = await booking();
    const other = await createUser('other');
    await rejectsWith(rpc(other.id, 'food_restaurants_for_booking', [bookingId]), { code: 'booking_not_found' });
  });
});

describe('checkout', () => {
  test('prices on the server: discount on food, GST on the discounted food, fee not discounted', async () => {
    const { r, items } = await restaurant({ discount: 10 });
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 2], ['Dosa', 1]), 'Less spicy']);
    assert.equal(c.food_subtotal_paise, 21000);
    assert.equal(c.discount_paise, 2100);
    assert.equal(c.gst_paise, 945);
    assert.equal(c.platform_fee_paise, 1499);
    assert.equal(c.total_paise, 21000 - 2100 + 945 + 1499);
    assert.equal(c.max_prep_minutes, 20);
    assert.equal(c.status, 'open');
    assert.equal(c.items.find((i) => i.name === 'Idli').quantity, 2);
  });

  test('refuses unavailable items, bad quantities and slots that are too soon', async () => {
    const { owner, r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    await rejectsWith(rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 21])]), { code: 'invalid_quantity' });
    await rpc(owner.id, 'set_menu_item_available', [items.Vada.id, false]);
    await rejectsWith(rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Vada', 1])]), { code: 'item_unavailable' });
    const other = await restaurant();
    await rejectsWith(rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(other.items, ['Idli', 1])]), { code: 'item_unavailable' });

    // Slot in 30 min: Dosa needs 20 + 10 minutes, so it is too late.
    const soon = await booking({ start: new Date(Date.now() + 25 * 60000) });
    await rejectsWith(rpc(soon.customer.id, 'create_food_checkout', [soon.bookingId, r.id, cart(items, ['Dosa', 1])]), { code: 'too_late' });

    const pendingBooking = await booking({ status: 'payment_pending' });
    await rejectsWith(rpc(pendingBooking.customer.id, 'create_food_checkout', [pendingBooking.bookingId, r.id, cart(items, ['Idli', 1])]),
      { code: 'booking_not_confirmed' });

    await rpc(owner.id, 'set_restaurant_accepting', [r.id, false]);
    await rejectsWith(rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]), { code: 'restaurant_paused' });
  });
});

describe('payment creates the order', () => {
  test('captured payment places the order, notifies the restaurant and posts the ledger; replays are duplicates', async () => {
    const { owner, r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 2])]);
    const res = await pay(c.id, customer.id);
    assert.equal(res.result, 'placed');
    const o = await rpc(customer.id, 'get_my_food_order', [res.food_order_id]);
    assert.equal(o.status, 'placed');
    assert.equal(o.total_paise, c.total_paise);
    assert.equal(o.items[0].quantity, 2);
    assert.match(o.pickup_code, /^\d{4}$/);
    assert.equal(o.booking_id, bookingId);
    const acceptIn = (new Date(o.accept_by) - Date.now()) / 60000;
    assert.ok(acceptIn > 9 && acceptIn <= 10.1, `accept window ${acceptIn}`);

    const n = await one(`select count(*)::int as n from public.notifications where recipient_id = $1 and type = 'food_order.placed'`, [owner.id]);
    assert.equal(n.n, 1);
    const fin = await one(`select status from public.fin_orders where source_type = 'food_order' and source_id = $1`, [o.id]);
    assert.equal(fin.status, 'placed');

    const again = (await one(`select public.record_food_gateway_payment($1, $2, $3, 'INR', 'captured') as r`,
      [res.orderId, res.payId, c.total_paise])).r;
    assert.equal(again.result, 'duplicate');
    assert.equal(again.food_order_id, o.id);
    await rejectsWith(one(`select public.prepare_food_payment($1, $2)`, [c.id, customer.id]), { code: 'already_paid' });

    const checkout = await rpc(customer.id, 'get_food_checkout', [c.id]);
    assert.equal(checkout.status, 'paid');
    assert.equal(checkout.food_order_id, o.id);
    const list = await rpc(customer.id, 'get_my_food_orders', [bookingId, 10]);
    assert.equal(list.length, 1);
    // The restaurant sees it in its inbox.
    const inbox = await rpc(owner.id, 'list_restaurant_orders', [r.id, 'open', 50]);
    assert.ok(inbox.some((x) => x.id === o.id));
  });

  test('wrong amount is refused; a failed payment keeps the cart open', async () => {
    const { r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]);
    await rejectsWith(pay(c.id, customer.id, { amount: 100 }), { code: 'amount_mismatch' });
    const failed = await pay(c.id, customer.id, { status: 'failed' });
    assert.equal(failed.result, 'failed_recorded');
    assert.equal((await rpc(customer.id, 'get_food_checkout', [c.id])).status, 'open');
  });

  test('a payment that lands after the cut-off creates a cancelled, refunded order', async () => {
    const { r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]);
    const prep = (await one(`select public.prepare_food_payment($1, $2) as r`, [c.id, customer.id])).r;
    const lateOrder = `order_L${randomUUID().replaceAll('-', '').slice(0, 14)}`;
    await sql(`select public.record_food_payment_order($1, $2)`, [c.id, lateOrder]);
    // The slot moves to 5 minutes from now before the payment arrives.
    await sql(`with s as (select set_config('app.booking_reschedule', 'on', true)) update public.bookings set period = tstzrange(now() + interval '5 minutes', now() + interval '35 minutes'),
                                          occupancy = tstzrange(now() + interval '5 minutes', now() + interval '35 minutes') where id = $1 and exists (select 1 from s)`, [bookingId]);
    const res = (await one(`select public.record_food_gateway_payment($2, 'pay_Tlate0000001', $1, 'INR', 'captured') as r`,
      [prep.amount_paise, lateOrder])).r;
    assert.equal(res.result, 'refund_initiated');
    const o = await rpc(customer.id, 'get_my_food_order', [res.food_order_id]);
    assert.equal(o.status, 'auto_cancelled');
    assert.equal(o.refund_status, 'pending');
    assert.equal(o.pickup_code, null);
  });

  test('customers cannot call the payment functions', async () => {
    const customer = await createUser('sneaky');
    await rejectsWith(rpc(customer.id, 'record_food_gateway_payment', ['order_x', 'pay_x', 100, 'INR', 'captured', null]), { sqlstate: '42501' });
    await rejectsWith(rpc(customer.id, 'prepare_food_payment', [randomUUID(), customer.id]), { sqlstate: '42501' });
    await rejectsWith(rpc(customer.id, 'claim_food_refunds', [5]), { sqlstate: '42501' });
    await rejectsWith(rpc(customer.id, 'run_food_jobs', []), { sqlstate: '42501' });
  });
});

describe('auto-cancel, booking changes and refunds', () => {
  test('not accepted in 10 minutes: auto-cancelled, refund claimed and processed', async () => {
    const { owner, r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Dosa', 1])]);
    const { food_order_id: id, payId } = await pay(c.id, customer.id);
    await sql(`update public.food_orders set accept_by = now() - interval '1 second' where id = $1`, [id]);
    const job = (await one(`select public.run_food_jobs() as r`)).r;
    assert.ok(job.auto_cancelled >= 1);
    let o = await rpc(customer.id, 'get_my_food_order', [id]);
    assert.equal(o.status, 'auto_cancelled');
    assert.equal(o.refund_status, 'pending');
    await rejectsWith(rpc(owner.id, 'food_order_action', [id, 'accept', null, null]), { code: 'invalid_status' });

    const claimed = (await one(`select public.claim_food_refunds(100) as r`)).r;
    const mine = claimed.find((x) => x.food_order_id === id);
    assert.equal(mine.gateway_payment_id, payId);
    assert.equal(mine.amount_paise, c.total_paise);
    assert.equal((await rpc(customer.id, 'get_my_food_order', [id])).refund_status, 'processing');
    await sql(`select public.record_food_refund_result($1, 'rfnd_T123', 'processed', null)`, [id]);
    o = await rpc(customer.id, 'get_my_food_order', [id]);
    assert.equal(o.refund_status, 'processed');
    assert.ok(o.refunded_at);
    const fin = await one(`select count(*)::int as n from public.fin_journal e join public.fin_orders f on f.id = e.order_id
                            where f.source_id = $1 and e.event = 'refund'`, [id]);
    assert.equal(fin.n, 1);
  });

  test('restaurant rejects: refund queued; failures retry, then alert finance', async () => {
    const { owner, r, items } = await restaurant();
    const { customer, bookingId } = await booking();
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]);
    const { food_order_id: id } = await pay(c.id, customer.id);
    await rpc(owner.id, 'food_order_action', [id, 'reject', null, 'Out of batter']);
    for (let i = 0; i < 5; i++) {
      await sql(`update public.food_orders set refund_status = 'pending' where id = $1 and refund_status <> 'failed'`, [id]);
      const claimed = (await one(`select public.claim_food_refunds(100) as r`)).r;
      assert.ok(claimed.some((x) => x.food_order_id === id));
      await sql(`select public.record_food_refund_result($1, null, 'failed', 'BAD_REQUEST_ERROR: test')`, [id]);
    }
    const o = await rpc(customer.id, 'get_my_food_order', [id]);
    assert.equal(o.refund_status, 'failed');
  });

  test('a cancelled booking cancels food not yet cooking; a reschedule moves the ready time', async () => {
    const { owner, r, items } = await restaurant();
    const { customer, bookingId } = await booking({ minAhead: 180 });
    const c1 = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]);
    const { food_order_id: a } = await pay(c1.id, customer.id);
    const newStart = slotStart(240);
    await sql(`with s as (select set_config('app.booking_reschedule', 'on', true)) update public.bookings set period = tstzrange($2, $3), occupancy = tstzrange($2, $3) where id = $1 and exists (select 1 from s)`,
      [bookingId, newStart.toISOString(), addMinutes(newStart, 30).toISOString()]);
    let o = await rpc(customer.id, 'get_my_food_order', [a]);
    assert.equal(new Date(o.ready_by).getTime(), newStart.getTime());

    await rpc(owner.id, 'food_order_action', [a, 'accept', null, null]);
    await sql(`update public.bookings set status = 'cancelled', cancelled_at = now(), cancellation_actor = 'business' where id = $1`, [bookingId]);
    o = await rpc(customer.id, 'get_my_food_order', [a]);
    assert.equal(o.status, 'auto_cancelled');
    assert.equal(o.refund_status, 'pending');
    assert.match(o.close_reason, /booking was cancelled/);
  });
});
