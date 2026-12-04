// Live connector availability for one station.
//
// RELAY_MODE (function secret):
//   demo (default)  answers from our own database (the station's points and
//                   their manual status), marked source "demo". Nothing leaves
//                   Supabase. Use this until the relay server exists.
//   live            asks the partner charger network through the static-IP
//                   relay (relay/ in this repo, e.g. AWS Lightsail Mumbai).
//                   Requests are signed: x-ck-ts + x-ck-nonce +
//                   x-ck-signature = hex HMAC-SHA256(RELAY_SECRET, ts.nonce.body).
//                   STATION_PARTNERS_JSON maps our station id to
//                   {"partner": "<name in the relay>", "location_id": "<their id>"}.
// Any relay failure falls back to the demo answer (source "fallback").

export interface ConnectorStatus {
  point_id: string | null;
  point_code: string | null;
  connector_type: string;
  max_power_kw: number | null;
  status: 'available' | 'in_use' | 'unavailable' | 'unknown';
}

export interface Availability {
  station_id: string;
  source: 'demo' | 'relay' | 'fallback';
  checked_at: string;
  connectors: ConnectorStatus[];
}

export interface AvailabilityDeps {
  mode: 'demo' | 'live';
  station(id: string): Promise<Record<string, unknown> | null>;
  partnerFor(id: string): { partner: string; location_id: string } | null;
  relay?: (partner: string, path: string) => Promise<unknown>;
  now?: () => Date;
}

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function fromStation(s: Record<string, unknown>): ConnectorStatus[] {
  const points = Array.isArray(s.points_detail) ? s.points_detail as Record<string, unknown>[] : [];
  const out: ConnectorStatus[] = [];
  for (const p of points) {
    const op = String(p.operational_status ?? '');
    const status: ConnectorStatus['status'] = op === 'available' ? 'available' : op === 'in_use' ? 'in_use' : op ? 'unavailable' : 'unknown';
    const connectors = Array.isArray(p.connectors) ? p.connectors as Record<string, unknown>[] : [];
    for (const c of connectors) {
      out.push({
        point_id: typeof p.id === 'string' ? p.id : null,
        point_code: typeof p.code === 'string' ? p.code : null,
        connector_type: String(c.type ?? 'other'),
        max_power_kw: typeof c.max_power_kw === 'number' ? c.max_power_kw : null,
        status,
      });
    }
  }
  return out;
}

/** Maps a partner (OCPI-like) answer to our shape. Unknown shapes give an empty list. */
export function fromPartner(body: unknown): ConnectorStatus[] {
  const evses = (body as { evses?: unknown })?.evses;
  if (!Array.isArray(evses)) return [];
  const out: ConnectorStatus[] = [];
  for (const e of evses.slice(0, 100) as Record<string, unknown>[]) {
    const st = String(e.status ?? '').toUpperCase();
    const status: ConnectorStatus['status'] = st === 'AVAILABLE' ? 'available' : st === 'CHARGING' || st === 'BLOCKED' || st === 'RESERVED'
      ? 'in_use'
      : st ? 'unavailable' : 'unknown';
    const conns = Array.isArray(e.connectors) ? e.connectors as Record<string, unknown>[] : [{}];
    for (const c of conns.slice(0, 10)) {
      out.push({
        point_id: null,
        point_code: typeof e.evse_id === 'string' ? e.evse_id.slice(0, 60) : null,
        connector_type: String(c.standard ?? 'other').toLowerCase().slice(0, 30),
        max_power_kw: typeof c.max_electric_power === 'number' ? Math.round(c.max_electric_power / 100) / 10 : null,
        status,
      });
    }
  }
  return out;
}

export async function handleAvailability(body: Record<string, unknown>, deps: AvailabilityDeps): Promise<Availability> {
  const id = body.station_id;
  if (typeof id !== 'string' || !uuid.test(id)) throw Object.assign(new Error('invalid_station'), { status: 422 });
  const station = await deps.station(id);
  if (!station) throw Object.assign(new Error('station_not_found'), { status: 404 });
  const checked_at = (deps.now?.() ?? new Date()).toISOString();
  const demo: Availability = { station_id: id, source: 'demo', checked_at, connectors: fromStation(station) };
  if (deps.mode !== 'live' || !deps.relay) return demo;
  const partner = deps.partnerFor(id);
  if (!partner) return demo;
  try {
    const answer = await deps.relay(partner.partner, `/locations/${encodeURIComponent(partner.location_id)}`);
    const connectors = fromPartner(answer);
    if (connectors.length === 0) return { ...demo, source: 'fallback' };
    return { station_id: id, source: 'relay', checked_at, connectors };
  } catch {
    return { ...demo, source: 'fallback' };
  }
}

/** Signature the relay checks: hex HMAC-SHA256(secret, `${ts}.${nonce}.${body}`). */
export async function signRelay(secret: string, ts: string, nonce: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`${ts}.${nonce}.${body}`)));
  return Array.from(sig, (b) => b.toString(16).padStart(2, '0')).join('');
}
