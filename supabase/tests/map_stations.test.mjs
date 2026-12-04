// Map tab (20261117000100_map_stations.sql): every onboarded station as a
// pin, public fields only, callable by guests.
import { test, describe, after } from 'node:test';
import assert from 'node:assert/strict';
import { rpc, sql, closePool, approvedStation } from './lib/db.mjs';

after(closePool);

describe('map_stations', () => {
  test('guests get active stations with public fields only', async () => {
    const s = await approvedStation();
    const list = await rpc('anon', 'map_stations');
    const pin = list.find((x) => x.id === s.stationId);
    assert.ok(pin, 'the approved station is on the map');
    assert.deepEqual(Object.keys(pin).sort(), ['address_line1', 'city', 'id', 'is_demo', 'latitude', 'longitude', 'name', 'status']);
  });

  test('temporarily closed stays (shown as closed); suspended business and other statuses are left out', async () => {
    const closed = await approvedStation();
    await sql(`update public.stations set status = 'temporarily_closed' where id = $1`, [closed.stationId]);
    const gone = await approvedStation();
    await sql(`update public.businesses set status = 'suspended' where id = $1`, [gone.businessId]);
    const list = await rpc('anon', 'map_stations');
    assert.equal(list.find((x) => x.id === closed.stationId)?.status, 'temporarily_closed');
    assert.equal(list.find((x) => x.id === gone.stationId), undefined);
  });
});
