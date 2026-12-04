import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { BrevoEmailSender, emailMode, type MessagingDirectory, PermanentSendError, sendersFromEnv } from '../_shared/messaging.ts';

const mail = { to: 'asha@example.com', subject: 'Booking confirmed: CK1', text: 'Hello', html: '<p>Hello</p>' };

Deno.test('Brevo: posts sender, recipient, subject and both bodies; the key goes in a header', async () => {
  let seen: { url: string; headers: Headers; body: Record<string, unknown> } | null = null;
  const fake = ((url: string, init: RequestInit) => {
    seen = { url, headers: new Headers(init.headers), body: JSON.parse(String(init.body)) };
    return Promise.resolve(Response.json({ messageId: '<abc@smtp-relay.mailin.fr>' }, { status: 201 }));
  }) as unknown as typeof fetch;
  const s = new BrevoEmailSender('xkeysib-test', { email: 'bookings@chargekaro.in', name: 'ChargeKaro' }, 'support@chargekaro.in', fake);
  assertEquals(await s.send(mail), '<abc@smtp-relay.mailin.fr>');
  assertEquals(seen!.url, 'https://api.brevo.com/v3/smtp/email');
  assertEquals(seen!.headers.get('api-key'), 'xkeysib-test');
  assertEquals(seen!.body, {
    sender: { email: 'bookings@chargekaro.in', name: 'ChargeKaro' },
    to: [{ email: 'asha@example.com' }],
    subject: 'Booking confirmed: CK1',
    htmlContent: '<p>Hello</p>',
    textContent: 'Hello',
    replyTo: { email: 'support@chargekaro.in' },
  });
  assert(!JSON.stringify(seen!.body).includes('xkeysib'));
});

Deno.test('Brevo: a bad request is final; key, quota and outages are retried', async () => {
  const reply = (status: number) =>
    (() => Promise.resolve(Response.json({ code: status === 400 ? 'invalid_parameter' : 'unauthorized' }, { status }))) as unknown as typeof fetch;
  await assertRejects(() => new BrevoEmailSender('k', { email: 'a@b.co' }, undefined, reply(400)).send(mail), PermanentSendError);
  const err = await assertRejects(() => new BrevoEmailSender('k', { email: 'a@b.co' }, undefined, reply(401)).send(mail));
  assert(!(err instanceof PermanentSendError));
});

Deno.test('email sender: Brevo preferred over Resend; demo only emails test addresses', async () => {
  const env: Record<string, string> = {
    BREVO_API_KEY: 'xkeysib-1', BREVO_SENDER_EMAIL: 'chargekaroo@gmail.com', BREVO_SENDER_NAME: 'ChargeKaro',
    RESEND_API_KEY: 're_1', EMAIL_FROM: 'x@y.z', MESSAGING_MODE: 'live',
  };
  assertEquals(sendersFromEnv((n) => env[n]).map((s) => s.constructor.name), ['BrevoEmailSender']);
  assertEquals(sendersFromEnv((n) => ({ ...env, BREVO_API_KEY: '' })[n] || undefined).map((s) => s.constructor.name), ['ResendEmailSender']);
  assertEquals(sendersFromEnv((n) => ({ ...env, BREVO_SENDER_EMAIL: '' })[n] || undefined).map((s) => s.constructor.name), ['ResendEmailSender']);

  const dir: MessagingDirectory = {
    isTestNumber: () => Promise.resolve(false),
    isTestEmail: (e) => Promise.resolve(e === 'me@example.com'),
    logDev: () => Promise.resolve(),
  };
  const gated = sendersFromEnv((n) => ({ ...env, MESSAGING_MODE: 'demo' })[n], dir).find((s) => s.channel === 'email')!;
  // EMAIL_MODE=live: email to anyone while WhatsApp/SMS stay in demo.
  const live = sendersFromEnv((n) => ({ ...env, MESSAGING_MODE: 'demo', EMAIL_MODE: 'live', SMS_ENABLED: 'true' })[n], dir);
  assertEquals(live.find((s) => s.channel === 'email')!.constructor.name, 'BrevoEmailSender');
  assertEquals(live.find((s) => s.channel === 'sms')!.constructor.name, 'MockSmsSender');
  assertEquals(emailMode((n) => ({ MESSAGING_MODE: 'live', EMAIL_MODE: 'demo' } as Record<string, string>)[n]), 'demo');
  assertEquals(emailMode((n) => ({ MESSAGING_MODE: 'live' } as Record<string, string>)[n]), 'live');
  assertEquals(emailMode(() => undefined), 'demo');
  assertEquals(gated.constructor.name, 'DemoGateSender');
  assertEquals(gated.channel, 'email');
  await assertRejects(() => gated.send(mail), PermanentSendError, 'demo_not_test_email');
});
