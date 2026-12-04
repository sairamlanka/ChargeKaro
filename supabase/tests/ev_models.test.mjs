import { test, describe, after } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { rpc, one, as, rejectsWith, closePool, createUser, createStaff } from './lib/db.mjs';

after(closePool);

const save = (who, { id = null, brand = 'Test', model = `Car ${randomUUID().slice(0, 6)}`, variant = null, kwh = 40,
  ac = 7.2, dc = 60, dcAvg = 40, connector = 'ccs2', active = true } = {}) =>
  rpc(who, 'save_ev_model', [id, brand, model, variant, kwh, ac, dc, dcAvg, connector, active, null]);

describe('car list', () => {
  test('is readable without sign-in, with popular Indian cars and their speeds', async () => {
    const list = await rpc('anon', 'list_ev_models', [false]);
    assert.ok(list.length >= 30);
    const nexon = list.find((m) => m.model === 'Nexon.ev' && m.variant === '45 kWh');
    assert.equal(nexon.battery_kwh, 45);
    assert.equal(nexon.ac_kw, 7.2);
    assert.equal(nexon.dc_kw, 60);
    assert.equal(nexon.connector, 'ccs2');
    const comet = list.find((m) => m.model === 'Comet EV');
    assert.equal(comet.dc_kw, null, 'Comet charges on AC only');
    assert.ok(list.every((m) => m.is_active));
  });

  test('customers and owners cannot change it', async () => {
    const user = await createUser('customer');
    await rejectsWith(save(user.id), { status: 403 });
    await assert.rejects(as(user.id, (q) => q(`insert into public.ev_models (brand, model, battery_kwh, ac_kw) values ('X', 'Y', 10, 3)`)));
    await assert.rejects(rpc('anon', 'save_ev_model', [null, 'A', 'B', null, 10, 3, null, null, 'ccs2', true, null]));
  });
});

describe('staff edit the car list', () => {
  test('admin adds, edits and switches off a car', async () => {
    const admin = await createStaff('admin');
    const model = `VF ${randomUUID().slice(0, 6)}`;
    const id = await save(admin.id, { brand: 'VinFast', model, kwh: 59.6, ac: 7.4, dc: 80, dcAvg: 55 });
    let list = await rpc('anon', 'list_ev_models', [false]);
    assert.equal(list.find((m) => m.id === id).battery_kwh, 59.6);

    await save(admin.id, { id, brand: 'VinFast', model, variant: 'Plus', kwh: 59.6, ac: 11, dc: 80, dcAvg: 55, active: false });
    list = await rpc('anon', 'list_ev_models', [false]);
    assert.ok(!list.some((m) => m.id === id), 'switched-off cars are hidden from customers');
    const all = await rpc(admin.id, 'list_ev_models', [true]);
    const row = all.find((m) => m.id === id);
    assert.equal(row.ac_kw, 11);
    assert.equal(row.variant, 'Plus');
    assert.equal(row.is_active, false);
    const audit = await one(`select count(*)::int n from public.audit_logs where entity_id = $1`, [id]);
    assert.equal(audit.n, 2);
  });

  test('checks values and duplicates', async () => {
    const admin = await createStaff('admin');
    await rejectsWith(save(admin.id, { kwh: 1 }), { code: 'ev_model_battery_invalid' });
    await rejectsWith(save(admin.id, { ac: 0 }), { code: 'ev_model_ac_invalid' });
    await rejectsWith(save(admin.id, { dc: 30, dcAvg: 40 }), { code: 'ev_model_dc_invalid' });
    await rejectsWith(save(admin.id, { dc: null, dcAvg: 20 }), { code: 'ev_model_dc_invalid' });
    await rejectsWith(save(admin.id, { connector: 'nope' }), { code: 'ev_model_connector_invalid' });
    await rejectsWith(save(admin.id, { brand: 'tata', model: 'nexon.ev', variant: '45 KWH' }), { code: 'ev_model_exists' });
  });

  test('staff without the permission cannot edit', async () => {
    const support = await createStaff('compliance_reviewer');
    await rejectsWith(save(support.id), { status: 403 });
  });
});
