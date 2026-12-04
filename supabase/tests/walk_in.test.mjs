import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { rpc, sql, one, rejectsWith, closePool, createUser, approvedStation, setFee, idemKey, insertBooking } from './lib/db.mjs';

after(async () => {
  await setFee(0);
  await closePool();
});
before(() => setFee(0));

/** Starts a walk-in charge, as the customer app does. */
const walkIn = (customer, stationId, minutes, { key = idemKey(), connector = null, type = 'time', value = null } = {}) =>
  rpc(customer.id, 'create_walk_in_hold', [stationId, minutes, key, connector, null, type, value]);

describe('walk-in charging', () => {
  test('starts now (no notice, off the slot grid) and is saved as a walk-in', async () => {
    const { stationId } = await approvedStation({ points: ['A'], policy: { min_advance_minutes: 30 } });
    const customer = await createUser('customer');
    const before = Date.now();
    const b = await walkIn(customer, stationId, 30, { type: 'units', value: 12.5 });
    assert.equal(b.status, 'confirmed');
    assert.equal(b.booking_kind, 'walk_in');
    const start = new Date(b.start_at).getTime();
    assert.ok(Math.abs(start - before) < 90 * 1000, 'starts about now');
    assert.equal(new Date(b.end_at).getTime() - start, 30 * 60000);
    const row = await one(`select booking_kind, charge_plan from public.bookings where id = $1`, [b.id]);
    assert.equal(row.booking_kind, 'walk_in');
    assert.deepEqual(row.charge_plan, { type: 'units', value: 12.5, minutes: 30, kwh: 12.5 });
  });

  test('a normal booking still needs the notice', async () => {
    const { stationId } = await approvedStation({ points: ['A'], policy: { min_advance_minutes: 30 } });
    const customer = await createUser('customer');
    const now = new Date(Math.ceil(Date.now() / 60000) * 60000);
    await rejectsWith(
      rpc(customer.id, 'create_station_booking_hold', [stationId, now.toISOString(), new Date(now.getTime() + 30 * 60000).toISOString(), idemKey(), null, null]),
      { code: 'too_soon' },
    );
  });

  test('a busy point is skipped; when every point is busy the station is full', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A', 'B'] });
    await sql(`update public.charging_points set operational_status = 'in_use' where id = $1`, [pointIds[0]]);
    const first = await walkIn(await createUser('customer'), stationId, 30);
    assert.equal(first.charging_point_id, pointIds[1]);
    await sql(`update public.charging_points set operational_status = 'in_use' where id = $1`, [pointIds[1]]);
    await rejectsWith(walkIn(await createUser('customer'), stationId, 30), { code: 'station_full' });
  });

  test('a booking that already covers now blocks the point', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A'] });
    await insertBooking({ customer: await createUser('customer'), stationId, pointId: pointIds[0], start: new Date(Date.now() - 10 * 60000), minutes: 30 });
    await rejectsWith(walkIn(await createUser('customer'), stationId, 30), { code: 'station_full' });
  });

  test('only a connector the station has', async () => {
    const { stationId, pointIds } = await approvedStation({ points: ['A', 'B'] });
    await sql(`insert into public.charging_connectors (charging_point_id, connector_number, connector_type) values ($1, 1, 'type2_ac')`, [pointIds[1]]);
    const b = await walkIn(await createUser('customer'), stationId, 30, { connector: 'type2_ac' });
    assert.equal(b.charging_point_id, pointIds[1]);
  });

  test('retry with the same key returns the same booking; bad input is refused', async () => {
    const { stationId } = await approvedStation({ points: ['A', 'B'] });
    const customer = await createUser('customer');
    const key = idemKey();
    const a = await walkIn(customer, stationId, 30, { key });
    const b = await walkIn(customer, stationId, 30, { key });
    assert.equal(a.id, b.id);
    await rejectsWith(walkIn(await createUser('customer'), stationId, 30, { type: 'litres' }), { code: 'invalid_charge_type' });
    await rejectsWith(walkIn(await createUser('customer'), stationId, 0), { code: 'invalid_duration' });
    await rejectsWith(walkIn(await createUser('customer'), stationId, 40), { code: 'invalid_duration' });
  });

  test('a guest cannot start one', async () => {
    const { stationId } = await approvedStation({ points: ['A'] });
    await rejectsWith(rpc('anon', 'create_walk_in_hold', [stationId, 30, idemKey(), null, null, 'time', null]), { sqlstate: '42501' });
  });

  test('with a fee it waits for payment like any booking', async () => {
    await setFee(1200);
    try {
      const { stationId } = await approvedStation({ points: ['A'] });
      const b = await walkIn(await createUser('customer'), stationId, 30);
      assert.equal(b.status, 'payment_pending');
      assert.equal(b.booking_fee_paise, 1200);
    } finally {
      await setFee(0);
    }
  });
});
