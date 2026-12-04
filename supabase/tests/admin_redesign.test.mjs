// Admin panel redesign: roadside requests per garage, Attention counts and
// revenue by source. See 20261128000200_admin_redesign.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { rpc, sql, rejectsWith, closePool, createUser, createStaff, createBusiness, nextPhone, approvedStation, hold, setFee, ist } from './lib/db.mjs';

after(async () => {
  await setFee(0);
  await closePool();
});

let admin;
before(async () => {
  admin = await createStaff('admin', { 'finance.read': true });
  await setFee(1200);
});

const freshArea = () => ({ latitude: +(-40 + Math.random() * 30).toFixed(6), longitude: +(-170 + Math.random() * 100).toFixed(6) });
const north = (p, km) => ({ latitude: +(p.latitude + km * 0.009).toFixed(6), longitude: p.longitude });

async function verifiedGarage(at, city = 'Hyderabad') {
  const owner = await createUser('garageowner');
  const businessId = await createBusiness(owner, 'Test Garage Co');
  const g = await rpc(owner.id, 'save_garage', [businessId, null, {
    name: 'Test Garage', address_line1: '1 Service Road', city, district: 'Rangareddy', state: 'Telangana', postal_code: '500032',
    latitude: at.latitude, longitude: at.longitude, contact_phone: nextPhone(),
    services: ['battery_issue', 'out_of_charge', 'tyre_puncture', 'mechanical_issue', 'towing'], vehicle_types: ['two_wheeler', 'four_wheeler'],
  }]);
  for (const t of ['owner_id_proof', 'shop_photo']) {
    await rpc(owner.id, 'add_garage_document', [g.id, t, `${businessId}/${g.id}/${t}-${randomUUID()}.jpg`, `${t}.jpg`]);
  }
  await rpc(owner.id, 'submit_garage_for_verification', [g.id]);
  await rpc(admin.id, 'admin_set_garage_status', [g.id, 'verify', null]);
  await rpc(owner.id, 'set_garage_online', [g.id, true]);
  return g.id;
}

const newRequest = (customer, at) => rpc(customer.id, 'create_assistance_request', [randomUUID(), {
  breakdown_type: 'out_of_charge', vehicle_type: 'two_wheeler', vehicle_make_model: 'Ather 450X', vehicle_number: 'TS 09 AB 1234',
  latitude: at.latitude, longitude: at.longitude, location_accuracy_m: 12, address_text: 'Gachibowli, Hyderabad', contact_phone: '9876543210',
}]);

describe('roadside requests on the garage page', () => {
  test('filter by garage (offered or assigned) and by still looking for a garage', async () => {
    const centre = freshArea();
    const near = await verifiedGarage(north(centre, 2));
    const far = await verifiedGarage(north(centre, 12));
    const customer = await createUser('rider');
    const r = await newRequest(customer, centre);

    const forNear = await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, null, 50, near, false]);
    assert.deepEqual(forNear.map((x) => x.id), [r.id], 'offered to the nearby garage');
    const forFar = await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, null, 50, far, false]);
    assert.equal(forFar.length, 0, 'never offered to the far garage');

    const waiting = await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, r.reference, 50, null, true]);
    assert.deepEqual(waiting.map((x) => x.id), [r.id]);

    // Once the garage takes it, it is no longer "looking for a garage".
    await sql(`update public.assistance_requests set assigned_garage_id = $2, status = 'accepted' where id = $1`, [r.id, near]);
    assert.equal((await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, r.reference, 50, null, true])).length, 0);
    assert.equal((await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, null, 50, near, false])).length, 1);

    // Old 5-argument calls still work.
    assert.ok(Array.isArray(await rpc(admin.id, 'admin_list_assistance_requests', [null, null, null, r.reference, 50])));
  });
});

describe('attention counts', () => {
  test('admin sees every count it has permission for; others are refused or limited', async () => {
    const c = await rpc(admin.id, 'admin_attention_counts');
    for (const k of ['connectors', 'locations', 'applications', 'partners', 'garages', 'reports', 'roadside_unassigned']) {
      assert.equal(typeof c[k], 'number', k);
    }
    assert.equal(c.restaurants, undefined, 'no restaurants until the food work exists');

    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'admin_attention_counts'), { status: 403 });

    const support = await createStaff('customer_support');
    const s = await rpc(support.id, 'admin_attention_counts');
    assert.equal(s.connectors, undefined);
  });

  test('a new connector request raises the count', async () => {
    const before = (await rpc(admin.id, 'admin_attention_counts')).connectors;
    const s = await approvedStation({ points: ['C1'] });
    await rpc(s.owner.id, 'request_connector', [s.pointIds[0], `Plug ${randomUUID().slice(0, 6)}`, 'dc', 60, null, `${s.businessId}/${s.stationId}/${randomUUID()}.jpg`]);
    const after = (await rpc(admin.id, 'admin_attention_counts')).connectors;
    assert.equal(after, before + 1);
  });
});

describe('revenue by source', () => {
  const year = 1960 + Math.floor(Math.random() * 25);
  const month = 1 + Math.floor(Math.random() * 12);
  const pad = (n) => String(n).padStart(2, '0');
  const day = (d) => `${year}-${pad(month)}-${pad(d)}`;
  const at = (d) => new Date(`${day(d)}T12:00:00+05:30`).toISOString();
  const city = `Testpur${randomUUID().slice(0, 5)}`;

  let slot = 0;
  async function paidBooking(station, capturedOn) {
    slot += 1;
    const customer = await createUser('customer');
    const b = await hold(customer, station.pointIds[0], ist(1, 6 + slot, 0), 30);
    const order = `order_${randomUUID().slice(0, 18)}`;
    await rpc('service', 'record_payment_order', [b.id, order, 1200, 'INR', b.reference]);
    await rpc('service', 'record_gateway_payment', [order, `pay_${randomUUID().slice(0, 18)}`, 1200, 'INR', 'captured', 'upi', 28, 4, null, null, capturedOn]);
  }

  test('bookings net revenue, zero-filled series, city filter and garages at zero', async () => {
    const st = await approvedStation({ points: ['R1'] });
    await sql(`update public.stations set city = $2 where id = $1`, [st.stationId, city]);
    await paidBooking(st, at(3));
    await paidBooking(st, at(20));

    const r = await rpc(admin.id, 'admin_revenue_by_source', [day(1), day(28), city]);
    assert.equal(r.bucket, 'day');
    assert.equal(r.bookings.paid_bookings, 2);
    assert.equal(r.bookings.gross_paise, 2400);
    assert.equal(r.bookings.revenue_paise, 2400 - 2 * 28);
    assert.equal(r.total_paise, r.bookings.revenue_paise);
    assert.equal(r.series.length, 28);
    assert.equal(r.series.reduce((s, x) => s + x.bookings_paise, 0), r.bookings.revenue_paise);
    assert.equal(r.restaurants.available, false);
    assert.equal(r.restaurants.revenue_paise, 0);
    assert.equal(r.garages.revenue_paise, 0);
    assert.ok(r.cities.some((c) => c.toLowerCase() === city.toLowerCase()));

    const other = await rpc(admin.id, 'admin_revenue_by_source', [day(1), day(28), 'Nowhere-City']);
    assert.equal(other.bookings.paid_bookings, 0);

    const longer = await rpc(admin.id, 'admin_revenue_by_source', [`${year}-01-01`, `${year}-06-30`, city]);
    assert.equal(longer.bucket, 'week');
    const year2 = await rpc(admin.id, 'admin_revenue_by_source', [`${year}-01-01`, `${year}-12-31`, city]);
    assert.equal(year2.bucket, 'month');
    assert.equal(year2.series.length, 12);
  });

  test('needs finance.read and a sane range', async () => {
    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'admin_revenue_by_source', [day(1), day(2), null]), { status: 403 });
    await rejectsWith(rpc(admin.id, 'admin_revenue_by_source', [day(5), day(1), null]), { code: 'invalid_range' });
  });
});
