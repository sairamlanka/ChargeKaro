// Restaurants and food pre-orders, phase 1: restaurant profile + score,
// automatic status, admin verify/discount, menu, staff role, order actions.
// See 20261128000300_restaurant_enums.sql and 20261128000400_restaurants.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { as, rpc, sql, one, rejectsWith, closePool, createUser, createStaff, createBusiness, nextPhone } from './lib/db.mjs';

after(closePool);

let admin;
before(async () => {
  admin = await createStaff('admin');
});

const fssai = () => String(10000000000000 + Math.floor(Math.random() * 89999999999999)).slice(0, 14);

const fullInput = (overrides = {}) => ({
  name: 'Annapurna Tiffin',
  cuisine: 'South Indian',
  contact_phone: nextPhone(),
  address_line1: '12 Station Road',
  city: 'Hyderabad',
  district: 'Rangareddy',
  state: 'Telangana',
  postal_code: '500032',
  latitude: 17.44,
  longitude: 78.35,
  fssai_number: fssai(),
  gst_percent: 5,
  ...overrides,
});

const week = [0, 1, 2, 3, 4, 5, 6].map((d) => ({ weekday: d, opens_at: '08:00', closes_at: '22:00' }));

/** Owner + business + a restaurant with a 100% profile (status pending_verification). */
async function completeRestaurant({ owner } = {}) {
  owner ??= await createUser('restowner');
  const businessId = await createBusiness(owner, 'Food Co');
  let r = await rpc(owner.id, 'save_restaurant', [businessId, null, fullInput()]);
  await rpc(owner.id, 'set_restaurant_hours', [r.id, JSON.stringify(week)]);
  for (const t of ['fssai_certificate', 'shop_photo', 'kitchen_photo']) {
    await rpc(owner.id, 'add_restaurant_document', [r.id, t, `${businessId}/${r.id}/${t}-${randomUUID()}.jpg`, `${t}.jpg`]);
  }
  const items = [];
  for (const [name, price] of [['Idli', 6000], ['Dosa', 9000], ['Vada', 5000]]) {
    const menu = await rpc(owner.id, 'save_menu_item', [r.id, null, { name, price_paise: price, prep_minutes: 10 }]);
    items.push(menu.items.find((i) => i.name === name));
  }
  r = await rpc(owner.id, 'save_restaurant_payout', [r.id, { method: 'upi', account_holder: 'Annapurna Foods', upi_id: 'annapurna@okaxis' }]);
  return { owner, businessId, r, items };
}

async function verifiedRestaurant() {
  const v = await completeRestaurant();
  v.r = await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'verify', null]);
  return v;
}

/** Inserts a food order as phase 2 will (customer side isn't built yet). */
async function placeOrder(restaurantId, items, { readyInMin = 60, acceptInMin = 10, discountPct = 0, gstPct = 5 } = {}) {
  const customer = await createUser('foodie');
  const subtotal = items.reduce((s, i) => s + i.price_paise, 0);
  const discount = Math.round((subtotal * discountPct) / 100);
  const gst = Math.round(((subtotal - discount) * gstPct) / 100);
  const o = await one(
    `insert into public.food_orders (restaurant_id, customer_id, ready_by, accept_by, food_subtotal_paise, discount_percent,
                                     discount_paise, gst_percent, gst_paise, platform_fee_paise, restaurant_payout_paise, total_paise)
     values ($1, $2, now() + make_interval(mins => $3), now() + make_interval(mins => $4), $5, $6, $7, $8, $9, 1499, $10, $11)
     returning *`,
    [restaurantId, customer.id, readyInMin, acceptInMin, subtotal, discountPct, discount, gstPct, gst,
      subtotal - discount + gst, subtotal - discount + gst + 1499]);
  for (const i of items) {
    await sql(`insert into public.food_order_items (order_id, menu_item_id, name, item_type, price_paise, quantity, prep_minutes)
               values ($1, $2, $3, 'veg', $4, 1, $5)`, [o.id, i.id, i.name, i.price_paise, i.prep_minutes]);
  }
  return { order: o, customer };
}

describe('restaurant setup and profile score', () => {
  test('a new restaurant starts incomplete with a low score and the business gets the restaurant capability', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const r = await rpc(owner.id, 'save_restaurant', [businessId, null, { name: 'Spice Route Kitchen' }]);
    assert.equal(r.status, 'incomplete');
    assert.equal(r.completion.score, 0);
    assert.ok(r.completion.missing.includes('payout'));
    assert.equal(r.completion.items.length, 10);
    assert.equal(r.completion.items.reduce((s, i) => s + i.weight, 0), 100);
    const access = await rpc(owner.id, 'my_business_access');
    assert.deepEqual(access[0].capabilities, ['charging', 'restaurant']);
    assert.deepEqual(access[0].restaurant_ids, [r.id]);
  });

  test('input is validated', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    await rejectsWith(rpc(owner.id, 'save_restaurant', [businessId, null, fullInput({ name: 'x' })]), { code: 'invalid_name' });
    await rejectsWith(rpc(owner.id, 'save_restaurant', [businessId, null, fullInput({ fssai_number: '123' })]), { code: 'invalid_fssai' });
    await rejectsWith(rpc(owner.id, 'save_restaurant', [businessId, null, fullInput({ gst_percent: 7 })]), { code: 'invalid_gst' });
    await rejectsWith(rpc(owner.id, 'save_restaurant', [businessId, null, fullInput({ postal_code: '12' })]), { code: 'invalid_postal_code' });
    const r = await rpc(owner.id, 'save_restaurant', [businessId, null, fullInput({ contact_phone: '98765 43210' })]);
    assert.equal(r.contact_phone, '+919876543210');
  });

  test('only the owner adds restaurants and payout details', async () => {
    const v = await completeRestaurant();
    const other = await createUser('other');
    await rejectsWith(rpc(other.id, 'save_restaurant', [v.businessId, null, fullInput()]), { status: 403 });
    await rejectsWith(rpc(other.id, 'get_restaurant_payout', [v.r.id]), { status: 403 });
    await rejectsWith(rpc(v.owner.id, 'save_restaurant_payout', [v.r.id, { method: 'bank', account_holder: 'A Foods', account_number: '12', ifsc: 'SBIN0001234' }]), { code: 'invalid_account_number' });
    await rejectsWith(rpc(v.owner.id, 'save_restaurant_payout', [v.r.id, { method: 'bank', account_holder: 'A Foods', account_number: '123456789012', ifsc: 'BAD' }]), { code: 'invalid_ifsc' });
    await rejectsWith(rpc(v.owner.id, 'save_restaurant_payout', [v.r.id, { method: 'upi', account_holder: 'A Foods', upi_id: 'nope' }]), { code: 'invalid_upi' });
  });

  test('payout details are masked everywhere except the owner payout form', async () => {
    const v = await completeRestaurant();
    const r = await rpc(v.owner.id, 'save_restaurant_payout', [v.r.id, { method: 'bank', account_holder: 'A Foods', account_number: '123456789012', ifsc: 'sbin0001234' }]);
    assert.equal(r.payout.method, 'bank');
    assert.ok(!JSON.stringify(r).includes('123456789012'));
    const full = await rpc(v.owner.id, 'get_restaurant_payout', [v.r.id]);
    assert.equal(full.account_number, '123456789012');
    assert.equal(full.ifsc, 'SBIN0001234');
    const adminView = await rpc(admin.id, 'admin_get_restaurant', [v.r.id]);
    assert.ok(!JSON.stringify(adminView).includes('123456789012'));
    // No client can read the table directly.
    await assert.rejects(as(v.owner.id, (q) => q(`select account_number from public.restaurant_payout_accounts`)));
  });

  test('100% profile moves to pending verification automatically, and back to incomplete when something is removed', async () => {
    const v = await completeRestaurant();
    assert.equal(v.r.completion.score, 100);
    assert.equal(v.r.status, 'pending_verification');
    assert.ok(v.r.submitted_at);
    const doc = v.r.documents.find((d) => d.doc_type === 'kitchen_photo');
    const r = await rpc(v.owner.id, 'remove_restaurant_document', [doc.id]);
    assert.equal(r.completion.score, 95);
    assert.deepEqual(r.completion.missing, ['kitchen_photo']);
    assert.equal(r.status, 'incomplete');
  });

  test('fewer than 3 menu items is not complete', async () => {
    const v = await completeRestaurant();
    const r = await rpc(v.owner.id, 'archive_menu_item', [v.items[0].id]);
    const now = await rpc(v.owner.id, 'get_restaurant', [v.r.id]);
    assert.ok(now.completion.missing.includes('menu'));
    assert.equal(now.status, 'incomplete');
    assert.ok(r);
  });

  test('clients cannot write restaurants directly', async () => {
    const v = await completeRestaurant();
    await assert.rejects(as(v.owner.id, (q) => q(`update public.restaurants set status = 'verified' where id = $1`, [v.r.id])));
  });
});

describe('admin verification and discount', () => {
  test('cannot verify below 100%; verify, suspend, reactivate', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const draft = await rpc(owner.id, 'save_restaurant', [businessId, null, fullInput()]);
    await rejectsWith(rpc(admin.id, 'admin_set_restaurant_status', [draft.id, 'verify', null]), { status: 409 });

    const v = await completeRestaurant();
    await rejectsWith(rpc(v.owner.id, 'admin_set_restaurant_status', [v.r.id, 'verify', null]), { status: 403 });
    const r = await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'verify', null]);
    assert.equal(r.status, 'verified');
    await rejectsWith(rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'suspend', null]), { code: 'reason_required' });
    assert.equal((await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'suspend', 'Food complaints'])).status, 'suspended');
    assert.equal((await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'reactivate', null])).status, 'verified');
    const n = await one(`select count(*)::int as n from public.notifications where category = 'food' and data ->> 'restaurant_id' = $1`, [v.r.id]);
    assert.ok(n.n >= 1);
  });

  test('rejected restaurant goes back to pending when the owner fixes and saves', async () => {
    const v = await completeRestaurant();
    assert.equal((await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'reject', 'FSSAI certificate is blurred'])).status, 'rejected');
    const r = await rpc(v.owner.id, 'add_restaurant_document', [v.r.id, 'fssai_certificate', `${v.businessId}/${v.r.id}/new.pdf`, 'new.pdf']);
    assert.equal(r.status, 'pending_verification');
  });

  test('admin list and pending count', async () => {
    const v = await completeRestaurant();
    const pendingBefore = await rpc(admin.id, 'admin_count_restaurants_pending');
    assert.ok(pendingBefore >= 1);
    const rows = await rpc(admin.id, 'admin_list_restaurants', ['pending_verification', v.r.name, 500]);
    const row = rows.find((x) => x.id === v.r.id);
    assert.ok(row);
    assert.equal(row.profile_score, 100);
    assert.equal(row.menu_item_count, 3);
    await rpc(admin.id, 'admin_set_restaurant_status', [v.r.id, 'verify', null]);
    assert.equal(await rpc(admin.id, 'admin_count_restaurants_pending'), pendingBefore - 1);
    await rejectsWith(rpc(v.owner.id, 'admin_list_restaurants', [null, null, 10]), { status: 403 });
  });

  test('only admin sets the customer discount, 0 to 50%', async () => {
    const v = await verifiedRestaurant();
    await rejectsWith(rpc(v.owner.id, 'admin_set_restaurant_discount', [v.r.id, 10, null, null]), { status: 403 });
    await rejectsWith(rpc(admin.id, 'admin_set_restaurant_discount', [v.r.id, 60, null, null]), { code: 'invalid_discount' });
    await rejectsWith(rpc(admin.id, 'admin_set_restaurant_discount', [v.r.id, 10, null, '2020-01-01']), { code: 'invalid_valid_until' });
    const r = await rpc(admin.id, 'admin_set_restaurant_discount', [v.r.id, 10, 'Agreed with owner on call', null]);
    assert.equal(Number(r.customer_discount_percent), 10);
    assert.equal(Number(r.discount_now_percent), 10);
    const audit = await one(`select count(*)::int as n from public.audit_logs where entity_id = $1 and action like '%discount%'`, [v.r.id]);
    assert.ok(audit.n >= 1);
    // An expired discount no longer applies.
    await sql(`update public.restaurants set discount_valid_until = current_date - 1 where id = $1`, [v.r.id]);
    assert.equal(Number((await rpc(v.owner.id, 'get_restaurant', [v.r.id])).discount_now_percent), 0);
  });
});

describe('menu', () => {
  test('categories and items; price and prep validated', async () => {
    const v = await completeRestaurant();
    const menu = await rpc(v.owner.id, 'save_menu_category', [v.r.id, null, 'Tiffins', 1]);
    const cat = menu.categories.find((c) => c.name === 'Tiffins');
    await rejectsWith(rpc(v.owner.id, 'save_menu_category', [v.r.id, null, 'Tiffins', 2]), { status: 409 });
    await rejectsWith(rpc(v.owner.id, 'save_menu_item', [v.r.id, null, { name: 'Pongal', price_paise: 50 }]), { code: 'invalid_price' });
    await rejectsWith(rpc(v.owner.id, 'save_menu_item', [v.r.id, null, { name: 'Pongal', price_paise: 8000, prep_minutes: 500 }]), { code: 'invalid_prep_minutes' });
    const m2 = await rpc(v.owner.id, 'save_menu_item', [v.r.id, null, { name: 'Pongal', price_paise: 8000, category_id: cat.id, item_type: 'veg' }]);
    assert.equal(m2.items.find((i) => i.name === 'Pongal').category_id, cat.id);
  });
});

describe('restaurant staff', () => {
  test('staff handle orders and stock at assigned restaurants only, never edit the menu or payouts', async () => {
    const v = await verifiedRestaurant();
    const u = await createUser('cook');
    const memberId = await rpc(v.owner.id, 'add_business_member', [v.businessId, u.email, 'restaurant_staff', null, []]);
    const m = await one(`select permissions from public.business_members where id = $1`, [memberId]);
    assert.deepEqual([...m.permissions].sort(), ['food.orders', 'menu.stock']);
    await assert.rejects(rpc(v.owner.id, 'add_business_member', [v.businessId, (await createUser('c2')).email, 'restaurant_staff', ['bookings.view'], []]));

    await rejectsWith(rpc(u.id, 'set_menu_item_available', [v.items[0].id, false]), { status: 403 });
    await rpc(v.owner.id, 'set_member_restaurants', [memberId, [v.r.id]]);
    const menu = await rpc(u.id, 'set_menu_item_available', [v.items[0].id, false]);
    assert.equal(menu.items.find((i) => i.id === v.items[0].id).is_available, false);
    await rejectsWith(rpc(u.id, 'save_menu_item', [v.r.id, v.items[0].id, { name: 'Idli', price_paise: 1 }]), { status: 403 });
    await rejectsWith(rpc(u.id, 'save_restaurant_payout', [v.r.id, { method: 'upi', account_holder: 'Me', upi_id: 'me@okaxis' }]), { status: 403 });
    assert.equal((await rpc(u.id, 'set_restaurant_accepting', [v.r.id, false])).accepting_orders, false);
    const access = await rpc(u.id, 'my_business_access');
    assert.deepEqual(access[0].restaurant_ids, [v.r.id]);
  });
});

describe('order actions', () => {
  test('accept, start, ready, picked up with the right code; customer is notified', async () => {
    const v = await verifiedRestaurant();
    const { order, customer } = await placeOrder(v.r.id, v.items);
    const list = await rpc(v.owner.id, 'list_restaurant_orders', [v.r.id, 'open', 50]);
    const row = list.find((o) => o.id === order.id);
    assert.equal(row.items.length, 3);
    assert.equal(row.customer_first_name.length > 0, true);
    assert.equal((await rpc(v.owner.id, 'food_order_action', [order.id, 'accept', null, null])).status, 'accepted');
    assert.equal((await rpc(v.owner.id, 'food_order_action', [order.id, 'start', null, null])).status, 'preparing');
    assert.equal((await rpc(v.owner.id, 'food_order_action', [order.id, 'ready', null, null])).status, 'ready');
    const wrong = order.pickup_code === '0000' ? '1111' : '0000';
    await rejectsWith(rpc(v.owner.id, 'food_order_action', [order.id, 'picked_up', wrong, null]), { code: 'wrong_pickup_code' });
    const done = await rpc(v.owner.id, 'food_order_action', [order.id, 'picked_up', order.pickup_code, null]);
    assert.equal(done.status, 'picked_up');
    const n = await one(`select count(*)::int as n from public.notifications where recipient_id = $1 and category = 'food'`, [customer.id]);
    assert.equal(n.n, 4);
    const ev = await one(`select count(*)::int as n from public.food_order_events where order_id = $1`, [order.id]);
    assert.equal(ev.n, 4);
  });

  test('reject needs a reason and starts a refund; cannot accept after the 10 minute window', async () => {
    const v = await verifiedRestaurant();
    const { order } = await placeOrder(v.r.id, v.items);
    await rejectsWith(rpc(v.owner.id, 'food_order_action', [order.id, 'reject', null, null]), { code: 'reason_required' });
    const r = await rpc(v.owner.id, 'food_order_action', [order.id, 'reject', null, 'Dosa batter finished']);
    assert.equal(r.status, 'rejected');
    assert.equal((await one(`select refund_status from public.food_orders where id = $1`, [order.id])).refund_status, 'pending');

    const late = await placeOrder(v.r.id, v.items, { acceptInMin: -1 });
    await rejectsWith(rpc(v.owner.id, 'food_order_action', [late.order.id, 'accept', null, null]), { code: 'accept_window_over' });
  });

  test('no-show only 30 minutes after ready time', async () => {
    const v = await verifiedRestaurant();
    const { order } = await placeOrder(v.r.id, v.items, { readyInMin: 0 });
    await rpc(v.owner.id, 'food_order_action', [order.id, 'accept', null, null]);
    await rpc(v.owner.id, 'food_order_action', [order.id, 'ready', null, null]);
    await rejectsWith(rpc(v.owner.id, 'food_order_action', [order.id, 'no_show', null, null]), { code: 'too_early' });
    await sql(`update public.food_orders set ready_by = now() - interval '31 minutes', ready_at = now() - interval '31 minutes' where id = $1`, [order.id]);
    assert.equal((await rpc(v.owner.id, 'food_order_action', [order.id, 'no_show', null, null])).status, 'no_show');
  });

  test('outsiders cannot see or act on orders', async () => {
    const v = await verifiedRestaurant();
    const { order, customer } = await placeOrder(v.r.id, v.items);
    const other = await createUser('other');
    await rejectsWith(rpc(other.id, 'food_order_action', [order.id, 'accept', null, null]), { status: 403 });
    await rejectsWith(rpc(other.id, 'list_restaurant_orders', [v.r.id, 'all', 10]), { status: 403 });
    const seen = await as(other.id, (q) => q(`select id from public.food_orders where id = $1`, [order.id]));
    assert.equal(seen.length, 0);
    const own = await as(customer.id, (q) => q(`select id from public.food_orders where id = $1`, [order.id]));
    assert.equal(own.length, 1);
  });

  test('money check: total = food - discount + GST + fee', async () => {
    const v = await verifiedRestaurant();
    await assert.rejects(sql(
      `insert into public.food_orders (restaurant_id, customer_id, ready_by, accept_by, food_subtotal_paise, restaurant_payout_paise, total_paise)
       values ($1, (select id from public.profiles limit 1), now(), now(), 10000, 10000, 10000)`, [v.r.id]));
  });

  test('admin orders list with filters and stats', async () => {
    const v = await verifiedRestaurant();
    const a = await placeOrder(v.r.id, v.items, { discountPct: 10 });
    const b = await placeOrder(v.r.id, v.items);
    await rpc(v.owner.id, 'food_order_action', [a.order.id, 'accept', null, null]);
    await rpc(v.owner.id, 'food_order_action', [a.order.id, 'picked_up', a.order.pickup_code, null]);
    await rpc(v.owner.id, 'food_order_action', [b.order.id, 'reject', null, 'Closed early']);
    const all = await rpc(admin.id, 'admin_list_restaurant_orders', [v.r.id, null, null, null, null, 50, 0]);
    assert.equal(all.total, 2);
    assert.ok(all.rows[0].events.length >= 1);
    const rejected = await rpc(admin.id, 'admin_list_restaurant_orders', [v.r.id, 'rejected', null, null, null, 50, 0]);
    assert.equal(rejected.total, 1);
    const byNo = await rpc(admin.id, 'admin_list_restaurant_orders', [v.r.id, null, null, null, a.order.order_no, 50, 0]);
    assert.equal(byNo.total, 1);
    const detail = await rpc(admin.id, 'admin_get_restaurant', [v.r.id]);
    assert.equal(detail.stats.orders, 2);
    assert.equal(detail.stats.kept_orders, 1);
    assert.equal(detail.stats.missed, 1);
    assert.equal(detail.stats.platform_fee_paise, 1499);
    assert.equal(detail.stats.owed_paise, a.order.restaurant_payout_paise);
    // 20000 food - 2000 discount = 18000 + 900 GST
    assert.equal(a.order.restaurant_payout_paise, 18900);
  });
});
