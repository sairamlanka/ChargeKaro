// Company owners (franchisor brands): sign-up, admin approval, linking
// franchises (request + accept, or admin link), read-only access, and the
// brand-wide report (bookings, revenue, units, per franchise / station).
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, approvedStation, setFee, idemKey, nextPhone } from './lib/db.mjs';

before(() => setFee(1200));
after(async () => {
  await setFee(0);
  await closePool();
});

const PRICE = 2000; // Rs 20 per kWh
const orderId = () => `order_${randomUUID().replaceAll('-', '').slice(0, 14)}`;
const payId = () => `pay_${randomUUID().replaceAll('-', '').slice(0, 14)}`;
const today = () => new Date(Date.now() + 5.5 * 3600000).toISOString().slice(0, 10);

let brandCounter = 0;
async function newCompany({ approve = true, admin } = {}) {
  const owner = await createUser('brand');
  const brand = `GoEV ${randomUUID().slice(0, 6)} ${brandCounter++}`;
  const c = await rpc(owner.id, 'create_company', [brand, `${brand} Pvt Ltd`, 'Ravi Kumar', nextPhone(), owner.email, null, 'https://goev.in', 'Hyderabad', 'Telangana']);
  admin ??= await createStaff('super_admin');
  if (approve) await rpc(admin.id, 'admin_set_company_status', [c.id, 'active', null]);
  return { owner, admin, company: c };
}

async function prepaidStation() {
  const st = await approvedStation({ points: ['A', 'B'] });
  await sql(`update public.charging_points set price_per_kwh_paise = $2 where station_id = $1`, [st.stationId, PRICE]);
  return st;
}

/** Paid prepaid walk-in of 25 kWh (Rs 500), charged [units] and completed. */
async function completedCharge(st, units) {
  const customer = await createUser('customer');
  const booking = await rpc(customer.id, 'create_walk_in_hold', [st.stationId, 60, idemKey(), null, null, 'units', 25, null]);
  const prepared = await rpc('service', 'prepare_payment_order', [booking.id, customer.id]);
  const order = orderId();
  await rpc('service', 'record_payment_order', [booking.id, order, prepared.amount_paise, 'INR', prepared.receipt]);
  if (prepared.transfer) await rpc('service', 'record_payment_order_transfer', [order]);
  await rpc('service', 'record_gateway_payment', [order, payId(), prepared.amount_paise, 'INR', 'captured', 'upi', 1000, 150, null, null, new Date().toISOString()]);
  for (const s of ['arrived', 'in_progress']) await sql(`update public.bookings set status = $2::public.booking_status where id = $1`, [booking.id, s]);
  await rpc(st.owner.id, 'complete_charging_with_units', [booking.id, units, idemKey(), null]);
  // Refund any unused units, as process-refunds does.
  const claimed = await as('service', (q) => q(`select * from public.claim_refunds(100)`));
  for (const r of claimed) {
    if (r.reverse_paise > 0 && !r.gateway_reversal_id) await rpc('service', 'record_refund_reversal', [r.refund_id, `rvrsl_${randomUUID().slice(0, 12)}`]);
    await rpc('service', 'record_refund_result', [r.refund_id, `rfnd_${randomUUID().slice(0, 12)}`, r.gateway_payment_id, r.amount_paise, 'processed', null, new Date().toISOString()]);
  }
  return { customer, booking };
}

async function linkByRequest(c, st) {
  await rpc(c.owner.id, 'request_franchise_link', [c.company.id, st.owner.email, 'Welcome to GoEV']);
  const links = await rpc(st.owner.id, 'my_company_links');
  const req = links.requests.find((r) => r.company_id === c.company.id);
  assert.ok(req, 'franchise owner sees the request');
  return rpc(st.owner.id, 'respond_franchise_link', [req.id, true]);
}

describe('company sign-up and approval', () => {
  test('a new login creates a company; it waits for approval and admins are told', async () => {
    const admin = await createStaff('super_admin');
    const { owner, company } = await newCompany({ approve: false, admin });
    assert.equal(company.status, 'pending_verification');
    assert.equal((await rpc(owner.id, 'my_company')).id, company.id);
    const n = await one(`select count(*)::int n from public.notifications where recipient_id = $1 and type = 'company.submitted'`, [admin.id]);
    assert.equal(n.n, 1);
    // The business app accepts the login, and owners must use an authenticator.
    assert.equal(await rpc(owner.id, 'my_app_access', ['business']), true);
    assert.equal(await rpc(owner.id, 'my_app_access', ['retail']), false);
    const sec = await rpc(owner.id, 'my_security_requirements');
    assert.equal(sec.is_business_owner, true);
    assert.equal(sec.is_company_owner, true);
  });

  test('one company per login, brand names unique', async () => {
    const { owner, company } = await newCompany({ approve: false });
    await rejectsWith(rpc(owner.id, 'create_company', ['Other', 'Other Pvt Ltd', 'Ravi', nextPhone(), owner.email]), { code: 'company_exists' });
    const other = await createUser('brand');
    await rejectsWith(rpc(other.id, 'create_company', [company.brand_name.toUpperCase(), 'X Pvt Ltd', 'Ravi', nextPhone(), other.email]), { code: 'brand_taken' });
  });

  test('cannot send franchise requests before approval; approval notifies the owner', async () => {
    const { owner, admin, company } = await newCompany({ approve: false });
    await rejectsWith(rpc(owner.id, 'request_franchise_link', [company.id, 'x@test.local', null]), { code: 'company_not_active' });
    const res = await rpc(admin.id, 'admin_set_company_status', [company.id, 'active', null]);
    assert.equal(res.status, 'active');
    const n = await one(`select title from public.notifications where recipient_id = $1 and type = 'company.status'`, [owner.id]);
    assert.match(n.title, /approved/);
  });

  test('only admins with businesses.manage approve; suspending needs a reason', async () => {
    const { owner, company } = await newCompany({ approve: false });
    await rejectsWith(rpc(owner.id, 'admin_set_company_status', [company.id, 'active', null]), { code: 'forbidden' });
    const reviewer = await createStaff('compliance_reviewer');
    await rejectsWith(rpc(reviewer.id, 'admin_set_company_status', [company.id, 'active', null]), { code: 'forbidden' });
    const admin = await createStaff('super_admin');
    await rejectsWith(rpc(admin.id, 'admin_set_company_status', [company.id, 'suspended', '']), { code: 'reason_required' });
    const list = await rpc(admin.id, 'admin_list_companies', ['pending_verification']);
    assert.ok(list.some((c) => c.id === company.id));
  });

  test('brand and GSTIN are fixed after approval; contact details are not', async () => {
    const { owner, company } = await newCompany();
    const args = (brand) => [company.id, brand, company.legal_name, 'Ravi K', company.contact_phone, 'ops@goev.in', null, null, 'Vijayawada', 'Andhra Pradesh'];
    await rejectsWith(rpc(owner.id, 'update_company', args('NewBrand')), { code: 'company_identity_locked' });
    const updated = await rpc(owner.id, 'update_company', args(company.brand_name));
    assert.equal(updated.contact_email, 'ops@goev.in');
    assert.equal(updated.city, 'Vijayawada');
  });

  test('clients cannot read company tables or set a business company_id directly', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    await rejectsWith(as(c.owner.id, (q) => q(`select * from public.companies`)), { sqlstate: '42501' });
    await rejectsWith(as(st.owner.id, (q) => q(`update public.businesses set company_id = $1 where id = $2`, [c.company.id, st.businessId])), {});
  });
});

describe('linking franchises', () => {
  test('request -> franchise owner accepts -> linked; the owner sees the brand', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    const res = await linkByRequest(c, st);
    assert.equal(res.status, 'accepted');
    const b = await one(`select company_id from public.businesses where id = $1`, [st.businessId]);
    assert.equal(b.company_id, c.company.id);
    const access = await rpc(st.owner.id, 'my_business_access');
    assert.equal(access[0].company_name, c.company.brand_name);
    const franchises = await rpc(c.owner.id, 'list_company_franchises', [c.company.id]);
    assert.deepEqual(franchises.map((f) => f.business_id), [st.businessId]);
    assert.equal(franchises[0].stations.length, 1);
    const n = await one(`select count(*)::int n from public.notifications where recipient_id = $1 and type = 'company.link_accepted'`, [c.owner.id]);
    assert.equal(n.n, 1);
  });

  test('unknown email answers the same and creates nothing', async () => {
    const c = await newCompany();
    const res = await rpc(c.owner.id, 'request_franchise_link', [c.company.id, 'nobody@test.local', null]);
    assert.equal(res.sent, true);
    assert.deepEqual(await rpc(c.owner.id, 'list_company_link_requests', [c.company.id]), []);
  });

  test('declined: nothing shared; the business name stays hidden from the company', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    await rpc(c.owner.id, 'request_franchise_link', [c.company.id, st.owner.email, null]);
    const reqs = await rpc(c.owner.id, 'list_company_link_requests', [c.company.id]);
    assert.equal(reqs[0].status, 'pending');
    assert.equal(reqs[0].business_name, null);
    const req = (await rpc(st.owner.id, 'my_company_links')).requests[0];
    await rpc(st.owner.id, 'respond_franchise_link', [req.id, false]);
    assert.equal((await one(`select company_id from public.businesses where id = $1`, [st.businessId])).company_id, null);
    const r = await rpc(c.owner.id, 'get_company_report', [c.company.id, today(), today(), null, null]);
    assert.equal(r.totals.franchises, 0);
    assert.deepEqual(r.by_station, []);
  });

  test('only the franchise owner can answer; staff and other users cannot', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    await rpc(c.owner.id, 'request_franchise_link', [c.company.id, st.owner.email, null]);
    const req = (await rpc(st.owner.id, 'my_company_links')).requests[0];
    const stranger = await createUser('stranger');
    await rejectsWith(rpc(stranger.id, 'respond_franchise_link', [req.id, true]), { code: 'forbidden' });
    await rejectsWith(rpc(c.owner.id, 'respond_franchise_link', [req.id, true]), { code: 'forbidden' });
  });

  test('a business belongs to one company: accepting closes other requests; a second link is refused', async () => {
    const a = await newCompany();
    const b = await newCompany({ admin: a.admin });
    const st = await approvedStation();
    await rpc(a.owner.id, 'request_franchise_link', [a.company.id, st.owner.email, null]);
    await rpc(b.owner.id, 'request_franchise_link', [b.company.id, st.owner.email, null]);
    const reqs = (await rpc(st.owner.id, 'my_company_links')).requests;
    assert.equal(reqs.length, 2);
    await rpc(st.owner.id, 'respond_franchise_link', [reqs.find((r) => r.company_id === a.company.id).id, true]);
    const left = await rpc(b.owner.id, 'list_company_link_requests', [b.company.id]);
    assert.equal(left[0].status, 'cancelled');
    await rejectsWith(rpc(a.admin.id, 'admin_link_business', [b.company.id, st.businessId, null]), { code: 'already_linked' });
  });

  test('cancel a pending request', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    await rpc(c.owner.id, 'request_franchise_link', [c.company.id, st.owner.email, null]);
    const [r] = await rpc(c.owner.id, 'list_company_link_requests', [c.company.id]);
    await rpc(c.owner.id, 'cancel_franchise_link_request', [r.id]);
    assert.deepEqual((await rpc(st.owner.id, 'my_company_links')).requests, []);
  });

  test('admin links directly and the company can remove the franchise', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    const found = await rpc(c.admin.id, 'admin_linkable_businesses', [st.owner.email]);
    assert.deepEqual(found.map((b) => b.business_id), [st.businessId]);
    await rpc(c.admin.id, 'admin_link_business', [c.company.id, st.businessId, 'Signed franchise agreement']);
    const detail = await rpc(c.admin.id, 'admin_get_company', [c.company.id]);
    assert.equal(detail.franchise_count, 1);
    assert.equal(detail.franchises[0].business_id, st.businessId);
    await rpc(c.owner.id, 'remove_franchise', [c.company.id, st.businessId, 'Agreement ended']);
    assert.equal((await one(`select company_id from public.businesses where id = $1`, [st.businessId])).company_id, null);
    const n = await one(`select count(*)::int n from public.notifications where recipient_id = $1 and type in ('company.linked', 'company.link_removed')`, [st.owner.id]);
    assert.equal(n.n, 2);
  });

  test('deactivating a company releases its franchises', async () => {
    const c = await newCompany();
    const st = await approvedStation();
    await linkByRequest(c, st);
    await rpc(c.admin.id, 'admin_set_company_status', [c.company.id, 'deactivated', 'Brand closed']);
    assert.equal((await one(`select company_id from public.businesses where id = $1`, [st.businessId])).company_id, null);
  });
});

describe('company report', () => {
  test('totals, per franchise and per station: revenue after refunds and delivered units', async () => {
    const c = await newCompany();
    const s1 = await prepaidStation();
    const s2 = await prepaidStation();
    const outside = await prepaidStation();
    await linkByRequest(c, s1);
    await linkByRequest(c, s2);
    await completedCharge(s1, 25); // Rs 500, 25 kWh
    await completedCharge(s1, 15); // Rs 300 after Rs 200 refund, 15 kWh
    await completedCharge(s2, 10); // Rs 200, 10 kWh
    await completedCharge(outside, 25); // not in the company

    const r = await rpc(c.owner.id, 'get_company_report', [c.company.id, today(), today(), null, null]);
    assert.equal(r.totals.bookings, 3);
    assert.equal(r.totals.completed, 3);
    assert.equal(r.totals.customers, 3);
    assert.equal(r.totals.revenue_paise, 100000);
    assert.equal(r.totals.kwh, 50);
    assert.equal(r.totals.franchises, 2);
    assert.equal(r.totals.active_stations, 2);
    assert.deepEqual(r.by_franchise.map((f) => [f.business_id, f.bookings, f.revenue_paise, f.kwh]), [
      [s1.businessId, 2, 80000, 40],
      [s2.businessId, 1, 20000, 10],
    ]);
    assert.equal(r.by_station.length, 2);
    assert.deepEqual(r.daily.map((d) => [d.bookings, d.revenue_paise, d.kwh]), [[3, 100000, 50]]);

    const one1 = await rpc(c.owner.id, 'get_company_report', [c.company.id, today(), today(), s2.businessId, null]);
    assert.equal(one1.totals.revenue_paise, 20000);
    assert.equal(one1.by_franchise.length, 1);

    // Platform admins see the same report; other users cannot.
    const asAdmin = await rpc(c.admin.id, 'get_company_report', [c.company.id, today(), today(), null, null]);
    assert.equal(asAdmin.totals.revenue_paise, 100000);
    await rejectsWith(rpc(s1.owner.id, 'get_company_report', [c.company.id, today(), today(), null, null]), { code: 'forbidden' });
    await rejectsWith(rpc(c.owner.id, 'get_company_report', [c.company.id, '2026-01-01', '2027-12-31', null, null]), { code: 'invalid_range' });
  });

  test('read-only: the company owner cannot touch franchise stations or bookings', async () => {
    const c = await newCompany();
    const st = await prepaidStation();
    await linkByRequest(c, st);
    const { booking } = await completedCharge(st, 25);
    const stations = await as(c.owner.id, (q) => q(`select id from public.stations where id = $1`, [st.stationId]));
    // Public station rows are visible to anyone signed in (customer search); edits are not allowed.
    await as(c.owner.id, (q) => q(`update public.stations set name = 'Hacked' where id = $1`, [st.stationId])).catch(() => {});
    assert.notEqual((await one(`select name from public.stations where id = $1`, [st.stationId])).name, 'Hacked');
    const rows = await as(c.owner.id, (q) => q(`select id from public.bookings where id = $1`, [booking.id]));
    assert.deepEqual(rows, []);
    assert.ok(Array.isArray(stations));
  });
});
