// POST { query, near? } from the Retail App (guests included; the publishable
// key is enough). Returns place candidates from Photon, a free OpenStreetMap
// geocoder; `near` ({latitude, longitude}) ranks places close to it first.
// PHOTON_URL points at a self-hosted Photon instead of the public server.
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { defaultPhotonUrl, geocodeArea, PlaceCache, reverseArea } from '../_shared/geocode.ts';
import { log, withLogging } from '../_shared/log.ts';
import { clientIp, rateLimit, requireNotBlocked } from '../_shared/security.ts';

// Kept while this function instance stays warm, so a place many customers
// type ("gachibowli") is answered without calling Photon again.
const cache = new PlaceCache();

Deno.serve(withLogging('geocode-area', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    // Scraping limits: blocked IPs are refused; 60 calls a minute per IP.
    const ip = clientIp(req);
    await requireNotBlocked({ ip });
    await rateLimit('geocode_area', ip, 60, 60, { ip, app: 'retail', details: { fn: 'geocode-area' } });
    const body = await readJson<{
      query?: unknown;
      near?: { latitude?: unknown; longitude?: unknown };
      reverse?: { latitude?: unknown; longitude?: unknown };
    }>(req);
    // { reverse: {latitude, longitude} }: the area name of a spot (Near Me).
    if (body.reverse) {
      const key = `rev:${Number(body.reverse.latitude).toFixed(3)},${Number(body.reverse.longitude).toFixed(3)}`;
      const hit = cache.get(key);
      if (hit) return json(hit);
      const result = await reverseArea(body.reverse.latitude, body.reverse.longitude, Deno.env.get('PHOTON_URL') || defaultPhotonUrl);
      // deno-lint-ignore no-explicit-any
      cache.set(key, result as any);
      return json(result);
    }
    const near = body.near ? { latitude: Number(body.near.latitude), longitude: Number(body.near.longitude) } : undefined;
    const key = PlaceCache.key(body.query, near);
    const hit = cache.get(key);
    if (hit) return json(hit);
    const result = await geocodeArea(body.query, Deno.env.get('PHOTON_URL') || defaultPhotonUrl, undefined, near);
    cache.set(key, result);
    return json(result);
  } catch (err) {
    if (!(err instanceof HttpError)) log('error', 'geocode.failed', { error: String(err) });
    return errorResponse(err);
  }
}));
