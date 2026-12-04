// Each app signs in only its own kind of account (20261117000200_app_access.sql).
import { test, describe, after } from 'node:test';
import assert from 'node:assert/strict';
import { rpc, sql, rejectsWith, closePool, createUser, createStaff, createBusiness } from './lib/db.mjs';

after(closePool);

async function access(user) {
  return {
    retail: await rpc(user.id, 'my_app_access', ['retail']),
    business: await rpc(user.id, 'my_app_access', ['business']),
    admin: await rpc(user.id, 'my_app_access', ['admin']),
  };
}

describe('app access', () => {
  test('a customer uses only the customer app (and may start a business)', async () => {
    const u = await createUser('customer');
    assert.equal(await rpc('service', 'account_kind_of', [u.id]), 'customer');
    assert.deepEqual(await access(u), { retail: true, business: true, admin: false });
  });

  test('platform staff use only the admin app', async () => {
    const s = await createStaff('super_admin');
    assert.equal(await rpc('service', 'account_kind_of', [s.id]), 'platform');
    assert.deepEqual(await access(s), { retail: false, business: false, admin: true });
    // A deactivated staff login is back to a plain account.
    await sql(`update public.platform_staff set is_active = false where user_id = $1`, [s.id]);
    assert.deepEqual(await access(s), { retail: true, business: true, admin: false });
  });

  test('business members use only the business app', async () => {
    const owner = await createUser('owner');
    await createBusiness(owner);
    assert.equal(await rpc('service', 'account_kind_of', [owner.id]), 'business');
    assert.deepEqual(await access(owner), { retail: false, business: true, admin: false });
  });

  test('guests and other callers learn nothing; bad app names are refused', async () => {
    await rejectsWith(rpc('anon', 'my_app_access', ['retail']), { sqlstate: '42501' });
    const u = await createUser('customer');
    await rejectsWith(rpc(u.id, 'account_kind_of', [u.id]), { sqlstate: '42501' });
    await rejectsWith(rpc(u.id, 'my_app_access', ['shop']), { status: 422, code: 'invalid_app' });
  });
});
