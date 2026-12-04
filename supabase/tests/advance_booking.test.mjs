import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { rpc, sql, rejectsWith, closePool, createUser, approvedStation, setFee, idemKey, ist } from './lib/db.mjs';

after(async () => {
  await setFee(0);
  await closePool();
});
before(() => setFee(0));

const book = (customer, stationId, start, minutes, connector = null) =>
  rpc(customer.id, 'create_station_booking_hold', [
    stationId, start.toISOString(), new Date(start.getTime() + minutes * 60000).toISOString(), idemKey(), connector, null,
  ]);
const walkIn = (customer, stationId, minutes, connector = null) =>
  rpc(customer.id, 'create_walk_in_hold', [stationId, minutes, idemKey(), connector, null, 'time', null]);
/** Gives the point a connector, open for advance booking or not. */
const connector = (pointId, open, type = 'ccs2', n = 1) =>
  sql(`insert into public.charging_connectors (charging_point_id, connector_number, connector_type, advance_booking) values ($1, $2, $3, $4)`,
    [pointId, n, type, open]);

describe('advance booking per connector', () => {
  test('a connector the owner has not opened takes walk-ins only', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A'] });
    await connector(pointIds[0], false);
    await rejectsWith(book(await createUser('customer'), stationId, ist(1, 10), 30), { code: 'station_full' });
    const w = await walkIn(await createUser('customer'), stationId, 30);
    assert.equal(w.charging_point_id, pointIds[0]);
  });

  test('only points with an open connector are booked ahead', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A', 'B'] });
    await connector(pointIds[0], false);
    await connector(pointIds[1], true);
    const b = await book(await createUser('customer'), stationId, ist(1, 11), 30);
    assert.equal(b.charging_point_id, pointIds[1]);
    // B is now taken at that time and A is walk-in only.
    await rejectsWith(book(await createUser('customer'), stationId, ist(1, 11), 30), { code: 'station_full' });
  });

  test('per connector type on the same charger', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A'] });
    await connector(pointIds[0], true, 'ccs2', 1);
    await connector(pointIds[0], false, 'type2_ac', 2);
    await rejectsWith(book(await createUser('customer'), stationId, ist(1, 12), 30, 'type2_ac'), { code: 'station_full' });
    const ok = await book(await createUser('customer'), stationId, ist(1, 12), 30, 'ccs2');
    assert.equal(ok.charging_point_id, pointIds[0]);
  });

  test('the station page and slots say which connectors take advance booking', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A'] });
    await connector(pointIds[0], false);
    const grid = await rpc('anon', 'get_station_slots', [stationId, ist(1, 0).toISOString().slice(0, 10)]);
    assert.equal(grid.points[0].connectors[0].advance_booking, false);
  });

  test('connectors saved from the Business app start walk-in only unless opened', async () => {
    const { owner, pointIds } = await approvedStation({ points: ['A'] });
    await rpc(owner.id, 'set_charging_point_connectors', [pointIds[0], JSON.stringify([{ connector_type: 'ccs2' }, { connector_type: 'type2_ac', advance_booking: true }])]);
    const rows = await sql(`select connector_type::text t, advance_booking a from public.charging_connectors where charging_point_id = $1 order by connector_number`, [pointIds[0]]);
    assert.deepEqual(rows.map((r) => [r.t, r.a]), [['ccs2', false], ['type2_ac', true]]);
  });
});
