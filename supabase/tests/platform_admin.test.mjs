// Platform admin role and the admin Users area.
// See 20261107000100_platform_admin_role.sql and 20261107000200_platform_admin_users.sql.
import { test, describe, after, before } from 'node:test';
import assert from 'node:assert/strict';
import { as, rpc, sql, one, rejectsWith, closePool, createUser, createStaff, createBusiness, approvedStation, insertBooking, slotStart } from './lib/db.mjs';

after(closePool);

const perms = async (who) => (await rpc(who.id, 'my_platform_access')).permissions;

let pa, sa, admin, customer, owner, businessId, staffMember;
before(async () => {
  pa = await createStaff('platform_admin');
  sa = await createStaff('super_admin');
  admin = await createStaff('admin');
  customer = await createUser('customer');
  owner = await createUser('owner');
  businessId = await createBusiness(owner, 'Users Test Charging');
  staffMember = await createUser('stationstaff');
  await sql(`insert into public.business_members (business_id, user_id, role) values ($1, $2, 'station_staff')`, [businessId, staffMember.id]);
});

describe('permissions by role', () => {
  test('platform admin holds every permission including user writes and export', async () => {
    const p = await perms(pa);
    for (const code of ['users.read', 'users.manage', 'users.export', 'admins.manage', 'finance.read']) assert.ok(p.includes(code), code);
    const all = await sql(`select code from public.platform_permissions`);
    assert.equal(p.length, all.length);
  });

  test('super admin reads users but cannot write or export by default', async () => {
    const p = await perms(sa);
    assert.ok(p.includes('users.read'));
    assert.ok(p.includes('admins.manage'));
    assert.ok(!p.includes('users.manage'));
    assert.ok(!p.includes('users.export'));
  });

  test('admin has no user permissions by default', async () => {
    const p = await perms(admin);
    assert.ok(!p.includes('users.read'));
    assert.ok(!p.includes('users.export'));
  });
});

describe('granting', () => {
  test('only a platform admin can grant platform_admin_only permissions or change a super admin', async () => {
    await rejectsWith(rpc(sa.id, 'set_platform_permission_override', [admin.id, 'users.export', true]), { status: 403 });
    const otherSa = await createStaff('super_admin');
    await rejectsWith(rpc(sa.id, 'set_platform_permission_override', [otherSa.id, 'finance.read', false]), { status: 403 });
    // A super admin still manages ordinary overrides for admins.
    await rpc(sa.id, 'set_platform_permission_override', [admin.id, 'finance.read', true]);
    assert.ok((await perms(admin)).includes('finance.read'));
  });

  test('a platform admin grants export to one specific super admin', async () => {
    const other = await createStaff('super_admin');
    await rpc(pa.id, 'set_platform_permission_override', [other.id, 'users.export', true]);
    assert.ok((await perms(other)).includes('users.export'));
    assert.ok(!(await perms(sa)).includes('users.export'));
    const rows = await rpc(other.id, 'admin_export_users', ['retail', null]);
    assert.ok(Array.isArray(rows));
    // And can take it back, or deny something a super admin normally has.
    await rpc(pa.id, 'set_platform_permission_override', [other.id, 'users.export', null]);
    assert.ok(!(await perms(other)).includes('users.export'));
    await rpc(pa.id, 'set_platform_permission_override', [other.id, 'finance.read', false]);
    assert.ok(!(await perms(other)).includes('finance.read'));
  });

  test('platform admins cannot be overridden and only platform admins manage them', async () => {
    const other = await createStaff('platform_admin');
    await rejectsWith(rpc(pa.id, 'set_platform_permission_override', [other.id, 'users.export', false]), { code: 'platform_admin_has_all' });
    await rejectsWith(rpc(sa.id, 'revoke_platform_role', [other.id, 'test']), { status: 403 });
    await rejectsWith(rpc(sa.id, 'grant_platform_role', [other.id, 'admin']), { status: 403 });
    const someone = await createUser('promote');
    await rejectsWith(rpc(sa.id, 'grant_platform_role', [someone.id, 'platform_admin']), { status: 403 });
    await rpc(pa.id, 'grant_platform_role', [someone.id, 'platform_admin']);
    assert.equal((await rpc(someone.id, 'my_platform_access')).role, 'platform_admin');
    // Super admins can still create super admins and admins.
    const third = await createUser('third');
    await rpc(sa.id, 'grant_platform_role', [third.id, 'super_admin']);
    await rpc(pa.id, 'revoke_platform_role', [third.id, 'done']);
  });

  test('bootstrap_platform_admin is service-only and runs once', async () => {
    await rejectsWith(rpc(sa.id, 'bootstrap_platform_admin', [sa.email]), { sqlstate: '42501' });
    // One already exists in this database.
    await rejectsWith(rpc('service', 'bootstrap_platform_admin', [sa.email]), { code: 'platform_admin_exists' });
  });
});

describe('users area', () => {
  test('lists retail, station and garage people', async () => {
    const retail = await rpc(sa.id, 'admin_list_users', ['retail', customer.email, 50, 0]);
    assert.equal(retail.total, 1);
    assert.equal(retail.rows[0].user_id, customer.id);
    const station = await rpc(sa.id, 'admin_list_users', ['station', 'Users Test Charging', 50, 0]);
    const roles = station.rows.map((r) => r.role).sort();
    assert.deepEqual(roles, ['owner', 'station_staff']);
    // Business members never appear as retail customers.
    const asRetail = await rpc(sa.id, 'admin_list_users', ['retail', owner.email, 50, 0]);
    assert.equal(asRetail.total, 0);
    const garage = await rpc(sa.id, 'admin_list_users', ['garage', 'Users Test Charging', 50, 0]);
    assert.equal(garage.total, 0);
    const counts = await rpc(sa.id, 'admin_user_counts');
    assert.ok(counts.retail >= 1 && counts.station >= 2);
  });

  test('without users.read the lists are refused', async () => {
    await rejectsWith(rpc(admin.id, 'admin_list_users', ['retail', null, 50, 0]), { status: 403 });
    await rejectsWith(rpc(customer.id, 'admin_get_user', [customer.id]), { status: 403 });
    await rejectsWith(rpc(sa.id, 'admin_list_users', ['everyone', null, 50, 0]), { code: 'invalid_kind' });
  });

  test('detail shows memberships and bookings', async () => {
    const u = await rpc(sa.id, 'admin_get_user', [staffMember.id]);
    assert.equal(u.memberships.length, 1);
    assert.equal(u.memberships[0].role, 'station_staff');
    assert.equal(u.bookings.total, 0);
  });

  test('super admin is read-only: edits, member changes, deletion decisions and export are refused', async () => {
    await rejectsWith(rpc(sa.id, 'admin_update_user_name', [customer.id, 'New Name', 'typo fix']), { status: 403 });
    const m = await one(`select id from public.business_members where user_id = $1`, [staffMember.id]);
    await rejectsWith(rpc(sa.id, 'admin_set_member_status', [m.id, false, 'left company']), { status: 403 });
    await rejectsWith(rpc(sa.id, 'admin_export_users', ['retail', null]), { status: 403 });
  });

  test('platform admin edits a name and revokes and restores a member', async () => {
    await rpc(pa.id, 'admin_update_user_name', [customer.id, 'Renamed Customer', 'customer asked']);
    assert.equal((await one(`select full_name from public.profiles where id = $1`, [customer.id])).full_name, 'Renamed Customer');
    const m = await one(`select id from public.business_members where user_id = $1`, [staffMember.id]);
    await rpc(pa.id, 'admin_set_member_status', [m.id, false, 'left company']);
    assert.equal((await one(`select status from public.business_members where id = $1`, [m.id])).status, 'revoked');
    await rpc(pa.id, 'admin_set_member_status', [m.id, true, 'came back']);
    const ownerM = await one(`select id from public.business_members where user_id = $1`, [owner.id]);
    await rejectsWith(rpc(pa.id, 'admin_set_member_status', [ownerM.id, false, 'nope']), { code: 'owner_membership' });
    await rejectsWith(rpc(pa.id, 'admin_update_user_name', [sa.id, 'X', 'nope']), { status: 403 });
    const audit = await one(`select count(*)::int as n from public.audit_logs where action = 'users.update_name' and entity_id = $1`, [customer.id]);
    assert.equal(audit.n, 1);
  });

  test('export is audited', async () => {
    const rows = await rpc(pa.id, 'admin_export_users', ['station', 'Users Test Charging']);
    assert.equal(rows.length, 2);
    const a = await one(`select metadata from public.audit_logs where action = 'users.export' order by occurred_at desc limit 1`);
    assert.equal(a.metadata.rows, 2);
  });

  test('account deletion: reject keeps the account, approve removes personal details', async () => {
    const c1 = await createUser('leaver');
    const r1 = await rpc(c1.id, 'request_account_deletion', ['moving away']);
    const pending = await rpc(sa.id, 'admin_list_deletion_requests');
    assert.ok(pending.some((d) => d.id === r1.id));
    await rejectsWith(rpc(sa.id, 'admin_decide_account_deletion', [r1.id, true, 'approved']), { status: 403 });
    await rpc(pa.id, 'admin_decide_account_deletion', [r1.id, false, 'please contact support']);
    assert.equal((await one(`select status from public.account_deletion_requests where id = $1`, [r1.id])).status, 'cancelled');
    assert.ok((await one(`select full_name from public.profiles where id = $1`, [c1.id])).full_name);

    const r2 = await rpc(c1.id, 'request_account_deletion', ['really']);
    await rpc(pa.id, 'admin_decide_account_deletion', [r2.id, true, 'done']);
    const p = await one(`select full_name, email, phone, deleted_at from public.profiles where id = $1`, [c1.id]);
    assert.equal(p.full_name, null);
    assert.equal(p.email, null);
    assert.ok(p.deleted_at);
    await rejectsWith(rpc(pa.id, 'admin_decide_account_deletion', [r2.id, true, 'again']), { code: 'request_already_decided' });
  });

  test('deletion is refused while the customer has an active booking', async () => {
    const { stationId, pointIds } = await approvedStation();
    const c = await createUser('busy');
    const r = await rpc(c.id, 'request_account_deletion', ['bye']);
    await insertBooking({ customer: c, stationId, pointId: pointIds[0], start: slotStart(120) });
    await rejectsWith(rpc(pa.id, 'admin_decide_account_deletion', [r.id, true, 'okay']), { code: 'deletion_blocked' });
  });
});

describe('notifications follow the new rules', () => {
  test('a super admin is not notified for a platform_admin_only permission; a platform admin is', async () => {
    await sql(`select private.notify_platform_staff('users.manage', 'system', 'test.users', 'T', 'B', '{}'::jsonb, 'pa-test-' || gen_random_uuid())`);
    const n = async (u) => (await one(`select count(*)::int as n from public.notifications where recipient_id = $1 and type = 'test.users'`, [u.id])).n;
    assert.equal(await n(pa), 1);
    assert.equal(await n(sa), 0);
  });
});
