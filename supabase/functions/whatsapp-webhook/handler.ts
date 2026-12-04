// Meta WhatsApp Cloud API webhook.
//   GET  ?hub.mode=subscribe&hub.verify_token=...&hub.challenge=...  -> challenge (WHATSAPP_WEBHOOK_VERIFY_TOKEN)
//   POST delivery reports, signed with X-Hub-Signature-256 = sha256=HMAC(app secret, raw body)
// Each status (sent, delivered, read, failed) is stored on the customer
// message or sign-in code with that WhatsApp message id. A failed sign-in
// code is sent again by SMS straight away. Unsigned or wrongly signed
// requests are refused; without WHATSAPP_APP_SECRET every POST is refused.
import { timingSafeEqual } from '../_shared/http.ts';
import { log } from '../_shared/log.ts';

export interface WebhookDeps {
  verifyToken?: string;
  appSecret?: string;
  recordStatus(messageId: string, status: string, error: string | null): Promise<{ otp_id?: string | null }>;
  /** Sends a sign-in code by SMS after WhatsApp reported it failed. */
  otpSmsFallback(otpId: string): Promise<void>;
}

export interface WaStatus {
  id: string;
  status: string;
  error: string | null;
}

export async function hmacSha256Hex(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(body)));
  return Array.from(sig, (b) => b.toString(16).padStart(2, '0')).join('');
}

/** Checks X-Hub-Signature-256 in constant time. */
export async function signatureValid(rawBody: string, header: string | null, appSecret: string | undefined): Promise<boolean> {
  if (!appSecret || !header?.startsWith('sha256=')) return false;
  return timingSafeEqual(header.slice(7).toLowerCase(), await hmacSha256Hex(appSecret, rawBody));
}

/** All message statuses in a webhook payload. */
export function statusesFrom(payload: unknown): WaStatus[] {
  const out: WaStatus[] = [];
  // deno-lint-ignore no-explicit-any
  const entries = (payload as any)?.entry;
  if (!Array.isArray(entries)) return out;
  for (const entry of entries) {
    for (const change of Array.isArray(entry?.changes) ? entry.changes : []) {
      for (const s of Array.isArray(change?.value?.statuses) ? change.value.statuses : []) {
        if (typeof s?.id !== 'string' || typeof s?.status !== 'string') continue;
        const e = Array.isArray(s.errors) ? s.errors[0] : null;
        out.push({ id: s.id, status: s.status, error: e ? `${e.code ?? ''} ${e.title ?? ''}`.trim().slice(0, 200) : null });
      }
    }
  }
  return out;
}

export async function handleWebhook(req: Request, deps: WebhookDeps): Promise<Response> {
  if (req.method === 'GET') {
    const q = new URL(req.url).searchParams;
    const token = q.get('hub.verify_token') ?? '';
    if (q.get('hub.mode') === 'subscribe' && deps.verifyToken && timingSafeEqual(token, deps.verifyToken)) {
      return new Response(q.get('hub.challenge') ?? '', { status: 200, headers: { 'Content-Type': 'text/plain' } });
    }
    return new Response('forbidden', { status: 403 });
  }
  if (req.method !== 'POST') return new Response('method not allowed', { status: 405 });

  const raw = await req.text();
  if (!(await signatureValid(raw, req.headers.get('x-hub-signature-256'), deps.appSecret))) {
    log('warn', 'whatsapp_webhook.bad_signature', { configured: !!deps.appSecret });
    return new Response(JSON.stringify({ error: 'invalid_signature' }), { status: 401, headers: { 'Content-Type': 'application/json' } });
  }
  let payload: unknown;
  try {
    payload = JSON.parse(raw);
  } catch {
    return new Response(JSON.stringify({ error: 'invalid_json' }), { status: 400, headers: { 'Content-Type': 'application/json' } });
  }
  const statuses = statusesFrom(payload);
  let updated = 0;
  for (const s of statuses) {
    try {
      const r = await deps.recordStatus(s.id, s.status, s.error);
      updated++;
      if (s.status === 'failed' && r?.otp_id) {
        await deps.otpSmsFallback(r.otp_id).catch((err) =>
          log('warn', 'whatsapp_webhook.otp_sms_fallback_failed', { error: err instanceof Error ? err.message : 'error' })
        );
      }
    } catch (err) {
      log('error', 'whatsapp_webhook.record_failed', { status: s.status, error: err instanceof Error ? err.message : 'error' });
    }
  }
  // Always 200 for a valid signature so Meta does not keep retrying.
  return new Response(JSON.stringify({ ok: true, statuses: statuses.length, updated }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
}
