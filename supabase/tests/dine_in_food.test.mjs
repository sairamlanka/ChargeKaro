// Dine-in / takeaway food orders and table QR codes.
// See 20261201000200_dine_in_food.sql.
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



const setTables = (r, n) => rpc(admin.id, 'admin_set_restaurant_tables', [r.id, n]);

describe('dine-in and takeaway orders', () => {
  test('a guest with no booking orders at a table: no fee, cooked now, restaurant sees the table', async () => {
    const { owner, r, items } = await restaurant();
    await setTables(r, 6);
    const guest = await createUser('guest');
    const menu = await rpc(guest.id, 'food_menu_for_restaurant', [r.id]);
    assert.equal(menu.dine_in_fee_paise, 0);
    assert.equal(menu.can_order_here, true);
    assert.deepEqual(menu.tables, ['Table 1', 'Table 2', 'Table 3', 'Table 4', 'Table 5', 'Table 6']);
    assert.deepEqual(menu.bookings, []);

    const c = await rpc(guest.id, 'create_dine_in_food_checkout', [r.id, cart(items, ['Dosa', 2]), 'table 4', 'Less spicy']);
    assert.equal(c.order_type, 'dine_in');
    assert.equal(c.table_label, 'Table 4');
    assert.equal(c.booking_id, null);
    assert.equal(c.platform_fee_paise, 0);
    assert.equal(c.total_paise, 18000 + 900); // 2 x 90 + 5% GST
    const readyIn = (new Date(c.ready_by) - Date.now()) / 60000;
    assert.ok(readyIn > 19 && readyIn <= 20.5, `ready in ${readyIn}`);

    const res = await pay(c.id, guest.id);
    assert.equal(res.result, 'placed');
    const o = await rpc(guest.id, 'get_my_food_order', [res.food_order_id]);
    assert.equal(o.order_type, 'dine_in');
    assert.equal(o.table_label, 'Table 4');
    assert.equal(o.booking, null);
    assert.equal(o.platform_fee_paise, 0);
    const acceptIn = (new Date(o.accept_by) - Date.now()) / 60000;
    assert.ok(acceptIn > 9 && acceptIn <= 10.1, `accept window ${acceptIn}`);
    const n = await one(`select body from public.notifications where recipient_id = $1 and type = 'food_order.placed' order by created_at desc limit 1`, [owner.id]);
    assert.match(n.body, /Dine-in, Table 4/);
  });

  test('takeaway (counter QR, no table) and the table must exist', async () => {
    const { r, items } = await restaurant();
    await setTables(r, 2);
    const guest = await createUser('guest');
    const t = await rpc(guest.id, 'create_dine_in_food_checkout', [r.id, cart(items, ['Idli', 1]), null, null]);
    assert.equal(t.order_type, 'takeaway');
    assert.equal(t.table_label, null);
    assert.equal(t.total_paise, 6000 + 300);
    await rejectsWith(rpc(guest.id, 'create_dine_in_food_checkout', [r.id, cart(items, ['Idli', 1]), 'Table 9', null]), { code: 'unknown_table' });
    await rejectsWith(rpc('anon', 'create_dine_in_food_checkout', [r.id, cart(items, ['Idli', 1]), null, null]), { sqlstate: '42501' });
  });

  test('not when the restaurant is paused or not verified', async () => {
    const { owner, r, items } = await restaurant();
    const guest = await createUser('guest');
    await sql(`update public.restaurants set accepting_orders = false where id = $1`, [r.id]);
    const menu = await rpc(guest.id, 'food_menu_for_restaurant', [r.id]);
    assert.equal(menu.can_order_here, false);
    await rejectsWith(rpc(guest.id, 'create_dine_in_food_checkout', [r.id, cart(items, ['Idli', 1]), null, null]), { code: 'restaurant_paused' });
    const other = await restaurant({ verify: false });
    await rejectsWith(rpc(guest.id, 'create_dine_in_food_checkout', [other.r.id, cart(other.items, ['Idli', 1]), null, null]), { code: 'restaurant_unavailable' });
    void owner;
  });

  test('charging orders still carry the ₹14.99 fee', async () => {
    const { r, items } = await restaurant();
    const customer = await createUser('foodie');
    const pointId = station.pointIds[0];
    const b = await insertBooking({ customer, stationId: station.stationId, pointId, start: slotStart(120), status: 'confirmed' });
    const c = await rpc(customer.id, 'create_food_checkout', [b.id, r.id, cart(items, ['Idli', 1])]);
    assert.equal(c.order_type, 'booking');
    assert.equal(c.platform_fee_paise, 1499);
  });
});

describe('table QR codes', () => {
  test('admin sets the number of tables; each gets a code that resolves to its table', async () => {
    const { r } = await restaurant();
    const tables = await setTables(r, 3);
    assert.deepEqual(tables.map((t) => t.label), ['Table 1', 'Table 2', 'Table 3']);
    for (const t of tables) assert.match(t.url, /^https:\/\/chargekaro\.in\/q\/[0-9a-z]{14}$/);
    const u = await createUser('scanner');
    const q = await rpc(u.id, 'resolve_place_qr', [tables[1].code]);
    assert.equal(q.kind, 'table');
    assert.equal(q.restaurant_id, r.id);
    assert.equal(q.table, 'Table 2');
    const g = await rpc(admin.id, 'get_place_qr', ['table', tables[1].id]);
    assert.equal(g.code, tables[1].code);
  });

  test('fewer tables switch the extra stickers off; adding them back revives the same stickers', async () => {
    const { r } = await restaurant();
    const five = await setTables(r, 5);
    const three = await setTables(r, 3);
    assert.equal(three.length, 3);
    const u = await createUser('scanner');
    await rejectsWith(rpc(u.id, 'resolve_place_qr', [five[4].code]), { code: 'qr_not_found' });
    const again = await setTables(r, 5);
    assert.equal(again[4].code, five[4].code);
    assert.equal((await rpc(u.id, 'resolve_place_qr', [five[4].code])).table, 'Table 5');
  });

  test('only platform admins set tables', async () => {
    const { owner, r } = await restaurant();
    await rejectsWith(rpc(owner.id, 'admin_set_restaurant_tables', [r.id, 4]), { status: 403 });
    await rejectsWith(setTables(r, 500), { code: 'invalid_count' });
  });
});
