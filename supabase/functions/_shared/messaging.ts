// Customer WhatsApp, SMS and email for booking events (confirmation,
// cancellation, reminders, refunds) and the phone sign-in code. Messages are
// queued in public.customer_messages by the database; this module renders and
// sends them. Delivery never changes a booking. A channel without provider
// credentials is marked "skipped", never "sent", so the app can say plainly
// that no message went out.
//
// Providers: WhatsApp through Meta's Cloud API, SMS through MSG91 (Flow API;
// Twilio still works when only its secrets are set), email through Brevo (or Resend).
// MESSAGING_MODE=demo (the default) only messages numbers listed in
// public.messaging_test_numbers / messaging_test_emails, and SMS is a mock that writes to
// public.dev_message_log instead of sending. MESSAGING_MODE=live sends for real.

import type { Db } from './db.ts';
import { log } from './log.ts';

export type Channel = 'sms' | 'email' | 'whatsapp';

export interface OutgoingMessage {
  to: string;
  subject: string;
  text: string;
  html: string;
  /** Template name (customer_messages.template, or 'otp'). Picks the WhatsApp template / MSG91 flow. */
  template?: string;
  /** Template variables in order (WhatsApp body parameters; MSG91 flow variables by name). */
  vars?: Record<string, string>;
}

/** Thrown for errors that will not succeed on retry (bad number, rejected address). */
export class PermanentSendError extends Error {}

export interface MessageSender {
  readonly channel: Channel;
  /** Returns the provider's message id. Throws PermanentSendError or any other error (retried). */
  send(message: OutgoingMessage): Promise<string>;
}

export interface ClaimedMessage {
  id: string;
  channel: Channel;
  template: string;
  destination: string;
  payload: Record<string, unknown>;
}

export type MessagingMode = 'demo' | 'live';

type Env = (name: string) => string | undefined;
const denoEnv: Env = (n) => Deno.env.get(n);

/** MESSAGING_MODE: 'live' only when set exactly; anything else is demo. */
export function messagingMode(env: Env = denoEnv): MessagingMode {
  return (env('MESSAGING_MODE') ?? '').trim().toLowerCase() === 'live' ? 'live' : 'demo';
}

/**
 * WHATSAPP_FALLBACK_WITHOUT_OPT_IN=true lets a failed SMS fall back to
 * WhatsApp for customers who did not opt in. Off by default: Meta's policy
 * needs the customer's opt-in before a business messages them on WhatsApp.
 */
export function whatsappFallbackWithoutOptIn(env: Env = denoEnv): boolean {
  return (env('WHATSAPP_FALLBACK_WITHOUT_OPT_IN') ?? '').trim().toLowerCase() === 'true';
}

/**
 * WHATSAPP_ENABLED / SMS_ENABLED: master switches, off unless set to exactly
 * "true". Off: no sender is built for that channel, so its messages are
 * marked skipped and sign-in codes go by email (email-otp). Turn them on once
 * the Meta / MSG91 accounts exist; nothing else changes.
 */
export function channelEnabled(channel: 'whatsapp' | 'sms', env: Env = denoEnv): boolean {
  return (env(channel === 'whatsapp' ? 'WHATSAPP_ENABLED' : 'SMS_ENABLED') ?? '').trim().toLowerCase() === 'true';
}

/**
 * EMAIL_MODE (live|demo) overrides MESSAGING_MODE for email only, so email
 * can go to any address while WhatsApp/SMS stay in demo. Unset: follows
 * MESSAGING_MODE.
 */
export function emailMode(env: Env = denoEnv): MessagingMode {
  const v = (env('EMAIL_MODE') ?? '').trim().toLowerCase();
  if (v === 'live' || v === 'demo') return v;
  return messagingMode(env);
}

/** Meta Graph API version for WhatsApp Cloud API calls. */
export const GRAPH_API_VERSION = 'v23.0';

/** +919876543210 -> +91******3210. Use in logs and the demo log; never log full numbers. */
export function maskPhone(phone: string): string {
  const p = phone.trim();
  if (p.length <= 7) return '*'.repeat(p.length);
  return p.slice(0, 3) + '*'.repeat(p.length - 7) + p.slice(-4);
}

/** Test-number allowlist and demo log (database), used in MESSAGING_MODE=demo. */
export interface MessagingDirectory {
  isTestNumber(phone: string): Promise<boolean>;
  /** Demo email allowlist (messaging_test_emails). Missing: no test addresses. */
  isTestEmail?(email: string): Promise<boolean>;
  /** For email, `phone` carries the already-masked address. */
  logDev(entry: { phone: string; channel: 'sms' | 'whatsapp' | 'email'; template?: string; body: string; providerId?: string }): Promise<void>;
}

export function dbDirectory(db: Db): MessagingDirectory {
  return {
    async isTestNumber(phone) {
      return (await db.rpc<boolean>('messaging_is_test_number', { p_phone: phone })) === true;
    },
    async isTestEmail(email) {
      return (await db.rpc<boolean>('messaging_is_test_email', { p_email: email })) === true;
    },
    async logDev(e) {
      await db.rpc('log_dev_message', {
        p_phone_masked: e.channel === 'email' ? e.phone : maskPhone(e.phone),
        p_channel: e.channel,
        p_template: e.template ?? null,
        p_body: e.body,
        p_provider_message_id: e.providerId ?? null,
      });
    },
  };
}

const SUPPORT = 'Need help? Reply to this message or call the station.';

function rupees(paise: unknown): string {
  const p = typeof paise === 'number' ? paise : Number(paise ?? 0);
  return `₹${(p / 100).toFixed(2)}`;
}

function mapsLink(p: Record<string, unknown>): string {
  return `https://www.google.com/maps/dir/?api=1&destination=${p.latitude},${p.longitude}`;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
}

/** Renders a queued message. SMS text stays short; email carries full details. */
export function renderMessage(m: ClaimedMessage): OutgoingMessage {
  const p = m.payload;
  const ref = String(p.reference ?? '');
  const station = String(p.station_name ?? '');
  const when = `${p.start_local}–${p.end_local}`;
  let subject: string;
  let lines: string[];
  switch (m.template) {
    case 'booking_confirmed':
      subject = `Booking confirmed: ${ref}`;
      lines = [
        `ChargeKaro booking ${ref} is confirmed.`,
        `${station}, point ${p.point_code}`,
        `${when} (${p.duration_minutes} min)`,
        Number(p.amount_paise) > 0 ? `Booking fee paid: ${rupees(p.amount_paise)}${p.payment_reference ? ` (ref ${p.payment_reference})` : ''}` : 'No booking fee charged.',
        `Directions: ${mapsLink(p)}`,
        'Show this reference at the station. Charging is paid at the station.',
      ];
      break;
    case 'booking_cancelled':
      subject = `Booking cancelled: ${ref}`;
      lines = [
        `ChargeKaro booking ${ref} at ${station} (${when}) is cancelled.`,
        p.cancellation_reason ? `Reason: ${p.cancellation_reason}` : '',
        p.refund_eligible === true ? `A refund of ${rupees(p.amount_paise)} has been initiated.` : '',
      ];
      break;
    case 'booking_reminder':
      subject = `Reminder: ${station} at ${p.start_local}`;
      lines = [`Reminder: your ChargeKaro slot ${ref} at ${station} starts ${p.start_local}.`, `Directions: ${mapsLink(p)}`];
      break;
    case 'slot_lost':
      subject = `Payment received, slot no longer available: ${ref}`;
      lines = [
        `Your payment for ChargeKaro booking ${ref} arrived after the slot was released, so the booking is not confirmed.`,
        'Any refund due under the booking policy is processed automatically. You do not need to pay again.',
      ];
      break;
    case 'refund_initiated':
      subject = `Refund initiated: ${ref}`;
      lines = [`A refund for ChargeKaro booking ${ref} has been initiated. Banks usually take a few working days to credit it.`];
      break;
    case 'refund_processed':
      subject = `Refund processed: ${ref}`;
      lines = [`The refund for ChargeKaro booking ${ref} has been processed by our payment provider.`];
      break;
    case 'checked_in':
      subject = `Arrival verified: ${ref}`;
      lines = [`You are checked in at ${station} for ChargeKaro booking ${ref} (point ${p.point_code}).`];
      break;
    case 'charging_started':
      subject = `Charging started: ${ref}`;
      lines = [`Charging has started for ChargeKaro booking ${ref} at ${station}.`];
      break;
    case 'charging_completed':
      subject = `Charging completed: ${ref}`;
      lines = [
        `Your charging session for ChargeKaro booking ${ref} at ${station} is complete.`,
        'Please pay the charging fee directly at the station.',
      ];
      break;
    case 'booking_no_show':
      subject = `Marked as no-show: ${ref}`;
      lines = [
        `ChargeKaro booking ${ref} at ${station} (${when}) was marked as a no-show because check-in did not happen in time.`,
        'The booking fee is not refunded for no-shows.',
      ];
      break;
    default:
      throw new PermanentSendError(`unknown_template:${m.template}`);
  }
  lines = lines.filter((l) => l !== '');
  const text = m.channel === 'sms'
    ? lines.slice(0, 4).join('\n')
    : m.channel === 'whatsapp'
    ? lines.join('\n')
    : [...lines, '', SUPPORT].join('\n');
  const html = `<div style="font-family:sans-serif;line-height:1.5">${
    [...lines, SUPPORT].map((l) => `<p>${escapeHtml(l)}</p>`).join('')
  }<p style="color:#64748b;font-size:12px">${escapeHtml(String(p.station_address ?? ''))}</p></div>`;
  const vars: Record<string, string> = { ref, station, time: String(p.start_local ?? '') };
  return { to: m.destination, subject, text, html, template: m.template, vars };
}

/** The sign-in code message (SMS text, and the demo log for WhatsApp). */
export function otpMessage(phone: string, code: string): OutgoingMessage {
  const text = `${code} is your ChargeKaro sign-in code. It expires in 5 minutes. Do not share it with anyone.`;
  return { to: phone, subject: 'ChargeKaro sign-in code', text, html: '', template: 'otp', vars: { otp: code } };
}

export interface WhatsAppTemplate {
  name: string;
  language: string;
  /** 'none': no parameters (hello_world); 'auth': authentication template (code + copy-code button); 'body': body parameters. */
  kind: 'none' | 'auth' | 'body';
}

/**
 * Which approved WhatsApp template carries a message. OTP: WHATSAPP_OTP_TEMPLATE
 * (an Authentication template; default hello_world, which carries no code, so
 * in demo the code is read from dev_message_log). Booking messages:
 * WHATSAPP_TEMPLATE_<TEMPLATE> (e.g. WHATSAPP_TEMPLATE_BOOKING_CONFIRMED) with
 * body parameters {{1}} reference, {{2}} station, {{3}} time. In demo a
 * missing booking template falls back to hello_world; in live it is not sent
 * (and SMS takes over).
 */
export function whatsappTemplateFor(template: string, env: Env = denoEnv): WhatsAppTemplate | null {
  const lang = (name: string, setting: string) => name === 'hello_world' ? 'en_US' : (env(setting) || 'en');
  if (template === 'otp') {
    const name = env('WHATSAPP_OTP_TEMPLATE') || 'hello_world';
    return { name, language: lang(name, 'WHATSAPP_OTP_LANGUAGE'), kind: name === 'hello_world' ? 'none' : 'auth' };
  }
  const name = template ? env(`WHATSAPP_TEMPLATE_${template.toUpperCase()}`) : undefined;
  if (name) return { name, language: lang(name, 'WHATSAPP_TEMPLATE_LANGUAGE'), kind: name === 'hello_world' ? 'none' : 'body' };
  return messagingMode(env) === 'demo' ? { name: 'hello_world', language: 'en_US', kind: 'none' } : null;
}

/** Meta WhatsApp Cloud API: POST /{phone-number-id}/messages with an approved template. */
export class WhatsAppSender implements MessageSender {
  readonly channel = 'whatsapp' as const;
  constructor(
    private accessToken: string,
    private phoneNumberId: string,
    private templateFor: (template: string) => WhatsAppTemplate | null,
    private fetchFn: typeof fetch = fetch,
  ) {}

  async send(m: OutgoingMessage): Promise<string> {
    const t = this.templateFor(m.template ?? '');
    if (!t) throw new PermanentSendError('whatsapp_template_not_configured');
    const values = Object.values(m.vars ?? {});
    const text = (v: string) => ({ type: 'text', text: v });
    const components = t.kind === 'none'
      ? undefined
      : t.kind === 'auth'
      ? [
        { type: 'body', parameters: [text(values[0] ?? '')] },
        { type: 'button', sub_type: 'url', index: '0', parameters: [text(values[0] ?? '')] },
      ]
      : [{ type: 'body', parameters: values.map(text) }];
    const res = await this.fetchFn(`https://graph.facebook.com/${GRAPH_API_VERSION}/${this.phoneNumberId}/messages`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${this.accessToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        messaging_product: 'whatsapp',
        recipient_type: 'individual',
        to: m.to.replace(/\D/g, ''),
        type: 'template',
        template: { name: t.name, language: { code: t.language }, ...(components ? { components } : {}) },
      }),
    });
    const body = await res.json().catch(() => ({}));
    const id = body?.messages?.[0]?.id;
    if (res.ok && id) return String(id);
    const code = body?.error?.code ?? res.status;
    // Rate limits and Meta outages are transient; anything else (not on
    // WhatsApp, not an allowed test recipient, bad template) is final.
    if (res.status === 429 || res.status >= 500 || code === 130429 || code === 131000) throw new Error(`whatsapp_${code}`);
    throw new PermanentSendError(`whatsapp_${code}`);
  }
}

/** MSG91 Flow API (DLT-registered templates). One flow id per template: MSG91_FLOW_<TEMPLATE>. */
export class Msg91SmsSender implements MessageSender {
  readonly channel = 'sms' as const;
  constructor(
    private authKey: string,
    private senderId: string | undefined,
    private flowFor: (template: string) => string | undefined,
    private fetchFn: typeof fetch = fetch,
  ) {}

  async send(m: OutgoingMessage): Promise<string> {
    const flow = this.flowFor(m.template ?? '');
    if (!flow) throw new PermanentSendError('msg91_flow_not_configured');
    const res = await this.fetchFn('https://control.msg91.com/api/v5/flow', {
      method: 'POST',
      headers: { authkey: this.authKey, 'Content-Type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({
        template_id: flow,
        short_url: '0',
        ...(this.senderId ? { sender: this.senderId } : {}),
        recipients: [{ mobiles: m.to.replace(/\D/g, ''), ...(m.vars ?? {}) }],
      }),
    });
    const body = await res.json().catch(() => ({}));
    if (res.ok && body?.type === 'success') return String(body.message ?? body.request_id ?? '');
    if (res.status === 429 || res.status >= 500) throw new Error(`msg91_${res.status}`);
    throw new PermanentSendError(`msg91_${res.status}`);
  }
}

/** Demo SMS: nothing is sent; allowlisted test numbers get a row in dev_message_log. */
export class MockSmsSender implements MessageSender {
  readonly channel = 'sms' as const;
  constructor(private dir: MessagingDirectory) {}

  async send(m: OutgoingMessage): Promise<string> {
    if (!(await this.dir.isTestNumber(m.to))) throw new PermanentSendError('demo_not_test_number');
    const id = `mock-${crypto.randomUUID()}`;
    await this.dir.logDev({ phone: m.to, channel: 'sms', template: m.template, body: m.text, providerId: id });
    return id;
  }
}

/**
 * Checks that an MSG91 auth key is accepted, without sending anything
 * (balance endpoint). The key goes in a header, and is never logged or returned.
 */
export async function checkMsg91Key(authKey: string, fetchFn: typeof fetch = fetch): Promise<{ ok: boolean; status: number }> {
  try {
    const res = await fetchFn('https://control.msg91.com/api/balance.php?type=4', {
      method: 'GET',
      headers: { authkey: authKey, accept: 'application/json' },
    });
    const text = (await res.text().catch(() => '')).toLowerCase();
    const refused = /error|authentication|invalid|unauthori[sz]ed|failure/.test(text);
    return { ok: res.ok && !refused, status: res.status };
  } catch {
    return { ok: false, status: 0 };
  }
}

/**
 * Demo SMS with MSG91 connected (MESSAGING_MODE=demo and MSG91_AUTH_KEY set):
 * test numbers only. The message is always written to dev_message_log (SMS
 * does not arrive without DLT, so the code can be read there). With a flow
 * for the template (MSG91_FLOW_<TEMPLATE>) it is also sent through MSG91;
 * without one, the auth key is checked instead. The outcome is a separate
 * dev_message_log row (template msg91_send / msg91_check). An MSG91 failure
 * never fails the demo send.
 */
export class DemoMsg91SmsSender implements MessageSender {
  readonly channel = 'sms' as const;
  constructor(
    private dir: MessagingDirectory,
    private real: MessageSender,
    private hasFlow: (template: string) => boolean,
    private checkKey: () => Promise<{ ok: boolean; status: number }>,
  ) {}

  async send(m: OutgoingMessage): Promise<string> {
    if (!(await this.dir.isTestNumber(m.to))) throw new PermanentSendError('demo_not_test_number');
    const id = `mock-${crypto.randomUUID()}`;
    await this.dir.logDev({ phone: m.to, channel: 'sms', template: m.template, body: m.text, providerId: id });
    let result: { template: string; body: string; providerId?: string };
    if (this.hasFlow(m.template ?? '')) {
      try {
        const requestId = await this.real.send(m);
        result = { template: 'msg91_send', body: `MSG91 send: accepted (request id ${requestId})`, providerId: requestId };
      } catch (err) {
        result = { template: 'msg91_send', body: `MSG91 send: refused (${err instanceof Error ? err.message : 'error'})` };
      }
    } else {
      const c = await this.checkKey();
      result = {
        template: 'msg91_check',
        body: `MSG91 key check: ${c.ok ? 'ok' : 'failed'} (HTTP ${c.status}); no flow for "${m.template ?? ''}", so nothing was sent`,
      };
    }
    await this.dir.logDev({ phone: m.to, channel: 'sms', ...result }).catch(() => {});
    log('info', 'messaging.msg91_demo', { template: m.template, result: result.template, ok: /accepted|: ok/.test(result.body) });
    return id;
  }
}

/** Demo WhatsApp: sends for real, but only to allowlisted test numbers, and logs what was meant. */
export class DemoGateSender implements MessageSender {
  readonly channel: Channel;
  constructor(private inner: MessageSender, private dir: MessagingDirectory) {
    this.channel = inner.channel;
  }

  async send(m: OutgoingMessage): Promise<string> {
    const allowed = this.channel === 'email'
      ? (await this.dir.isTestEmail?.(m.to)) === true
      : await this.dir.isTestNumber(m.to);
    if (!allowed) throw new PermanentSendError(this.channel === 'email' ? 'demo_not_test_email' : 'demo_not_test_number');
    const id = await this.inner.send(m);
    if (this.channel === 'whatsapp') {
      await this.dir.logDev({ phone: m.to, channel: 'whatsapp', template: m.template, body: m.text, providerId: id }).catch(() => {});
    }
    return id;
  }
}

/** Twilio Programmable SMS. For India, sender ids and DLT templates must be registered with Twilio first. */
export class TwilioSmsSender implements MessageSender {
  readonly channel = 'sms' as const;
  constructor(private accountSid: string, private authToken: string, private from: string) {}

  async send(m: OutgoingMessage): Promise<string> {
    const res = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${this.accountSid}/Messages.json`, {
      method: 'POST',
      headers: {
        Authorization: `Basic ${btoa(`${this.accountSid}:${this.authToken}`)}`,
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: new URLSearchParams({ To: m.to, From: this.from, Body: m.text }),
    });
    const body = await res.json().catch(() => ({}));
    if (res.ok) return String(body.sid ?? '');
    if (res.status === 400) throw new PermanentSendError(`twilio_${body.code ?? 400}`);
    throw new Error(`twilio_${res.status}`);
  }
}

/** Brevo transactional email (POST /v3/smtp/email). The API key goes in a header and is never logged. */
export class BrevoEmailSender implements MessageSender {
  readonly channel = 'email' as const;
  constructor(
    private apiKey: string,
    private sender: { email: string; name?: string },
    private replyTo?: string,
    private fetchFn: typeof fetch = fetch,
  ) {}

  async send(m: OutgoingMessage): Promise<string> {
    const res = await this.fetchFn('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': this.apiKey, 'Content-Type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({
        sender: { email: this.sender.email, ...(this.sender.name ? { name: this.sender.name } : {}) },
        to: [{ email: m.to }],
        subject: m.subject,
        htmlContent: m.html,
        textContent: m.text,
        ...(this.replyTo ? { replyTo: { email: this.replyTo } } : {}),
      }),
    });
    const body = await res.json().catch(() => ({}));
    if (res.ok) return String(body?.messageId ?? '');
    // Bad address or rejected content will not succeed on retry; key, quota
    // and outage problems might, once fixed.
    if (res.status === 400) throw new PermanentSendError(`brevo_${body?.code ?? 400}`);
    throw new Error(`brevo_${res.status}`);
  }
}

/** Resend transactional email. */
export class ResendEmailSender implements MessageSender {
  readonly channel = 'email' as const;
  constructor(private apiKey: string, private from: string) {}

  async send(m: OutgoingMessage): Promise<string> {
    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${this.apiKey}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: this.from, to: [m.to], subject: m.subject, text: m.text, html: m.html }),
    });
    const body = await res.json().catch(() => ({}));
    if (res.ok) return String(body.id ?? '');
    if (res.status === 400 || res.status === 422) throw new PermanentSendError(`resend_${res.status}`);
    throw new Error(`resend_${res.status}`);
  }
}

/**
 * Builds senders from whatever provider secrets are present. Demo mode needs
 * [dir]: SMS becomes the mock and WhatsApp only reaches test numbers (without
 * [dir], demo builds no phone senders, so those messages are skipped).
 */
export function sendersFromEnv(env: Env = denoEnv, dir?: MessagingDirectory): MessageSender[] {
  const out: MessageSender[] = [];
  const demo = messagingMode(env) === 'demo';

  const waToken = env('WHATSAPP_ACCESS_TOKEN');
  const waNumber = env('WHATSAPP_PHONE_NUMBER_ID');
  if (waToken && waNumber && channelEnabled('whatsapp', env)) {
    const wa = new WhatsAppSender(waToken, waNumber, (t) => whatsappTemplateFor(t, env));
    if (!demo) out.push(wa);
    else if (dir) out.push(new DemoGateSender(wa, dir));
  }

  const msg91 = env('MSG91_AUTH_KEY');
  const msg91Flow = (t: string) => t ? env(`MSG91_FLOW_${t.toUpperCase()}`) : undefined;
  if (!channelEnabled('sms', env)) {
    // SMS switched off (SMS_ENABLED): no sender, messages are skipped.
  } else if (demo) {
    if (dir && msg91) {
      const real = new Msg91SmsSender(msg91, env('MSG91_SENDER_ID'), msg91Flow);
      out.push(new DemoMsg91SmsSender(dir, real, (t) => !!msg91Flow(t), () => checkMsg91Key(msg91)));
    } else if (dir) out.push(new MockSmsSender(dir));
  } else {
    const sid = env('TWILIO_ACCOUNT_SID');
    const token = env('TWILIO_AUTH_TOKEN');
    const from = env('TWILIO_FROM_NUMBER');
    if (msg91) {
      out.push(new Msg91SmsSender(msg91, env('MSG91_SENDER_ID'), msg91Flow));
    } else if (sid && token && from) {
      out.push(new TwilioSmsSender(sid, token, from));
    }
  }

  // Email: Brevo when its key and sender are set, otherwise Resend. In email
  // demo mode (EMAIL_MODE, else MESSAGING_MODE; needs [dir]) only addresses
  // in messaging_test_emails get emails.
  let email: MessageSender | undefined;
  const brevoKey = env('BREVO_API_KEY');
  const brevoFrom = env('BREVO_SENDER_EMAIL');
  const key = env('RESEND_API_KEY');
  const emailFrom = env('EMAIL_FROM');
  if (brevoKey && brevoFrom) {
    email = new BrevoEmailSender(brevoKey, { email: brevoFrom, name: env('BREVO_SENDER_NAME') || undefined }, env('BREVO_REPLY_TO') || undefined);
  } else if (key && emailFrom) {
    email = new ResendEmailSender(key, emailFrom);
  }
  if (email) out.push(emailMode(env) === 'demo' && dir ? new DemoGateSender(email, dir) : email);
  return out;
}

/**
 * One dispatcher run: queue reminders and SMS fallbacks for WhatsApp messages
 * that the webhook reported failed or that were not delivered within 2
 * minutes, then send what is queued. A WhatsApp message that cannot be sent
 * is not retried: its SMS fallback (booking confirmed/cancelled; refunds
 * without an email) is queued at once.
 */
export async function dispatchCustomerMessages(
  deps: { db: Db; senders: MessageSender[]; whatsappWithoutOptIn?: boolean },
  limit = 50,
) {
  const reminders = await deps.db.rpc<number>('enqueue_booking_reminders');
  const fallbacksQueued = (await deps.db.rpc<number>('enqueue_whatsapp_fallbacks')) ?? 0;
  const claimed = await deps.db.rpc<ClaimedMessage[]>('claim_customer_messages', { p_limit: limit });
  const summary = { reminders_queued: reminders ?? 0, claimed: claimed.length, sent: 0, skipped: 0, failed: 0, retry: 0, fallbacks: fallbacksQueued };
  // WhatsApp -> SMS; SMS -> WhatsApp only for opted-in customers (or when
  // WHATSAPP_FALLBACK_WITHOUT_OPT_IN is on). The database decides per template.
  const fallBack = async (m: ClaimedMessage) => {
    if (m.channel === 'email') return;
    const queued = await deps.db.rpc<boolean>('queue_customer_message_fallback', {
      p_id: m.id,
      p_allow_whatsapp_without_opt_in: deps.whatsappWithoutOptIn === true,
    });
    if (queued) summary.fallbacks++;
  };
  for (const m of claimed) {
    const sender = deps.senders.find((s) => s.channel === m.channel);
    if (!sender) {
      await deps.db.rpc('complete_customer_message', { p_id: m.id, p_status: 'skipped', p_error: 'channel_not_configured' });
      summary.skipped++;
      await fallBack(m);
      continue;
    }
    try {
      const providerId = await sender.send(renderMessage(m));
      await deps.db.rpc('complete_customer_message', { p_id: m.id, p_status: 'sent', p_provider_message_id: providerId });
      summary.sent++;
    } catch (err) {
      const permanent = err instanceof PermanentSendError || m.channel === 'whatsapp';
      await deps.db.rpc('complete_customer_message', {
        p_id: m.id,
        // "failed" is retried by the database up to its attempt limit; permanent errors skip retries.
        p_status: permanent ? 'skipped' : 'failed',
        p_error: permanent ? `rejected:${err instanceof Error ? err.message : 'error'}` : 'transient_error',
      });
      if (permanent) summary.failed++;
      else summary.retry++;
      if (permanent) await fallBack(m);
    }
  }
  if (summary.claimed || summary.reminders_queued || summary.fallbacks) log('info', 'customer_messages.dispatched', summary);
  return summary;
}
