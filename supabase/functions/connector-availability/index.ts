// Connector availability for a station (guests included). Demo mode until the
// static-IP relay is deployed. See handler.ts and relay/README.md.
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { serviceDb } from '../_shared/db.ts';
import { log, withLogging } from '../_shared/log.ts';
import { clientIp, rateLimit, requireNotBlocked } from '../_shared/security.ts';
import { handleAvailability, signRelay } from './handler.ts';

function partners(): Record<string, { partner: string; location_id: string }> {
  try {
    return JSON.parse(Deno.env.get('STATION_PARTNERS_JSON') ?? '{}');
  } catch {
    log('error', 'connector_availability.bad_partner_map', {});
    return {};
  }
}

Deno.serve(withLogging('connector-availability', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const ip = clientIp(req);
    await requireNotBlocked({ ip });
    await rateLimit('connector_availability', ip, 60, 60, { ip, app: 'retail' });
    const body = await readJson<Record<string, unknown>>(req);
    const db = serviceDb();
    const relayUrl = Deno.env.get('RELAY_URL');
    const relaySecret = Deno.env.get('RELAY_SECRET');
    const live = Deno.env.get('RELAY_MODE') === 'live' && !!relayUrl && !!relaySecret;
    const map = partners();
    return json(await handleAvailability(body, {
      mode: live ? 'live' : 'demo',
      async station(id) {
        try {
          const s = await db.rpc<Record<string, unknown> | null>('get_public_station', { p_station_id: id, p_latitude: null, p_longitude: null });
          return s && s.public !== false ? s : null;
        } catch {
          return null;
        }
      },
      partnerFor: (id) => map[id] ?? null,
      relay: live
        ? async (partner, path) => {
          const payload = JSON.stringify({ partner, method: 'GET', path });
          const ts = String(Date.now());
          const nonce = crypto.randomUUID().replaceAll('-', '');
          const res = await fetch(`${relayUrl!.replace(/\/+$/, '')}/v1/forward`, {
            method: 'POST',
            headers: {
              'Content-Type': 'application/json',
              'x-ck-ts': ts,
              'x-ck-nonce': nonce,
              'x-ck-signature': await signRelay(relaySecret!, ts, nonce, payload),
            },
            body: payload,
            signal: AbortSignal.timeout(4000),
          });
          if (!res.ok) throw new Error(`relay_${res.status}`);
          return (await res.json()).body;
        }
        : undefined,
    }));
  } catch (err) {
    const e = err as { status?: number; message?: string };
    if (!(err instanceof HttpError) && e.status) return json({ error: e.message, message: e.message }, e.status);
    return errorResponse(err);
  }
}));
