// Customer support tickets and the customer_support role (20261120001000..1100).
import { test, describe, after } from 'node:test';
import assert from 'node:assert/strict';
import { pool, rpc, sql, one, as, rejectsWith, closePool, createUser, createStaff, nextPhone } from './lib/db.mjs';

after(closePool);

const ticket = (customer, extra = {}) =>
  rpc(customer.id, 'create_support_ticket', [
    extra.category ?? 'payment',
    extra.subject ?? 'Charged twice',
    extra.message ?? 'I was charged two times for one booking.',
    extra.booking ?? null,
  ]);

/** Runs one RPC with explicit JWT claims (for aal tests). */
async function asClaims(claims, fn, args = []) {
  const client = await pool.connect();
  try {
    await client.query('begin');
    await client.query('set local role authenticated');
    await client.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
    const ph = args.map((_, i) => `$${i + 1}`).join(', ');
    const r = (await client.query(`select public.${fn}(${ph}) as r`, args)).rows[0].r;
    await client.query('commit');
    return r;
  } catch (err) {
    await client.query('rollback');
    throw err;
  } finally {
    client.release();
  }
}

describe('role and permissions', () => {
  test('customer_support gets read + handle, admin also manage, compliance nothing', async () => {
    const rows = await sql(`select role::text, permission from public.platform_role_permissions where permission like 'support.%' order by 1, 2`);
    assert.deepEqual(rows.map((r) => `${r.role}:${r.permission}`), [
      'admin:support.tickets.handle', 'admin:support.tickets.manage', 'admin:support.tickets.read',
      'customer_support:support.tickets.handle', 'customer_support:support.tickets.read',
    ]);
    const support = await createStaff('customer_support');
    const access = await rpc(support.id, 'my_platform_access');
    assert.equal(access.role, 'customer_support');
    assert.deepEqual([...access.permissions].sort(), ['support.tickets.handle', 'support.tickets.read']);
  });

  test('a support agent cannot reach other admin areas', async () => {
    const support = await createStaff('customer_support');
    await rejectsWith(rpc(support.id, 'get_admin_dashboard', [null, null]), { status: 403 });
    await rejectsWith(rpc(support.id, 'admin_list_support_agents'), { status: 403 });
  });

  test('compliance reviewers and customers cannot read the queue', async () => {
    const reviewer = await createStaff('compliance_reviewer');
    const customer = await createUser('cust');
    await rejectsWith(rpc(reviewer.id, 'admin_list_support_tickets', ['queue', null, 50]), { status: 403 });
    await rejectsWith(rpc(customer.id, 'admin_list_support_tickets', ['queue', null, 50]), { status: 403 });
  });
});

describe('customer side', () => {
  test('raise, list, read; RLS shows only own tickets and no internal notes', async () => {
    const a = await createUser('alice');
    const b = await createUser('bob');
    const t = await ticket(a);
    assert.match(t.reference, /^TK/);
    const mine = await rpc(a.id, 'list_my_support_tickets');
    assert.equal(mine.length, 1);
    assert.equal(mine[0].status, 'open');
    assert.equal((await rpc(b.id, 'list_my_support_tickets')).length, 0);
    await rejectsWith(rpc(b.id, 'get_my_support_ticket', [t.id]), { code: 'ticket_not_found' });
    // Direct table reads go through RLS.
    const seenByB = await as(b.id, (q) => q('select id from public.support_tickets where id = $1', [t.id]));
    assert.equal(seenByB.length, 0);
    // Writes are not possible from the client.
    await rejectsWith(as(a.id, (q) => q(`update public.support_tickets set status = 'closed' where id = $1`, [t.id])), { sqlstate: '42501' });
    await rejectsWith(
      as(a.id, (q) => q(`insert into public.support_ticket_messages (ticket_id, author_kind, body) values ($1, 'support', 'x')`, [t.id])),
      { sqlstate: '42501' },
    );

    const support = await createStaff('customer_support');
    await rpc(support.id, 'admin_accept_support_ticket', [t.id]);
    await rpc(support.id, 'admin_reply_support_ticket', [t.id, 'Internal: check Razorpay', true, null]);
    await rpc(support.id, 'admin_reply_support_ticket', [t.id, 'We are checking with the bank.', false, 'waiting_customer']);
    const detail = await rpc(a.id, 'get_my_support_ticket', [t.id]);
    assert.equal(detail.status, 'waiting_customer');
    assert.ok(detail.messages.every((m) => !m.body.includes('Razorpay')));
    assert.equal(detail.messages.at(-1).author_kind, 'support');
    const rlsMsgs = await as(a.id, (q) => q('select body from public.support_ticket_messages where ticket_id = $1', [t.id]));
    assert.ok(rlsMsgs.every((m) => !m.body.includes('Razorpay')));
  });

  test('validation and limits', async () => {
    const c = await createUser('limits');
    await rejectsWith(ticket(c, { category: 'nope' }), { code: 'invalid_category' });
    await rejectsWith(ticket(c, { subject: 'x' }), { code: 'subject_required' });
    await rejectsWith(ticket(c, { message: 'short' }), { code: 'message_required' });
    const other = await createUser('other');
    const booking = await one(`select gen_random_uuid() as id`);
    await rejectsWith(ticket(c, { booking: booking.id }), { code: 'booking_not_found' });
    for (let i = 0; i < 5; i++) await ticket(c);
    await rejectsWith(ticket(c), { code: 'too_many_open_tickets' });
    await rejectsWith(rpc('anon', 'create_support_ticket', ['app', 'Hello', 'Something is broken here', null]), { sqlstate: '42501' });
    assert.ok(other);
  });

  test('customer reply moves it back to in progress; resolved reopens; closed refuses', async () => {
    const c = await createUser('reply');
    const s = await createStaff('customer_support');
    const t = await ticket(c);
    await rpc(s.id, 'admin_accept_support_ticket', [t.id]);
    await rpc(s.id, 'admin_reply_support_ticket', [t.id, 'Please share the UPI ref.', false, 'waiting_customer']);
    await rpc(c.id, 'reply_my_support_ticket', [t.id, 'UPI ref 123456']);
    assert.equal((await one('select status from public.support_tickets where id = $1', [t.id])).status, 'in_progress');
    await rpc(s.id, 'admin_reply_support_ticket', [t.id, 'Refund issued.', false, 'resolved']);
    await rpc(c.id, 'reply_my_support_ticket', [t.id, 'Not received yet']);
    const row = await one('select status, resolved_at from public.support_tickets where id = $1', [t.id]);
    assert.deepEqual(row, { status: 'in_progress', resolved_at: null });
    await rpc(c.id, 'close_my_support_ticket', [t.id]);
    await rejectsWith(rpc(c.id, 'reply_my_support_ticket', [t.id, 'again']), { code: 'ticket_closed' });
  });
});

describe('support side', () => {
  test('only one agent can accept; the other cannot act on it', async () => {
    const c = await createUser('race');
    const s1 = await createStaff('customer_support');
    const s2 = await createStaff('customer_support');
    const t = await ticket(c);
    const results = await Promise.allSettled([
      rpc(s1.id, 'admin_accept_support_ticket', [t.id]),
      rpc(s2.id, 'admin_accept_support_ticket', [t.id]),
    ]);
    assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1);
    assert.equal(results.find((r) => r.status === 'rejected').reason.message, 'already_accepted');
    const holder = (await one('select assigned_to from public.support_tickets where id = $1', [t.id])).assigned_to;
    const other = holder === s1.id ? s2 : s1;
    await rejectsWith(rpc(other.id, 'admin_reply_support_ticket', [t.id, 'hi', false, null]), { code: 'not_your_ticket' });
    await rejectsWith(rpc(other.id, 'admin_set_support_ticket_status', [t.id, 'resolved', null]), { code: 'not_your_ticket' });
    // Customer got an in-app notification.
    const n = await one(`select count(*)::int as n from public.notifications where recipient_id = $1 and type = 'support.ticket_accepted'`, [c.id]);
    assert.equal(n.n, 1);
  });

  test('contact details only for the holder and managers', async () => {
    const c = await createUser('contact');
    const phone = nextPhone();
    await sql(`update public.profiles set phone = $2 where id = $1`, [c.id, phone]);
    const s1 = await createStaff('customer_support');
    const s2 = await createStaff('customer_support');
    const admin = await createStaff('admin');
    const t = await ticket(c);
    const before = await rpc(s1.id, 'admin_get_support_ticket', [t.id]);
    assert.equal(before.customer.phone, null);
    assert.equal(before.customer.contact_hidden, true);
    assert.equal(before.can_accept, true);
    await rpc(s1.id, 'admin_accept_support_ticket', [t.id]);
    assert.equal((await rpc(s1.id, 'admin_get_support_ticket', [t.id])).customer.phone, phone);
    assert.equal((await rpc(s2.id, 'admin_get_support_ticket', [t.id])).customer.phone, null);
    assert.equal((await rpc(admin.id, 'admin_get_support_ticket', [t.id])).customer.phone, phone);
  });

  test('views, release back to queue, and manager reassign', async () => {
    const c = await createUser('views');
    const s1 = await createStaff('customer_support');
    const s2 = await createStaff('customer_support');
    const admin = await createStaff('admin');
    const t = await ticket(c);
    assert.ok((await rpc(s1.id, 'admin_list_support_tickets', ['queue', null, 500])).some((x) => x.id === t.id));
    await rpc(s1.id, 'admin_accept_support_ticket', [t.id]);
    assert.ok((await rpc(s1.id, 'admin_list_support_tickets', ['mine', null, 100])).some((x) => x.id === t.id));
    assert.ok(!(await rpc(s2.id, 'admin_list_support_tickets', ['mine', null, 100])).some((x) => x.id === t.id));
    await rpc(s1.id, 'admin_release_support_ticket', [t.id, 'Need Telugu speaker']);
    assert.equal((await one('select status from public.support_tickets where id = $1', [t.id])).status, 'open');
    await rejectsWith(rpc(s1.id, 'admin_assign_support_ticket', [t.id, s2.id]), { status: 403 });
    const agents = await rpc(admin.id, 'admin_list_support_agents');
    assert.ok(agents.some((a) => a.user_id === s2.id));
    assert.ok(!agents.some((a) => a.role === 'compliance_reviewer'));
    await rpc(admin.id, 'admin_assign_support_ticket', [t.id, s2.id]);
    const row = await one('select status, assigned_to from public.support_tickets where id = $1', [t.id]);
    assert.deepEqual(row, { status: 'in_progress', assigned_to: s2.id });
    const reviewer = await createStaff('compliance_reviewer');
    await rejectsWith(rpc(admin.id, 'admin_assign_support_ticket', [t.id, reviewer.id]), { code: 'invalid_assignee' });
    // A manager may act on anyone's ticket.
    await rpc(admin.id, 'admin_set_support_ticket_status', [t.id, 'closed', 'Duplicate']);
    assert.equal((await one('select status from public.support_tickets where id = $1', [t.id])).status, 'closed');
  });

  test('a support agent with a verified authenticator needs aal2', async () => {
    const s = await createStaff('customer_support');
    await sql(`insert into auth.mfa_factors (user_id, status) values ($1, 'verified')`, [s.id]);
    await rejectsWith(asClaims({ sub: s.id, role: 'authenticated', aal: 'aal1' }, 'admin_support_overview'), { code: 'mfa_required' });
    const ok = await asClaims({ sub: s.id, role: 'authenticated', aal: 'aal2' }, 'admin_support_overview');
    assert.equal(ok.can_handle, true);
    assert.equal(ok.can_manage, false);
    const rls = await (async () => {
      const client = await pool.connect();
      try {
        await client.query('begin');
        await client.query('set local role authenticated');
        await client.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: s.id, role: 'authenticated', aal: 'aal1' })]);
        const r = (await client.query('select count(*)::int as n from public.support_tickets')).rows[0].n;
        await client.query('rollback');
        return r;
      } finally {
        client.release();
      }
    })();
    assert.equal(rls, 0);
  });
});

describe('15-minute escalation', () => {
  test('claims only overdue unaccepted tickets once; failed sends are retried', async () => {
    await sql(`update public.support_tickets set escalated_at = coalesce(escalated_at, now()) where status = 'open'`);
    const c = await createUser('late');
    const admin = await createStaff('admin');
    const fresh = await ticket(c, { subject: 'Fresh one' });
    const late = await ticket(c, { subject: 'Old one' });
    const accepted = await ticket(c, { subject: 'Accepted one' });
    await sql(`update public.support_tickets set queued_at = now() - interval '16 minutes' where id = any($1)`, [[late.id, accepted.id]]);
    await rpc(admin.id, 'admin_accept_support_ticket', [accepted.id]);
    await rejectsWith(rpc(c.id, 'support_claim_escalations'), { sqlstate: '42501' });

    const first = await rpc('service', 'support_claim_escalations');
    assert.equal(first.sla_minutes, 15);
    assert.deepEqual(first.tickets.map((t) => t.reference), [late.reference]);
    assert.ok(first.tickets[0].waiting_minutes >= 16);
    // Claimed: a second run in the same minute gets nothing.
    assert.equal((await rpc('service', 'support_claim_escalations')).tickets.length, 0);
    // A failed send releases the claim.
    await rpc('service', 'support_mark_escalated', [[late.id], 'failed']);
    const again = await rpc('service', 'support_claim_escalations');
    assert.deepEqual(again.tickets.map((t) => t.id), [late.id]);
    assert.equal(await rpc('service', 'support_mark_escalated', [[late.id], 'sent']), 1);
    assert.equal((await rpc('service', 'support_claim_escalations')).tickets.length, 0);
    const row = await one('select escalation_email, escalated_at is not null as done from public.support_tickets where id = $1', [late.id]);
    assert.deepEqual(row, { escalation_email: 'sent', done: true });
    const n = await one(`select count(*)::int as n from public.notifications where recipient_id = $1 and type = 'support.escalated'`, [admin.id]);
    assert.ok(n.n >= 1);
    assert.ok(fresh);
  });

  test('released tickets start a new 15-minute clock', async () => {
    const c = await createUser('again');
    const s = await createStaff('customer_support');
    const t = await ticket(c);
    await sql(`update public.support_tickets set queued_at = now() - interval '20 minutes' where id = $1`, [t.id]);
    await rpc('service', 'support_claim_escalations');
    await rpc('service', 'support_mark_escalated', [[t.id], 'no_provider']);
    await rpc(s.id, 'admin_accept_support_ticket', [t.id]);
    await rpc(s.id, 'admin_release_support_ticket', [t.id, null]);
    const row = await one('select escalated_at, queued_at > now() - interval \'1 minute\' as fresh from public.support_tickets where id = $1', [t.id]);
    assert.deepEqual(row, { escalated_at: null, fresh: true });
    assert.equal(await rpc('service', 'run_support_escalations'), false);
  });

  test('deleting a customer account removes their tickets', async () => {
    const c = await createUser('gone');
    const t = await ticket(c);
    await sql(`update public.profiles set deleted_at = now() where id = $1`, [c.id]);
    assert.equal((await sql('select 1 from public.support_tickets where id = $1', [t.id])).length, 0);
  });
});
