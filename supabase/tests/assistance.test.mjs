// Roadside assistance: garages in the business app, broadcast to nearby
// garages, atomic acceptance, timeouts, radius expansion, job status,
// cancellations, ratings, RLS and admin. See 20261105000*_*.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { as, rpc, sql, one, rejectsWith, closePool, createUser, createStaff, createBusiness, nextPhone } from './lib/db.mjs';

after(closePool);

let admin;
before(async () => {
  admin = await createStaff('admin');
});

// 1 km north is about 0.009 degrees of latitude.
const north = (p, km) => ({ latitude: +(p.latitude + km * 0.009).toFixed(6), longitude: p.longitude });
/** A random spot (away from India, where other tests put stations), so garages of one test never see another's requests. */
const freshArea = () => ({ latitude: +(-40 + Math.random() * 30).toFixed(6), longitude: +(-170 + Math.random() * 100).toFixed(6) });

const garageInput = (at, overrides = {}) => ({
  name: 'Test Garage',
  address_line1: '1 Service Road',
  city: 'Hyderabad',
  district: 'Rangareddy',
  state: 'Telangana',
  postal_code: '500032',
  latitude: at.latitude,
  longitude: at.longitude,
  contact_phone: nextPhone(),
  services: ['battery_issue', 'out_of_charge', 'tyre_puncture', 'mechanical_issue', 'towing'],
  vehicle_types: ['two_wheeler', 'four_wheeler'],
  ...overrides,
});

/** Owner + business + garage, documents, verified by admin, switched online. */
async function verifiedGarage(at, { online = true, overrides = {}, owner } = {}) {
  owner ??= await createUser('garageowner');
  const businessId = await createBusiness(owner, 'Test Garage Co');
  const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(at, overrides)]);
  for (const t of ['owner_id_proof', 'shop_photo']) {
    await rpc(owner.id, 'add_garage_document', [g.id, t, `${businessId}/${g.id}/${t}-${randomUUID()}.jpg`, `${t}.jpg`]);
  }
  await rpc(owner.id, 'submit_garage_for_verification', [g.id]);
  await rpc(admin.id, 'admin_set_garage_status', [g.id, 'verify', null]);
  if (online) await rpc(owner.id, 'set_garage_online', [g.id, true]);
  return { owner, businessId, garageId: g.id };
}

const requestInput = (at, overrides = {}) => ({
  breakdown_type: 'out_of_charge',
  vehicle_type: 'two_wheeler',
  vehicle_make_model: 'Ather 450X',
  vehicle_number: 'TS 09 AB 1234',
  latitude: at.latitude,
  longitude: at.longitude,
  location_accuracy_m: 12,
  address_text: 'Gachibowli, Hyderabad',
  landmark: 'Near the flyover',
  contact_phone: '9876543210',
  ...overrides,
});

const newRequest = (customer, at, overrides = {}, key = randomUUID()) =>
  rpc(customer.id, 'create_assistance_request', [key, requestInput(at, overrides)]);

const offerFor = (requestId, garageId) =>
  one(`select * from public.assistance_offers where request_id = $1 and garage_id = $2 order by round desc limit 1`,
    [requestId, garageId]);

const expireRound = (requestId) =>
  sql(`update public.assistance_requests set round_expires_at = now() - interval '1 second' where id = $1`, [requestId]);

/** Customer at the centre; A 2.1 km, B 3.8 km, C 4.5 km (offline), D 7 km, E 12 km. */
async function scene() {
  const centre = freshArea();
  const [A, B, C, D, E] = [
    await verifiedGarage(north(centre, 2.1)),
    await verifiedGarage(north(centre, 3.8)),
    await verifiedGarage(north(centre, 4.5), { online: false }),
    await verifiedGarage(north(centre, 7)),
    await verifiedGarage(north(centre, 12)),
  ];
  const customer = await createUser('rider');
  return { centre, A, B, C, D, E, customer };
}

describe('one business app for stations and garages', () => {
  test('a new business offers charging only; its access lists capabilities and garages', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const access = await rpc(owner.id, 'my_business_access');
    assert.deepEqual(access[0].capabilities, ['charging']);
    assert.deepEqual(access[0].garage_ids, []);
  });

  test('owner can switch to both, or garage only when there are no stations', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    assert.deepEqual(await rpc(owner.id, 'set_business_capabilities', [businessId, ['garage', 'charging']]), ['charging', 'garage']);
    assert.deepEqual(await rpc(owner.id, 'set_business_capabilities', [businessId, ['garage']]), ['garage']);
    await rejectsWith(rpc(owner.id, 'set_business_capabilities', [businessId, []]), { code: 'invalid_capabilities' });
    await rejectsWith(rpc(owner.id, 'set_business_capabilities', [businessId, ['fuel']]), { code: 'invalid_capabilities' });
  });

  test('clients cannot write capabilities directly', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    await assert.rejects(as(owner.id, (q) => q(`update public.businesses set capabilities = '{garage}' where id = $1`, [businessId])));
  });

  test('adding the first garage turns the garage capability on and keeps charging', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(freshArea())]);
    assert.equal(g.status, 'draft');
    const access = await rpc(owner.id, 'my_business_access');
    assert.deepEqual(access[0].capabilities, ['charging', 'garage']);
    assert.deepEqual(access[0].garage_ids, [g.id]);
  });

  test('cannot turn charging off while stations exist', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    await as(owner.id, (q) => q(
      `insert into public.stations (business_id, name, address_line1, city, district, state, postal_code, latitude, longitude, contact_phone)
       values ($1, 'Station One', '1 Road', 'Hyderabad', 'Rangareddy', 'Telangana', '500032', 17.4, 78.4, $2)`, [businessId, nextPhone()]));
    await rejectsWith(rpc(owner.id, 'set_business_capabilities', [businessId, ['garage']]), { code: 'has_stations' });
  });
});

describe('garage setup and verification', () => {
  test('input is validated', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const at = freshArea();
    await rejectsWith(rpc(owner.id, 'save_garage', [businessId, null, garageInput(at, { services: [] })]), { code: 'invalid_services' });
    await rejectsWith(rpc(owner.id, 'save_garage', [businessId, null, garageInput(at, { contact_phone: '123' })]), { code: 'invalid_phone' });
    await rejectsWith(rpc(owner.id, 'save_garage', [businessId, null, garageInput(at, { opens_at: '09:00' })]), { code: 'invalid_hours' });
    const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(at, { contact_phone: '98765 43210', opens_at: '22:00', closes_at: '06:00' })]);
    assert.equal(g.contact_phone, '+919876543210');
    assert.equal(g.opens_at, '22:00');
  });

  test('submitting needs an ID proof and a shop photo', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(freshArea())]);
    await rejectsWith(rpc(owner.id, 'submit_garage_for_verification', [g.id]), { code: 'documents_missing' });
    await rejectsWith(rpc(owner.id, 'add_garage_document', [g.id, 'shop_photo', `other/${g.id}/x.jpg`]), { code: 'invalid_storage_path' });
  });

  test('admin verification activates the garage and a pending business; staff are notified', async () => {
    const { owner, businessId, garageId } = await verifiedGarage(freshArea(), { online: false });
    const g = await rpc(owner.id, 'get_garage', [garageId]);
    assert.equal(g.status, 'active');
    assert.ok(g.documents.every((d) => d.review_status === 'approved'));
    assert.equal((await one(`select status from public.businesses where id = $1`, [businessId])).status, 'active');
    const n = await one(`select * from public.notifications where recipient_id = $1 and type = 'garage.verify'`, [owner.id]);
    assert.ok(n);
  });

  test('a draft garage cannot go online; suspend switches it off', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(freshArea())]);
    await rejectsWith(rpc(owner.id, 'set_garage_online', [g.id, true]), { code: 'garage_not_verified' });
    const v = await verifiedGarage(freshArea());
    await rejectsWith(rpc(admin.id, 'admin_set_garage_status', [v.garageId, 'suspend', '']), { code: 'reason_required' });
    const s = await rpc(admin.id, 'admin_set_garage_status', [v.garageId, 'suspend', 'Too many cancellations']);
    assert.equal(s.status, 'suspended');
    assert.equal(s.is_online, false);
    assert.equal((await rpc(admin.id, 'admin_set_garage_status', [v.garageId, 'reactivate', null])).status, 'active');
  });

  test('mechanics respond at their garages only and cannot edit the garage', async () => {
    const v = await verifiedGarage(freshArea());
    const mech = await createUser('mech');
    const memberId = await rpc(v.owner.id, 'add_business_member', [v.businessId, mech.email, 'mechanic', null, []]);
    const m = await one(`select permissions from public.business_members where id = $1`, [memberId]);
    assert.deepEqual(m.permissions, ['assist.respond']);
    await rejectsWith(rpc(mech.id, 'set_garage_online', [v.garageId, true]), { status: 403 });
    await rpc(v.owner.id, 'set_member_garages', [memberId, [v.garageId]]);
    assert.equal((await rpc(mech.id, 'set_garage_online', [v.garageId, true])).is_online, true);
    await rejectsWith(rpc(mech.id, 'save_garage', [v.businessId, v.garageId, garageInput(freshArea())]), { status: 403 });
    await assert.rejects(rpc(v.owner.id, 'add_business_member', [v.businessId, (await createUser('m2')).email, 'mechanic', ['bookings.view'], []]));
  });

  test('non-admins cannot verify', async () => {
    const owner = await createUser('owner');
    const businessId = await createBusiness(owner);
    const g = await rpc(owner.id, 'save_garage', [businessId, null, garageInput(freshArea())]);
    await rejectsWith(rpc(owner.id, 'admin_set_garage_status', [g.id, 'verify', null]), { status: 403 });
  });
});

describe('finding garages and creating a request', () => {
  let s;
  before(async () => {
    s = await scene();
  });

  test('guests see verified garages within 5 km, nearest first, offline marked unavailable', async () => {
    const list = await rpc('anon', 'find_nearby_garages', [s.centre.latitude, s.centre.longitude, 5, null, null]);
    const ids = list.map((g) => g.id);
    assert.deepEqual(ids, [s.A.garageId, s.B.garageId, s.C.garageId]);
    assert.equal(list.find((g) => g.id === s.C.garageId).available, false);
    assert.ok(Math.abs(list[0].distance_km - 2.1) < 0.2);
    assert.equal(list[0].contact_phone, undefined);
  });

  test('the request goes to available garages within 5 km only', async () => {
    const r = await newRequest(s.customer, s.centre);
    assert.equal(r.status, 'searching');
    assert.equal(r.existing, false);
    assert.equal(r.garages_notified, 2);
    assert.ok(r.seconds_left > 50 && r.seconds_left <= 60);
    const offers = await sql(`select garage_id from public.assistance_offers where request_id = $1`, [r.id]);
    assert.deepEqual(offers.map((o) => o.garage_id).sort(), [s.A.garageId, s.B.garageId].sort());
    const n = await one(`select * from public.notifications where recipient_id = $1 and type = 'assistance.new_offer'`, [s.A.owner.id]);
    assert.equal(n.category, 'assistance');
    assert.equal(n.data.request_id, r.id);
  });

  test('a garage sees breakdown, vehicle and distance but no phone or exact pin before accepting', async () => {
    const live = await rpc(s.A.owner.id, 'list_garage_requests', [s.A.garageId, 'live']);
    assert.equal(live.offers.length, 1);
    const o = live.offers[0];
    assert.equal(o.breakdown_type, 'out_of_charge');
    assert.equal(o.vehicle_make_model, 'Ather 450X');
    assert.equal(o.customer_phone, null);
    assert.equal(o.landmark, null);
    assert.equal(o.vehicle_number, null);
    assert.equal(o.location_exact, false);
    assert.ok(o.seconds_left > 0);
  });

  test('retrying the same tap returns the same request; a new tap returns the open one', async () => {
    const first = await rpc(s.customer.id, 'get_my_assistance_request', [null]);
    const again = await newRequest(s.customer, s.centre, {}, (await one(`select client_request_id from public.assistance_requests where id = $1`, [first.id])).client_request_id);
    assert.equal(again.id, first.id);
    assert.equal(again.existing, true);
    const other = await newRequest(s.customer, s.centre);
    assert.equal(other.id, first.id);
    assert.equal(other.existing, true);
    assert.equal((await one(`select count(*)::int as n from public.assistance_offers where request_id = $1`, [first.id])).n, 2);
  });

  test('validation: location, breakdown type and phone', async () => {
    const c = await createUser('rider');
    await rejectsWith(newRequest(c, s.centre, { latitude: null }), { code: 'invalid_location' });
    await rejectsWith(newRequest(c, s.centre, { breakdown_type: 'flat_battery' }), { code: 'invalid_input' });
    await rejectsWith(newRequest(c, s.centre, { contact_phone: '' }), { code: 'phone_required' });
    await rejectsWith(rpc('anon', 'create_assistance_request', [randomUUID(), requestInput(s.centre)]), { sqlstate: '42501' });
  });

  test('vehicle and service must match the garage', async () => {
    const t = await scene();
    const r = await newRequest(t.customer, t.centre, { vehicle_type: 'commercial' });
    assert.equal(r.status, 'no_response');
    assert.equal(r.garages_notified, 0);
    assert.equal(r.next_radius_km, 10);
  });
});

describe('atomic acceptance', () => {
  test('two garages accept at the same moment: exactly one wins, the other is told at once', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const oA = await offerFor(r.id, s.A.garageId);
    const oB = await offerFor(r.id, s.B.garageId);
    const results = await Promise.allSettled([
      rpc(s.A.owner.id, 'accept_assistance_offer', [oA.id, 12]),
      rpc(s.B.owner.id, 'accept_assistance_offer', [oB.id, 20]),
    ]);
    const ok = results.filter((x) => x.status === 'fulfilled');
    const failed = results.filter((x) => x.status === 'rejected');
    assert.equal(ok.length, 1);
    assert.equal(failed.length, 1);
    assert.equal(failed[0].reason.message, 'already_taken');
    const winner = ok[0].value.garage_id;
    const loser = winner === s.A.garageId ? s.B : s.A;
    const req = await one(`select * from public.assistance_requests where id = $1`, [r.id]);
    assert.equal(req.status, 'accepted');
    assert.equal(req.assigned_garage_id, winner);
    assert.equal((await offerFor(r.id, loser.garageId)).status, 'withdrawn');
    const n = await one(`select * from public.notifications where recipient_id = $1 and type = 'assistance.offer_withdrawn'`, [loser.owner.id]);
    assert.equal(n.title, 'Taken by another garage');
  });

  test('ten parallel accepts across garages still give one winner', async () => {
    const centre = freshArea();
    const garages = [];
    for (let i = 0; i < 10; i++) garages.push(await verifiedGarage(north(centre, 0.3 + i * 0.4)));
    const customer = await createUser('rider');
    const r = await newRequest(customer, centre);
    assert.equal(r.garages_notified, 10);
    const offers = await Promise.all(garages.map((g) => offerFor(r.id, g.garageId)));
    const results = await Promise.allSettled(garages.map((g, i) => rpc(g.owner.id, 'accept_assistance_offer', [offers[i].id, 10])));
    assert.equal(results.filter((x) => x.status === 'fulfilled').length, 1);
    assert.equal((await one(`select count(*)::int as n from public.assistance_offers where request_id = $1 and status = 'accepted'`, [r.id])).n, 1);
  });

  test('a late accept after the timer is refused', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const oA = await offerFor(r.id, s.A.garageId);
    await expireRound(r.id);
    await sql(`update public.assistance_offers set expires_at = now() - interval '1 second' where request_id = $1`, [r.id]);
    const err = await rejectsWith(rpc(s.A.owner.id, 'accept_assistance_offer', [oA.id, 10]), { status: 409 });
    assert.ok(['request_closed', 'offer_expired'].includes(err.message));
  });

  test('another garage\'s member cannot accept', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const oA = await offerFor(r.id, s.A.garageId);
    await rejectsWith(rpc(s.B.owner.id, 'accept_assistance_offer', [oA.id, 10]), { status: 403 });
  });

  test('a garage at capacity is not asked and cannot accept', async () => {
    const s = await scene();
    const r1 = await newRequest(s.customer, s.centre);
    await rpc(s.A.owner.id, 'accept_assistance_offer', [(await offerFor(r1.id, s.A.garageId)).id, 10]);
    const other = await createUser('rider');
    const r2 = await newRequest(other, s.centre);
    const asked = await sql(`select garage_id from public.assistance_offers where request_id = $1`, [r2.id]);
    assert.deepEqual(asked.map((x) => x.garage_id), [s.B.garageId]);
  });
});

describe('the job, from accept to rating', () => {
  let s;
  let r;
  before(async () => {
    s = await scene();
    r = await newRequest(s.customer, s.centre);
    await rpc(s.A.owner.id, 'accept_assistance_offer', [(await offerFor(r.id, s.A.garageId)).id, 15]);
  });

  test('after accepting, both sides see each other\'s contact details', async () => {
    const c = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.equal(c.status, 'accepted');
    assert.equal(c.garage.id, s.A.garageId);
    assert.match(c.garage.contact_phone, /^\+91/);
    assert.equal(c.eta_minutes, 15);
    const g = await rpc(s.A.owner.id, 'get_garage_request', [r.id, s.A.garageId]);
    assert.equal(g.customer_phone, '+919876543210');
    assert.equal(g.landmark, 'Near the flyover');
    assert.equal(g.vehicle_number, 'TS09AB1234');
    assert.equal(g.location_exact, true);
  });

  test('statuses follow the order; repairs wait for an approved estimate', async () => {
    const step = (st, note = null, est = null, fin = null) =>
      rpc(s.A.owner.id, 'update_assistance_status', [r.id, st, note, est, fin]);
    await rejectsWith(step('completed'), { code: 'invalid_transition' });
    await step('on_the_way');
    await rpc(s.A.owner.id, 'update_garage_location', [r.id, north(s.centre, 1).latitude, s.centre.longitude, null]);
    const c1 = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.ok(c1.garage_location);
    assert.ok(c1.eta_minutes >= 1 && c1.eta_minutes <= 10);
    await step('arrived');
    await step('inspection_started');
    await rejectsWith(step('estimate_shared'), { code: 'estimate_required' });
    await step('estimate_shared', 'Portable charge', 40000);
    await rejectsWith(step('service_in_progress'), { code: 'estimate_not_approved' });
    await rpc(s.customer.id, 'respond_to_estimate', [r.id, true]);
    await step('service_in_progress');
    await rejectsWith(rpc(s.customer.id, 'cancel_assistance_request', [r.id, 'changed_mind', null]), { code: 'service_in_progress' });
    const done = await step('completed');
    assert.equal(done.status, 'completed');
    assert.equal(done.final_amount_paise, 40000);
    const c = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.deepEqual(c.events.map((e) => e.to_status).filter((x, i, a) => a.indexOf(x) === i),
      ['searching', 'accepted', 'on_the_way', 'arrived', 'inspection_started', 'estimate_shared', 'service_in_progress', 'completed']);
    assert.equal(c.garage_location, null);
  });

  test('customer rates once; the garage average updates', async () => {
    await rpc(s.customer.id, 'submit_assistance_review', [r.id, 5, 'Quick help']);
    await rejectsWith(rpc(s.customer.id, 'submit_assistance_review', [r.id, 4, null]), { code: 'already_reviewed' });
    const g = await one(`select avg_rating, rating_count from public.garages where id = $1`, [s.A.garageId]);
    assert.equal(g.avg_rating, 5);
    assert.equal(g.rating_count, 1);
    const hist = await rpc(s.customer.id, 'list_my_assistance_requests', [10]);
    assert.equal(hist[0].review.rating, 5);
    const gh = await rpc(s.A.owner.id, 'list_garage_requests', [s.A.garageId, 'history']);
    assert.equal(gh.find((x) => x.id === r.id).review.rating, 5);
  });

  test('a new request is possible once the last one is closed', async () => {
    const n = await newRequest(s.customer, s.centre);
    assert.notEqual(n.id, r.id);
    assert.equal(n.existing, false);
  });
});

describe('timeouts and radius expansion', () => {
  test('no answer in time -> no_response, then 10 km asks only the new garage', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await expireRound(r.id);
    const c = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.equal(c.status, 'no_response');
    assert.equal(c.next_radius_km, 10);
    assert.equal((await offerFor(r.id, s.A.garageId)).status, 'expired');
    await rejectsWith(rpc(s.customer.id, 'expand_assistance_search', [r.id, 5]), { code: 'invalid_radius' });
    await rejectsWith(rpc(s.customer.id, 'expand_assistance_search', [r.id, 12]), { code: 'invalid_radius' });
    const e = await rpc(s.customer.id, 'expand_assistance_search', [r.id, 10]);
    assert.equal(e.status, 'searching');
    assert.equal(e.round, 2);
    assert.equal(e.garages_notified, 1);
    assert.equal((await offerFor(r.id, s.D.garageId)).round, 2);
    await expireRound(r.id);
    const e15 = await rpc(s.customer.id, 'expand_assistance_search', [r.id, 15]);
    assert.equal(e15.garages_notified, 1);
    assert.equal((await offerFor(r.id, s.E.garageId)).status, 'pending');
    assert.equal(e15.next_radius_km, null);
  });

  test('expanding is only allowed after no response', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await rejectsWith(rpc(s.customer.id, 'expand_assistance_search', [r.id, 10]), { code: 'invalid_status' });
  });

  test('when every garage rejects, the customer hears at once', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await rpc(s.A.owner.id, 'reject_assistance_offer', [(await offerFor(r.id, s.A.garageId)).id, 'Busy']);
    assert.equal((await rpc(s.customer.id, 'get_my_assistance_request', [r.id])).status, 'searching');
    await rpc(s.B.owner.id, 'reject_assistance_offer', [(await offerFor(r.id, s.B.garageId)).id, null]);
    assert.equal((await rpc(s.customer.id, 'get_my_assistance_request', [r.id])).status, 'no_response');
    // Try again at the same radius skips garages that said no.
    const again = await rpc(s.customer.id, 'retry_assistance_search', [r.id]);
    assert.equal(again.status, 'no_response');
    assert.equal(again.garages_notified, 0);
  });

  test('a garage that ignores 3 requests in a row is switched offline', async () => {
    const centre = freshArea();
    const g = await verifiedGarage(north(centre, 1));
    for (let i = 0; i < 3; i++) {
      const c = await createUser('rider');
      const r = await newRequest(c, centre);
      assert.equal(r.garages_notified, 1);
      await expireRound(r.id);
      await rpc(c.id, 'get_my_assistance_request', [r.id]);
    }
    const row = await one(`select is_online, auto_paused_at from public.garages where id = $1`, [g.garageId]);
    assert.equal(row.is_online, false);
    assert.ok(row.auto_paused_at);
    assert.ok(await one(`select 1 from public.notifications where recipient_id = $1 and type = 'assistance.auto_paused'`, [g.owner.id]));
    const back = await rpc(g.owner.id, 'set_garage_online', [g.garageId, true]);
    assert.equal(back.is_online, true);
    assert.equal(back.auto_paused_at, null);
  });

  test('the per-minute job closes ran-out rounds and requests left waiting', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await expireRound(r.id);
    const res = await rpc('service', 'run_assistance_jobs');
    assert.ok(res.rounds_closed >= 1);
    assert.equal((await one(`select status from public.assistance_requests where id = $1`, [r.id])).status, 'no_response');
    // Skip the updated_at trigger to age the row.
    await sql(`begin; set local session_replication_role = replica;
               update public.assistance_requests set updated_at = now() - interval '31 minutes' where id = '${r.id}';
               commit;`);
    await rpc('service', 'run_assistance_jobs');
    const c = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.equal(c.status, 'expired');
    assert.equal(c.last_cancellation.cancelled_by, 'system');
    await rejectsWith(rpc(s.customer.id, 'run_assistance_jobs'), { sqlstate: '42501' });
  });
});

describe('cancellations', () => {
  test('garage cancels with a reason; customer searches again without that garage', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await rpc(s.A.owner.id, 'accept_assistance_offer', [(await offerFor(r.id, s.A.garageId)).id, 10]);
    await rejectsWith(rpc(s.A.owner.id, 'garage_cancel_assistance', [r.id, 'other', '']), { code: 'reason_required' });
    await rpc(s.A.owner.id, 'garage_cancel_assistance', [r.id, 'vehicle_problem', 'Van broke down']);
    const c = await rpc(s.customer.id, 'get_my_assistance_request', [r.id]);
    assert.equal(c.status, 'garage_cancelled');
    assert.equal(c.garage, null);
    assert.equal(c.last_cancellation.reason_code, 'vehicle_problem');
    const again = await rpc(s.customer.id, 'retry_assistance_search', [r.id]);
    assert.equal(again.status, 'searching');
    const asked = await sql(`select garage_id from public.assistance_offers where request_id = $1 and round = $2`, [r.id, again.round]);
    assert.deepEqual(asked.map((x) => x.garage_id), [s.B.garageId]);
    assert.ok(await one(`select 1 from public.assistance_cancellations where request_id = $1 and cancelled_by = 'garage'`, [r.id]));
  });

  test('customer cancels while searching; garages\' cards are withdrawn', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const c = await rpc(s.customer.id, 'cancel_assistance_request', [r.id, 'got_help_elsewhere', null]);
    assert.equal(c.status, 'cancelled_by_customer');
    assert.equal((await offerFor(r.id, s.A.garageId)).status, 'withdrawn');
    await rejectsWith(rpc(s.customer.id, 'cancel_assistance_request', [r.id, 'other', null]), { code: 'invalid_status' });
  });

  test('admin cancels an assigned job with a reason', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    await rpc(s.A.owner.id, 'accept_assistance_offer', [(await offerFor(r.id, s.A.garageId)).id, 10]);
    await rejectsWith(rpc(admin.id, 'admin_cancel_assistance_request', [r.id, ' ']), { code: 'reason_required' });
    const row = await rpc(admin.id, 'admin_cancel_assistance_request', [r.id, 'Customer called support']);
    assert.equal(row.status, 'cancelled_by_admin');
    assert.ok(await one(`select 1 from public.notifications where recipient_id = $1 and type = 'assistance.cancelled'`, [s.A.owner.id]));
  });
});

describe('row level security', () => {
  test('customers read only their own requests; garages only once assigned', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const stranger = await createUser('rider');
    const seen = (who) => as(who, (q) => q(`select id from public.assistance_requests where id = $1`, [r.id]));
    assert.equal((await seen(s.customer.id)).length, 1);
    assert.equal((await seen(stranger.id)).length, 0);
    assert.equal((await seen(s.A.owner.id)).length, 0);
    const offersA = await as(s.A.owner.id, (q) => q(`select garage_id from public.assistance_offers where request_id = $1`, [r.id]));
    assert.deepEqual(offersA.map((o) => o.garage_id), [s.A.garageId]);
    await rpc(s.A.owner.id, 'accept_assistance_offer', [(await offerFor(r.id, s.A.garageId)).id, 10]);
    assert.equal((await seen(s.A.owner.id)).length, 1);
    assert.equal((await seen(s.B.owner.id)).length, 0);
    await rejectsWith(rpc(stranger.id, 'get_my_assistance_request', [r.id]), { status: 404 });
    await rejectsWith(rpc(s.B.owner.id, 'get_garage_request', [r.id, s.A.garageId]), { status: 403 });
    await assert.rejects(as(s.customer.id, (q) => q(`update public.assistance_requests set status = 'completed' where id = $1`, [r.id])));
    await assert.rejects(as(s.A.owner.id, (q) => q(`insert into public.assistance_offers (request_id, garage_id, round, distance_km, expires_at) values ($1, $2, 9, 1, now())`, [r.id, s.A.garageId])));
  });
});

describe('admin', () => {
  test('lists, details and stats need permissions', async () => {
    const s = await scene();
    const r = await newRequest(s.customer, s.centre);
    const list = await rpc(admin.id, 'admin_list_assistance_requests', ['open', null, null, r.reference.toLowerCase(), 50]);
    assert.equal(list.length, 1);
    assert.equal(list[0].garages_notified, 2);
    const d = await rpc(admin.id, 'admin_get_assistance_request', [r.id]);
    assert.equal(d.offers.length, 2);
    assert.ok(d.events.length >= 1);
    const garages = await rpc(admin.id, 'admin_list_garages', ['active', null, 500]);
    assert.ok(garages.some((g) => g.id === s.A.garageId && g.stats.offers === 1));
    const gd = await rpc(admin.id, 'admin_get_garage', [s.A.garageId]);
    assert.equal(gd.business.status, 'active');
    const stats = await rpc(admin.id, 'admin_assistance_stats', [null, null]);
    assert.ok(stats.total >= 1 && stats.garages_active >= 5);
    await rejectsWith(rpc(s.customer.id, 'admin_list_assistance_requests', [null, null, null, null, 10]), { status: 403 });
    const reviewer = await createStaff('compliance_reviewer');
    await rejectsWith(rpc(reviewer.id, 'admin_list_assistance_requests', [null, null, null, null, 10]), { status: 403 });
    assert.ok(Array.isArray(await rpc(reviewer.id, 'admin_list_garages', [null, null, 10])));
  });
});

describe('opening hours and offline until', () => {
  /** HH:MI in India time, minutes from now. */
  const istClock = (mins) => new Date(Date.now() + (330 + mins) * 60_000).toISOString().slice(11, 16);

  test('an online garage gets requests only during its opening hours', async () => {
    const centre = freshArea();
    const open = await verifiedGarage(north(centre, 1), { overrides: { opens_at: istClock(-60), closes_at: istClock(60) } });
    const closed = await verifiedGarage(north(centre, 2), { overrides: { opens_at: istClock(60), closes_at: istClock(120) } });
    const c = await createUser('rider');
    const r = await newRequest(c, centre);
    assert.equal(r.garages_notified, 1);
    assert.ok(await offerFor(r.id, open.garageId));
    assert.equal(await offerFor(r.id, closed.garageId), undefined);
  });

  test('offline until a time: no requests, then back online by the per-minute job', async () => {
    const centre = freshArea();
    const g = await verifiedGarage(north(centre, 1));
    await rejectsWith(rpc(g.owner.id, 'set_garage_offline_until', [g.garageId, new Date(Date.now() - 60_000).toISOString()]), { code: 'invalid_offline_until' });
    await rejectsWith(rpc(g.owner.id, 'set_garage_offline_until', [g.garageId, new Date(Date.now() + 31 * 86_400_000).toISOString()]), { code: 'invalid_offline_until' });
    const until = new Date(Date.now() + 2 * 3_600_000).toISOString();
    const away = await rpc(g.owner.id, 'set_garage_offline_until', [g.garageId, until]);
    assert.equal(away.is_online, false);
    assert.equal(new Date(away.offline_until).toISOString(), until);

    const c = await createUser('rider');
    const r = await newRequest(c, centre);
    assert.equal(r.garages_notified, 0);
    await rpc(c.id, 'cancel_assistance_request', [r.id, 'no_longer_needed', null]).catch(() => {});

    // Not yet due: stays offline.
    await rpc('service', 'run_assistance_jobs');
    assert.equal((await one(`select is_online from public.garages where id = $1`, [g.garageId])).is_online, false);
    // Time passes.
    await sql(`update public.garages set offline_until = now() - interval '1 second' where id = $1`, [g.garageId]);
    const res = await rpc('service', 'run_assistance_jobs');
    assert.ok(res.garages_resumed >= 1);
    const row = await one(`select is_online, offline_until from public.garages where id = $1`, [g.garageId]);
    assert.equal(row.is_online, true);
    assert.equal(row.offline_until, null);
    assert.ok(await one(`select 1 from public.notifications where recipient_id = $1 and type = 'assistance.back_online'`, [g.owner.id]));
  });

  test('turning online by hand ends offline until early; others cannot set it', async () => {
    const centre = freshArea();
    const g = await verifiedGarage(north(centre, 1));
    await rpc(g.owner.id, 'set_garage_offline_until', [g.garageId, new Date(Date.now() + 86_400_000).toISOString()]);
    const back = await rpc(g.owner.id, 'set_garage_online', [g.garageId, true]);
    assert.equal(back.is_online, true);
    assert.equal(back.offline_until, null);
    const stranger = await createUser('stranger');
    await rejectsWith(rpc(stranger.id, 'set_garage_offline_until', [g.garageId, new Date(Date.now() + 3_600_000).toISOString()]), { status: 403 });
  });
});
