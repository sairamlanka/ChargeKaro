// Place search through Photon, a free OpenStreetMap geocoder
// (https://photon.komoot.io, or a self-hosted copy via PHOTON_URL). No key is
// needed. The app merges these results with the search_areas RPC, which works
// without any provider.

import { HttpError } from './http.ts';

export interface AreaResult {
  label: string;
  secondary: string;
  latitude: number;
  longitude: number;
  source: 'osm';
  precise: boolean;
}

type Fetch = (url: string, init?: RequestInit) => Promise<Response>;

export const defaultPhotonUrl = 'https://photon.komoot.io';

// Results are limited to India, the service area (same bounds as the RPCs).
const indiaBbox = '68.0,6.0,97.5,37.6';

// Kinds of OSM object that are an exact spot rather than an area.
const preciseTypes = new Set(['house', 'street']);

// Whole towns and cities. A trip is usually typed as a city name, so a city
// whose name starts with the query comes before roads and shops that only
// share the name ("Vijayawada" the city, not "Vijayawada Highway" in
// Hyderabad).
const settlementTypes = new Set(['city', 'county', 'state']);

export async function geocodeArea(
  query: unknown,
  baseUrl: string = defaultPhotonUrl,
  fetchFn: Fetch = (u, i) => fetch(u, i),
  near?: { latitude: number; longitude: number },
): Promise<{ results: AreaResult[] }> {
  const q = typeof query === 'string' ? query.trim() : '';
  if (q.length < 2 || q.length > 120) throw new HttpError(422, 'query_too_short', 'Type 2 to 120 characters');

  const url = new URL('/api/', baseUrl);
  url.searchParams.set('q', q);
  url.searchParams.set('limit', '8');
  url.searchParams.set('bbox', indiaBbox);
  if (near && Number.isFinite(near.latitude) && Number.isFinite(near.longitude)) {
    url.searchParams.set('lat', String(near.latitude));
    url.searchParams.set('lon', String(near.longitude));
    // A gentle, regional bias: Photon's default (zoom 16, scale 0.2) ranks a
    // street near the other end of the trip above a whole city 300 km away.
    url.searchParams.set('zoom', '8');
    url.searchParams.set('location_bias_scale', '0.6');
  }
  let res: Response;
  try {
    // The public Photon server asks callers to identify themselves.
    res = await fetchFn(url.toString(), { headers: { 'User-Agent': 'ChargeKaro/1.0 (EV charging slot booking)' } });
  } catch {
    throw new HttpError(502, 'geocoding_unavailable', 'Place search is temporarily unavailable');
  }
  if (!res.ok) throw new HttpError(502, 'geocoding_unavailable', 'Place search is temporarily unavailable');
  // deno-lint-ignore no-explicit-any
  const body: any = await res.json().catch(() => null);
  if (!body || !Array.isArray(body.features)) throw new HttpError(502, 'geocoding_unavailable', 'Place search is temporarily unavailable');

  const ql = q.toLowerCase();
  const isTown = (f: { properties?: { type?: unknown; name?: unknown } }) =>
    settlementTypes.has(String(f?.properties?.type)) && String(f?.properties?.name ?? '').toLowerCase().startsWith(ql);
  // Stable: towns matching the query first, then Photon's own order.
  const features = [...body.features.filter(isTown), ...body.features.filter((f: unknown) => !isTown(f as never))];
  const seen = new Set<string>();
  const results: AreaResult[] = [];
  for (const f of features) {
    const p = f?.properties ?? {};
    if (p.countrycode && String(p.countrycode).toUpperCase() !== 'IN') continue;
    const [lng, lat] = Array.isArray(f?.geometry?.coordinates) ? f.geometry.coordinates.map(Number) : [NaN, NaN];
    if (!Number.isFinite(lat) || !Number.isFinite(lng)) continue;
    const street = [p.housenumber, p.street].filter(Boolean).join(' ');
    const label = String(p.name ?? (street || p.city || p.district || p.county || q));
    const secondary = [street !== label ? street : null, p.district, p.city, p.state, p.postcode]
      .filter((s) => s && s !== label)
      .filter((s, i, a) => a.indexOf(s) === i)
      .join(', ');
    const key = `${label.toLowerCase()}|${secondary.toLowerCase()}`;
    if (seen.has(key)) continue;
    seen.add(key);
    results.push({ label, secondary, latitude: lat, longitude: lng, source: 'osm', precise: preciseTypes.has(String(p.type)) });
    if (results.length === 6) break;
  }
  return { results };
}

/**
 * Area name for a spot ("LB Nagar, Hyderabad") through Photon's reverse
 * lookup; null outside India or when nothing useful is known. Used by Near Me
 * to show where the search is centred.
 */
export async function reverseArea(
  latitude: unknown,
  longitude: unknown,
  baseUrl: string = defaultPhotonUrl,
  fetchFn: Fetch = (u, i) => fetch(u, i),
): Promise<{ label: string | null }> {
  const lat = Number(latitude);
  const lng = Number(longitude);
  if (!Number.isFinite(lat) || !Number.isFinite(lng) || lat < 6 || lat > 37.6 || lng < 68 || lng > 97.5) {
    throw new HttpError(422, 'invalid_location', 'A location in India is required');
  }
  const url = new URL('/reverse', baseUrl);
  url.searchParams.set('lat', lat.toFixed(5));
  url.searchParams.set('lon', lng.toFixed(5));
  url.searchParams.set('limit', '1');
  let res: Response;
  try {
    res = await fetchFn(url.toString(), { headers: { 'User-Agent': 'ChargeKaro/1.0 (EV charging slot booking)' } });
  } catch {
    throw new HttpError(502, 'geocoding_unavailable', 'Place search is temporarily unavailable');
  }
  if (!res.ok) throw new HttpError(502, 'geocoding_unavailable', 'Place search is temporarily unavailable');
  // deno-lint-ignore no-explicit-any
  const body: any = await res.json().catch(() => null);
  const p = body?.features?.[0]?.properties;
  if (!p || (p.countrycode && String(p.countrycode).toUpperCase() !== 'IN')) return { label: null };
  // Neighbourhood first, then the city: "LB Nagar, Hyderabad".
  const area = p.locality ?? p.district ?? p.suburb ?? p.name ?? null;
  const city = p.city ?? p.county ?? p.state ?? null;
  const parts = [area, city].filter((x, i, a) => x && a.indexOf(x) === i);
  return { label: parts.length ? parts.join(', ') : null };
}

/** Recent answers by query (and `near`, to about 10 km), oldest dropped first. */
export class PlaceCache {
  constructor(private readonly maxEntries = 500, private readonly ttlMs = 6 * 60 * 60 * 1000, private readonly now = () => Date.now()) {}

  private readonly entries = new Map<string, { at: number; value: { results: AreaResult[] } }>();

  static key(query: unknown, near?: { latitude: number; longitude: number }): string {
    const q = typeof query === 'string' ? query.trim().toLowerCase() : '';
    const n = near && Number.isFinite(near.latitude) && Number.isFinite(near.longitude)
      ? `${near.latitude.toFixed(1)},${near.longitude.toFixed(1)}`
      : '';
    return `${q}|${n}`;
  }

  get(key: string): { results: AreaResult[] } | undefined {
    const e = this.entries.get(key);
    if (!e) return undefined;
    if (this.now() - e.at > this.ttlMs) {
      this.entries.delete(key);
      return undefined;
    }
    return e.value;
  }

  set(key: string, value: { results: AreaResult[] }): void {
    this.entries.delete(key);
    this.entries.set(key, { at: this.now(), value });
    while (this.entries.size > this.maxEntries) this.entries.delete(this.entries.keys().next().value!);
  }
}
