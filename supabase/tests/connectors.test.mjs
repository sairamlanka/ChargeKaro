import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import {
  rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, createBusiness, createStation, addPoint,
  approvedStation,
} from './lib/db.mjs';

after(closePool);

const name = () => `Plug ${randomUUID().slice(0, 6)}`;
const photo = (businessId, stationId) => `${businessId}/${stationId}/${randomUUID()}.jpg`;
const setConnector = (owner, pointId, type) =>
  rpc(owner.id, 'set_charging_point_connectors', [pointId, JSON.stringify([{ connector_type: type, max_power_kw: 60 }])]);
const point = (id) => one(`select booking_enabled from public.charging_points where id = $1`, [id]);
const connectorOf = (id) => one(`select connector_type::text t from public.charging_connectors where charging_point_id = $1`, [id]);

describe('connector list', () => {
  test('is readable without sign-in, in display order, without "other"', async () => {
    const list = await rpc('anon', 'list_connector_types', [false]);
    assert.equal(list[0].code, 'ccs2');
    assert.ok(list.length >= 9);
    assert.ok(!list.some((c) => c.code === 'other'));
    assert.ok(list.every((c) => typeof c.in_use === 'boolean'));
  });

  test('in_use is true only for connectors at live stations', async () => {
    const { owner, pointIds } = await approvedStation();
    await setConnector(owner, pointIds[0], 'gb_t');
    const list = await rpc('anon', 'list_connector_types', [false]);
    assert.equal(list.find((c) => c.code === 'gb_t').in_use, true);
  });

  test('clients cannot write the list directly', async () => {
    const user = await createUser('owner');
    await assert.rejects(as(user.id, (q) => q(`insert into public.connector_catalog (code, label, current_type) values ('xx', 'XX', 'dc')`)));
  });
});

describe('existing owner requests a new connector', () => {
  let s;
  let admin;
  before(async () => {
    s = await approvedStation({ points: ['P1', 'P2'] });
    admin = s.admin;
  });

  test('a name already in the list is not requested', async () => {
    const r = await rpc(s.owner.id, 'request_connector', [s.pointIds[1], ' ccs2 ', 'dc', 60, null, photo(s.businessId, s.stationId)]);
    assert.deepEqual(r, { status: 'exists', code: 'ccs2' });
  });

  test('photo is required and customers cannot request', async () => {
    await rejectsWith(rpc(s.owner.id, 'request_connector', [s.pointIds[0], name(), 'dc', 60, null, null]),
      { code: 'connector_photo_required' });
    const customer = await createUser('customer');
    await rejectsWith(rpc(customer.id, 'request_connector', [s.pointIds[0], name(), 'dc', 60, null, 'a/b/c.jpg']),
      { code: 'forbidden' });
  });

  test('request blocks bookings, approval adds the connector and turns bookings back on', async () => {
    const label = name();
    const pointId = s.pointIds[0];
    await setConnector(s.owner, pointId, 'other');
    const r = await rpc(s.owner.id, 'request_connector', [pointId, label, 'dc', 150, 'Tesla Model Y', photo(s.businessId, s.stationId)]);
    assert.equal(r.status, 'pending');
    assert.equal((await point(pointId)).booking_enabled, false);
    await rejectsWith(as(s.owner.id, (q) => q(`update public.charging_points set booking_enabled = true where id = $1`, [pointId])),
      { code: 'connector_not_approved' });

    const pending = await rpc(admin.id, 'list_connector_requests', ['pending', null]);
    const mine = pending.find((x) => x.id === r.request_id);
    assert.equal(mine.station_name.length > 0, true);
    assert.equal(mine.new_owner, false);
    assert.equal(mine.point_code, 'P1');
    const staffNote = await one(`select count(*)::int n from public.notifications where type = 'connector.requested' and data->>'connector_request_id' = $1`, [r.request_id]);
    assert.ok(staffNote.n >= 1);

    const d = await rpc(admin.id, 'decide_connector_request', [r.request_id, true, null, null, null, 'Tesla cars']);
    assert.equal(d.status, 'approved');
    const code = d.code;
    assert.match(code, /^plug_/);
    // The new enum value is usable after the approval committed.
    assert.equal(await rpc(admin.id, 'apply_connector_requests', []), 1);
    assert.equal((await connectorOf(pointId)).t, code);
    assert.equal((await point(pointId)).booking_enabled, true);
    const listed = (await rpc('anon', 'list_connector_types', [false])).find((c) => c.code === code);
    assert.equal(listed.label, label);
    assert.equal(listed.hint, 'Tesla cars');
    assert.equal(listed.in_use, true);
    const note = await one(`select title from public.notifications where recipient_id = $1 and type = 'connector.approved' order by created_at desc limit 1`, [s.owner.id]);
    assert.equal(note.title, 'Connector approved');
    // Applying again does nothing; deciding again is refused.
    assert.equal(await rpc(admin.id, 'apply_connector_requests', []), 0);
    await rejectsWith(rpc(admin.id, 'decide_connector_request', [r.request_id, false, 'x']), { code: 'connector_request_decided' });
  });

  test('reject needs a reason; the point stays blocked until another connector is chosen', async () => {
    const pointId = s.pointIds[1];
    await setConnector(s.owner, pointId, 'other');
    const r = await rpc(s.owner.id, 'request_connector', [pointId, name(), 'dc', 30, null, photo(s.businessId, s.stationId)]);
    await rejectsWith(rpc(admin.id, 'decide_connector_request', [r.request_id, false, ' ']), { code: 'reason_required' });
    await rpc(admin.id, 'decide_connector_request', [r.request_id, false, 'Same as CCS2, please choose CCS2.']);
    const row = (await rpc(s.owner.id, 'list_connector_requests', [null, s.stationId])).find((x) => x.id === r.request_id);
    assert.equal(row.status, 'rejected');
    assert.equal(row.decision_note, 'Same as CCS2, please choose CCS2.');
    await rejectsWith(as(s.owner.id, (q) => q(`update public.charging_points set booking_enabled = true where id = $1`, [pointId])),
      { code: 'connector_not_approved' });
    await setConnector(s.owner, pointId, 'ccs2');
    await as(s.owner.id, (q) => q(`update public.charging_points set booking_enabled = true where id = $1`, [pointId]));
    assert.equal((await point(pointId)).booking_enabled, true);
  });

  test('approving onto a connector already in the list', async () => {
    const pointId = s.pointIds[1];
    await setConnector(s.owner, pointId, 'other');
    const r = await rpc(s.owner.id, 'request_connector', [pointId, name(), 'dc', 30, null, photo(s.businessId, s.stationId)]);
    const d = await rpc(admin.id, 'decide_connector_request', [r.request_id, true, 'It is CCS2', null, 'ccs2']);
    assert.equal(d.code, 'ccs2');
    await rpc(admin.id, 'apply_connector_requests', []);
    assert.equal((await connectorOf(pointId)).t, 'ccs2');
  });

  test('an owner who picks another connector meanwhile keeps their booking setting', async () => {
    const pointId = s.pointIds[1];
    await setConnector(s.owner, pointId, 'other');
    const r = await rpc(s.owner.id, 'request_connector', [pointId, name(), 'dc', 30, null, photo(s.businessId, s.stationId)]);
    await setConnector(s.owner, pointId, 'ccs2');
    await rpc(admin.id, 'decide_connector_request', [r.request_id, true]);
    await rpc(admin.id, 'apply_connector_requests', []);
    assert.equal((await connectorOf(pointId)).t, 'ccs2');
    assert.equal((await point(pointId)).booking_enabled, false);
  });

  test('application reviewers cannot decide requests of live stations', async () => {
    const reviewer = await createStaff('compliance_reviewer');
    const pointId = s.pointIds[1];
    await setConnector(s.owner, pointId, 'other');
    const r = await rpc(s.owner.id, 'request_connector', [pointId, name(), 'ac', 7, null, photo(s.businessId, s.stationId)]);
    await rejectsWith(rpc(reviewer.id, 'decide_connector_request', [r.request_id, true]), { code: 'forbidden' });
  });
});

describe('new owner: decided with the station application', () => {
  test('a reviewer sees and approves the connector of a draft station', async () => {
    const owner = await createUser('owner');
    const reviewer = await createStaff('compliance_reviewer');
    const businessId = await createBusiness(owner);
    const stationId = await createStation(owner, businessId);
    const pointId = await addPoint(owner, stationId, 'A3');
    await setConnector(owner, pointId, 'other');
    const label = name();
    const r = await rpc(owner.id, 'request_connector', [pointId, label, 'dc', 150, null, photo(businessId, stationId)]);
    const rows = await rpc(reviewer.id, 'list_connector_requests', [null, stationId]);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].new_owner, true);
    await rejectsWith(rpc(reviewer.id, 'list_connector_requests', [null, null]), { code: 'forbidden' });
    await rpc(reviewer.id, 'decide_connector_request', [r.request_id, true]);
    await rpc(reviewer.id, 'apply_connector_requests', []);
    const t = await connectorOf(pointId);
    assert.notEqual(t.t, 'other');
  });
});

describe('editing the list', () => {
  test('staff rename and switch off a connector; switched-off ones are not offered', async () => {
    const admin = await createStaff('admin');
    const owner = await createUser('owner');
    await rejectsWith(rpc(owner.id, 'update_connector_type', ['type1_ac', 'Type 1']), { code: 'forbidden' });
    await rpc(admin.id, 'update_connector_type', ['type1_ac', 'Type 1 AC (J1772)', 'Older imported cars', false, null]);
    assert.ok(!(await rpc('anon', 'list_connector_types', [false])).some((c) => c.code === 'type1_ac'));
    const all = await rpc(admin.id, 'list_connector_types', [true]);
    assert.equal(all.find((c) => c.code === 'type1_ac').label, 'Type 1 AC (J1772)');
    await rejectsWith(rpc(admin.id, 'update_connector_type', ['type1_ac', 'CCS2']), { code: 'connector_name_taken' });
    await rpc(admin.id, 'update_connector_type', ['type1_ac', 'Type 1 AC', 'Older imported cars', true, null]);
  });
});
