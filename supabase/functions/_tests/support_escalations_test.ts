import { assert, assertEquals } from 'jsr:@std/assert@1.0.13';
import { addressList, buildEmail, emailSender, type EscalationEmail, runEscalations } from '../support-escalations/handler.ts';

const ticket = {
  id: '00000000-0000-4000-8000-000000000001',
  reference: 'TKABC12345',
  category: 'payment',
  subject: 'Charged <twice>',
  created_at: '2026-11-20T10:00:00Z',
  queued_at: '2026-11-20T10:00:00Z',
  waiting_minutes: 16,
  booking_reference: 'CK1234567890',
  first_message: 'I paid two times',
};
const env = (vars: Record<string, string>) => (n: string) => vars[n];

function fakeRpc(tickets = [ticket]) {
  const calls: { fn: string; args?: Record<string, unknown> }[] = [];
  return {
    calls,
    rpc<T>(fn: string, args?: Record<string, unknown>) {
      calls.push({ fn, args });
      return Promise.resolve((fn === 'support_claim_escalations' ? { sla_minutes: 15, tickets } : 1) as T);
    },
  };
}

Deno.test('addressList keeps valid unique addresses', () => {
  assertEquals(addressList('chargekaroo@gmail.com, Sairam8458@gmail.com; bad, chargekaroo@gmail.com'), [
    'chargekaroo@gmail.com',
    'sairam8458@gmail.com',
  ]);
  assertEquals(addressList(undefined), []);
});

Deno.test('one email to TO with CC, then marked sent', async () => {
  const db = fakeRpc();
  const sent: EscalationEmail[] = [];
  const r = await runEscalations({
    rpc: db.rpc,
    send: (m) => Promise.resolve(void sent.push(m)),
    env: env({ SUPPORT_ESCALATION_TO: 'chargekaroo@gmail.com', SUPPORT_ESCALATION_CC: 'sairam8458@gmail.com' }),
  });
  assertEquals(r.outcome, 'sent');
  assertEquals(sent.length, 1);
  assertEquals(sent[0].to, ['chargekaroo@gmail.com']);
  assertEquals(sent[0].cc, ['sairam8458@gmail.com']);
  assert(sent[0].subject.includes('TKABC12345'));
  assert(sent[0].html.includes('Charged &lt;twice&gt;'), 'subject is escaped in HTML');
  assertEquals(db.calls.at(-1), { fn: 'support_mark_escalated', args: { p_ids: [ticket.id], p_outcome: 'sent' } });
});

Deno.test('a failed send releases the claim; no provider still marks escalated', async () => {
  const db = fakeRpc();
  const r = await runEscalations({ rpc: db.rpc, send: () => Promise.reject(new Error('brevo_500')), env: env({ SECURITY_ALERT_EMAIL: 'a@b.co' }) });
  assertEquals(r.outcome, 'failed');
  assertEquals(db.calls.at(-1)?.args?.p_outcome, 'failed');
  const db2 = fakeRpc();
  const r2 = await runEscalations({ rpc: db2.rpc, send: null, env: env({}) });
  assertEquals(r2.outcome, 'no_provider');
  assertEquals(db2.calls.at(-1)?.args?.p_outcome, 'no_provider');
});

Deno.test('nothing due: no email and no mark call', async () => {
  const db = fakeRpc([]);
  const r = await runEscalations({ rpc: db.rpc, send: () => Promise.reject(new Error('should not send')), env: env({}) });
  assertEquals(r.outcome, 'nothing_due');
  assertEquals(db.calls.length, 1);
});

Deno.test('several tickets: plural subject and admin link', () => {
  const e = buildEmail([ticket, { ...ticket, reference: 'TKXYZ' }], 15, 'https://graceful-gumption-d2177a.netlify.app/');
  assertEquals(e.subject, '[ChargeKaro] 2 support tickets not accepted in 15 minutes');
  assert(e.text.includes('https://graceful-gumption-d2177a.netlify.app/#/support'));
});

Deno.test('Brevo payload carries cc; Resend used when Brevo is not set', async () => {
  const bodies: { url: string; body: Record<string, unknown> }[] = [];
  const fetchFn = ((url: string, init: RequestInit) => {
    bodies.push({ url, body: JSON.parse(String(init.body)) });
    return Promise.resolve(new Response('{}', { status: 201 }));
  }) as unknown as typeof fetch;
  const m = { to: ['chargekaroo@gmail.com'], cc: ['sairam8458@gmail.com'], subject: 's', text: 't', html: 'h' };
  await emailSender(env({ BREVO_API_KEY: 'k', BREVO_SENDER_EMAIL: 'chargekaroo@gmail.com' }), fetchFn)!(m);
  assertEquals(bodies[0].url, 'https://api.brevo.com/v3/smtp/email');
  assertEquals(bodies[0].body.cc, [{ email: 'sairam8458@gmail.com' }]);
  await emailSender(env({ RESEND_API_KEY: 'r', EMAIL_FROM: 'ChargeKaro <no-reply@chargekaro.in>' }), fetchFn)!(m);
  assertEquals(bodies[1].url, 'https://api.resend.com/emails');
  assertEquals(bodies[1].body.cc, ['sairam8458@gmail.com']);
  assertEquals(emailSender(env({})), null);
});
