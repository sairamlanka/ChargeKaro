// Support tickets not accepted within 15 minutes (platform_settings.support
// .accept_sla_minutes): one email listing them, to SUPPORT_ESCALATION_TO
// (falls back to SECURITY_ALERT_EMAIL) with SUPPORT_ESCALATION_CC in copy.
// Each ticket is escalated once per stay in the queue; the database also
// sends an in-app notification to staff who can reassign tickets.
//
// Email provider: Brevo when BREVO_API_KEY + BREVO_SENDER_EMAIL are set
// (works today with the verified Gmail sender), otherwise Resend with
// RESEND_API_KEY + EMAIL_FROM (needs a verified domain; until then Resend only
// delivers to the Resend account owner's own address). With neither, tickets
// are still marked escalated ('no_provider') so the in-app alert goes out.
//
// Triggered every minute by pg_cron (public.run_support_escalations), only
// when something is due, with header x-cron-secret.

export interface EscalationTicket {
  id: string;
  reference: string;
  category: string;
  subject: string;
  created_at: string;
  queued_at: string;
  waiting_minutes: number;
  booking_reference: string | null;
  first_message: string | null;
}

export interface EscalationEmail {
  to: string[];
  cc: string[];
  subject: string;
  text: string;
  html: string;
}

export interface EscalationDeps {
  rpc<T = unknown>(fn: string, args?: Record<string, unknown>): Promise<T>;
  /** Null when no email provider is configured. Throws when sending fails. */
  send: ((m: EscalationEmail) => Promise<void>) | null;
  env: (name: string) => string | undefined;
}

const EMAIL = /^[^@\s<>"']+@[^@\s<>"']+\.[^@\s<>"']{2,}$/;

export function addressList(value: string | undefined): string[] {
  return [...new Set((value ?? '').split(/[,;\s]+/).map((s) => s.trim().toLowerCase()).filter((s) => EMAIL.test(s)))];
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

function ist(iso: string): string {
  return new Date(iso).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' });
}

export function buildEmail(tickets: EscalationTicket[], sla: number, adminUrl?: string): Omit<EscalationEmail, 'to' | 'cc'> {
  const n = tickets.length;
  const subject = n === 1
    ? `[ChargeKaro] Support ticket ${tickets[0].reference} not accepted in ${sla} minutes`
    : `[ChargeKaro] ${n} support tickets not accepted in ${sla} minutes`;
  const lines = tickets.map((t) =>
    `${t.reference} · ${t.category} · ${t.subject}\n  Waiting ${t.waiting_minutes} min (raised ${ist(t.created_at)} IST)` +
    (t.booking_reference ? `\n  Booking ${t.booking_reference}` : '') +
    (t.first_message ? `\n  "${t.first_message}"` : '')
  );
  const link = adminUrl ? `${adminUrl.replace(/\/+$/, '')}/#/support` : null;
  const text = [
    `${n === 1 ? 'This customer support ticket has' : 'These customer support tickets have'} not been accepted within ${sla} minutes:`,
    '',
    ...lines,
    '',
    link ? `Open the queue: ${link}` : 'Open the Admin app > Support to accept them.',
  ].join('\n');
  const rows = tickets.map((t) =>
    `<tr><td style="padding:6px 10px;border-bottom:1px solid #eee"><b>${esc(t.reference)}</b><br>${esc(t.category)}</td>` +
    `<td style="padding:6px 10px;border-bottom:1px solid #eee">${esc(t.subject)}` +
    (t.booking_reference ? `<br><small>Booking ${esc(t.booking_reference)}</small>` : '') +
    (t.first_message ? `<br><small style="color:#555">${esc(t.first_message)}</small>` : '') + `</td>` +
    `<td style="padding:6px 10px;border-bottom:1px solid #eee;white-space:nowrap">${t.waiting_minutes} min<br><small>${esc(ist(t.created_at))}</small></td></tr>`
  ).join('');
  const html = `<p>${n === 1 ? 'This customer support ticket has' : 'These customer support tickets have'} not been accepted within <b>${sla} minutes</b>.</p>` +
    `<table style="border-collapse:collapse;font-family:sans-serif;font-size:14px"><tr><th align="left">Ticket</th><th align="left">Subject</th><th align="left">Waiting</th></tr>${rows}</table>` +
    `<p>${link ? `<a href="${esc(link)}">Open the support queue</a>` : 'Open the Admin app &gt; Support to accept them.'}</p>`;
  return { subject, text, html };
}

export async function runEscalations(deps: EscalationDeps) {
  const claim = await deps.rpc<{ sla_minutes: number; tickets: EscalationTicket[] }>('support_claim_escalations');
  const tickets = claim?.tickets ?? [];
  if (tickets.length === 0) return { tickets: 0, outcome: 'nothing_due' };
  const ids = tickets.map((t) => t.id);

  const to = addressList(deps.env('SUPPORT_ESCALATION_TO') || deps.env('SECURITY_ALERT_EMAIL'));
  const cc = addressList(deps.env('SUPPORT_ESCALATION_CC')).filter((a) => !to.includes(a));
  let outcome: 'sent' | 'no_provider' | 'failed';
  let error: string | undefined;
  if (!deps.send || to.length === 0) {
    outcome = 'no_provider';
    error = !deps.send ? 'no_email_provider' : 'no_recipient';
  } else {
    try {
      await deps.send({ to, cc, ...buildEmail(tickets, claim.sla_minutes ?? 15, deps.env('ADMIN_APP_URL')) });
      outcome = 'sent';
    } catch (err) {
      outcome = 'failed';
      error = String(err).slice(0, 200);
    }
  }
  await deps.rpc('support_mark_escalated', { p_ids: ids, p_outcome: outcome });
  return { tickets: ids.length, outcome, error, to: to.length, cc: cc.length };
}

/** Brevo or Resend, with CC. Null when neither is configured. */
export function emailSender(env: (n: string) => string | undefined, fetchFn: typeof fetch = fetch): EscalationDeps['send'] {
  const brevoKey = env('BREVO_API_KEY');
  const brevoFrom = env('BREVO_SENDER_EMAIL');
  if (brevoKey && brevoFrom) {
    return async (m) => {
      const res = await fetchFn('https://api.brevo.com/v3/smtp/email', {
        method: 'POST',
        headers: { 'api-key': brevoKey, 'Content-Type': 'application/json', accept: 'application/json' },
        body: JSON.stringify({
          sender: { email: brevoFrom, name: 'ChargeKaro Support' },
          to: m.to.map((email) => ({ email })),
          ...(m.cc.length ? { cc: m.cc.map((email) => ({ email })) } : {}),
          subject: m.subject,
          htmlContent: m.html,
          textContent: m.text,
        }),
      });
      if (!res.ok) throw new Error(`brevo_${res.status}`);
    };
  }
  const resendKey = env('RESEND_API_KEY');
  const from = env('EMAIL_FROM');
  if (resendKey && from) {
    return async (m) => {
      const res = await fetchFn('https://api.resend.com/emails', {
        method: 'POST',
        headers: { Authorization: `Bearer ${resendKey}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ from, to: m.to, ...(m.cc.length ? { cc: m.cc } : {}), subject: m.subject, text: m.text, html: m.html }),
      });
      if (!res.ok) throw new Error(`resend_${res.status}`);
    };
  }
  return null;
}
