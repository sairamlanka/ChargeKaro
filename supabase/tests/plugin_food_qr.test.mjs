// Plug-in (walk-in) food ordering and ChargeKaro place QR codes.
// See 20261201000100_plugin_food_and_place_qr.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  as, rpc, sql, one, rejectsWith, closePool, createUser, createStaff, createBusiness, nextPhone, approvedStation, insertBooking,
  addMinutes, slotStart,
} from './lib/db.mjs';

after(closePool);

let admin;
let station;
before(async () => {
  admin = await createStaff('admin');
  station = await approvedStation({ admin, points: Array.from({ length: 12 }, (_, i) => `Q${i + 1}`) }); // at 12.9716, 77.5946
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


/** A walk-in booking that started a few minutes ago and runs for `minutes`. */
async function walkIn({ minutes = 60, status = 'confirmed', customer } = {}) {
  customer ??= await createUser('plugin');
  const pointId = station.pointIds[nextPoint++ % station.pointIds.length];
  const start = new Date(Date.now() - 5 * 60000);
  const b = await insertBooking({ customer, stationId: station.stationId, pointId, start, minutes, status });
  await sql(`update public.bookings set booking_kind = 'walk_in' where id = $1`, [b.id]);
  return { customer, bookingId: b.id };
}

describe('food for Plug-in (walk-in) charging', () => {
  test('a walk-in booking that is charging can order; food is ready after the prep time', async () => {
    const { r, items } = await restaurant();
    const { customer, bookingId } = await walkIn({ minutes: 60, status: 'in_progress' });
    const list = await rpc(customer.id, 'food_restaurants_for_booking', [bookingId]);
    assert.equal(list.can_order, true);
    assert.ok(list.restaurants.some((x) => x.id === r.id));
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Dosa', 1])]);
    const readyIn = (new Date(c.ready_by) - Date.now()) / 60000;
    assert.ok(readyIn > 19 && readyIn <= 20.5, `ready in ${readyIn}`);
    const res = await pay(c.id, customer.id);
    assert.equal(res.result, 'placed');
    const o = await rpc(customer.id, 'get_my_food_order', [res.food_order_id]);
    assert.equal(o.status, 'placed');
    const acceptIn = (new Date(o.accept_by) - Date.now()) / 60000;
    assert.ok(acceptIn > 9 && acceptIn <= 10.1, `accept window ${acceptIn}`);
  });

  test('not when charging ends before the food is ready, nor for an unpaid hold', async () => {
    const { r, items } = await restaurant();
    const short = await walkIn({ minutes: 20 }); // 15 minutes left
    await rejectsWith(rpc(short.customer.id, 'create_food_checkout', [short.bookingId, r.id, cart(items, ['Dosa', 1])]), { code: 'too_late' });
    const ok = await rpc(short.customer.id, 'create_food_checkout', [short.bookingId, r.id, cart(items, ['Idli', 1])]);
    assert.equal(ok.status, 'open');
    const tiny = await walkIn({ minutes: 10 }); // 5 minutes left
    const list = await rpc(tiny.customer.id, 'food_restaurants_for_booking', [tiny.bookingId]);
    assert.equal(list.can_order, false);
    assert.equal(list.block_reason, 'too_late');
    const hold = await walkIn({ status: 'payment_pending' });
    await rejectsWith(rpc(hold.customer.id, 'create_food_checkout', [hold.bookingId, r.id, cart(items, ['Idli', 1])]), { code: 'booking_not_confirmed' });
  });

  test('advance bookings keep the slot-start rule', async () => {
    const { r, items } = await restaurant();
    const { customer, bookingId } = await booking({ minAhead: 120 });
    const c = await rpc(customer.id, 'create_food_checkout', [bookingId, r.id, cart(items, ['Idli', 1])]);
    const b = await one(`select lower(period) as s from public.bookings where id = $1`, [bookingId]);
    assert.equal(new Date(c.ready_by).getTime(), new Date(b.s).getTime());
  });
});

describe('place QR codes', () => {
  test('every restaurant, station and charger gets one opaque code; scanning resolves it', async () => {
    const { r } = await restaurant();
    const codes = await sql(`select * from public.place_qr_codes where restaurant_id = $1 or station_id = $2`, [r.id, station.stationId]);
    const rc = codes.find((c) => c.kind === 'restaurant');
    const sc = codes.find((c) => c.kind === 'station');
    const pc = codes.filter((c) => c.kind === 'charger');
    assert.ok(rc && sc);
    assert.equal(pc.length, station.pointIds.length);
    for (const c of codes) assert.match(c.code, /^[0-9a-z]{14}$/);

    const a = await rpc('anon', 'resolve_place_qr', [rc.code]);
    assert.equal(a.kind, 'restaurant');
    assert.equal(a.restaurant_id, r.id);
    assert.equal(a.name, 'Annapurna Tiffin');
    const u = await createUser('scanner');
    const ch = await rpc(u.id, 'resolve_place_qr', [pc[0].code.toUpperCase()]);
    assert.equal(ch.kind, 'charger');
    assert.equal(ch.station_id, station.stationId);
    assert.ok(station.pointIds.includes(ch.point_id));
    const st = await rpc(u.id, 'resolve_place_qr', [sc.code]);
    assert.equal(st.kind, 'station');
    const seen = await one(`select scan_count from public.place_qr_codes where code = $1`, [rc.code]);
    assert.equal(seen.scan_count, 1);
  });

  test('unknown, malformed, switched-off codes and unverified restaurants are all "not found"', async () => {
    const u = await createUser('scanner');
    await rejectsWith(rpc(u.id, 'resolve_place_qr', ['zzzzzzzzzzzzzz']), { code: 'qr_not_found' });
    await rejectsWith(rpc(u.id, 'resolve_place_qr', ['CK-booking-token']), { code: 'qr_not_found' });
    const { r } = await restaurant({ verify: false });
    const rc = await one(`select code from public.place_qr_codes where restaurant_id = $1`, [r.id]);
    await rejectsWith(rpc(u.id, 'resolve_place_qr', [rc.code]), { code: 'qr_not_found' });
    const { r: r2 } = await restaurant();
    const rc2 = await one(`update public.place_qr_codes set active = false where restaurant_id = $1 returning code`, [r2.id]);
    await rejectsWith(rpc(u.id, 'resolve_place_qr', [rc2.code]), { code: 'qr_not_found' });
  });

  test('the code to print: owner and admin only; customers cannot read the table', async () => {
    const { owner, r } = await restaurant();
    const mine = await rpc(owner.id, 'get_place_qr', ['restaurant', r.id]);
    assert.match(mine.url, /^https:\/\/chargekaro\.in\/q\/[0-9a-z]{14}$/);
    const byAdmin = await rpc(admin.id, 'get_place_qr', ['restaurant', r.id]);
    assert.equal(byAdmin.code, mine.code);
    const stranger = await createUser('stranger');
    await rejectsWith(rpc(stranger.id, 'get_place_qr', ['restaurant', r.id]), { code: 'not_found' });
    await rejectsWith(rpc(stranger.id, 'get_place_qr', ['station', station.stationId]), { code: 'not_found' });
    await assert.rejects(as(stranger.id, (q) => q('select * from public.place_qr_codes')), /permission denied/);
    await assert.rejects(as('anon', (q) => q('select * from public.place_qr_codes')), /permission denied/);
  });
});

describe('menu from a restaurant QR', () => {
  test('anyone sees the menu; a signed-in customer also gets the bookings that can order there', async () => {
    const { r } = await restaurant();
    const guest = await rpc('anon', 'food_menu_for_restaurant', [r.id]);
    assert.equal(guest.name, 'Annapurna Tiffin');
    assert.equal(guest.items.length, 3);
    assert.deepEqual(guest.bookings, []);

    const { customer, bookingId } = await walkIn({ minutes: 60 });
    const adv = await booking({ customer, minAhead: 180 });
    const late = await booking({ customer, start: new Date(Date.now() + 8 * 60000) }); // too soon to cook for
    const m = await rpc(customer.id, 'food_menu_for_restaurant', [r.id]);
    const ids = m.bookings.map((b) => b.id);
    assert.ok(ids.includes(bookingId));
    assert.ok(ids.includes(adv.bookingId));
    assert.ok(!ids.includes(late.bookingId));
    assert.equal(m.bookings.find((b) => b.id === bookingId).kind, 'walk_in');

    const far = await restaurant({ lat: 13.2, lng: 77.9 });
    const m2 = await rpc(customer.id, 'food_menu_for_restaurant', [far.r.id]);
    assert.deepEqual(m2.bookings, []);
    const { r: hidden } = await restaurant({ verify: false });
    await rejectsWith(rpc('anon', 'food_menu_for_restaurant', [hidden.id]), { code: 'restaurant_not_found' });
  });
});
