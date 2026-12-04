// Device integrity reports (Play Integrity + root detection), log only. See handler.ts.
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { requireUserId } from '../_shared/db.ts';
import { googleAccessToken } from '../_shared/fcm.ts';
import { withLogging } from '../_shared/log.ts';
import { clientIp, deviceId, rateLimit, recordEvent } from '../_shared/security.ts';
import { handleIntegrity, type IntegrityVerdict } from './handler.ts';

const PACKAGES: Record<string, string> = {
  retail: Deno.env.get('ANDROID_PACKAGE_RETAIL') ?? 'in.chargekaro.app',
  business: Deno.env.get('ANDROID_PACKAGE_BUSINESS') ?? 'in.chargekaro.business',
  admin: Deno.env.get('ANDROID_PACKAGE_ADMIN') ?? 'in.chargekaro.admin',
};

Deno.serve(withLogging('app-integrity', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const userId = await requireUserId(req);
    await rateLimit('app_integrity', userId, 20, 3600);
    const body = await readJson<Record<string, unknown>>(req);
    const sa = Deno.env.get('PLAY_INTEGRITY_SA_JSON') ?? Deno.env.get('FCM_SERVICE_ACCOUNT_JSON');
    const ip = clientIp(req);
    const device = deviceId(req, body);
    return json(await handleIntegrity(body, {
      packages: PACKAGES,
      decode: sa
        ? async (pkg, token) => {
          const access = await googleAccessToken(sa, 'https://www.googleapis.com/auth/playintegrity');
          const res = await fetch(`https://playintegrity.googleapis.com/v1/${pkg}:decodeIntegrityToken`, {
            method: 'POST',
            headers: { Authorization: `Bearer ${access}`, 'Content-Type': 'application/json' },
            body: JSON.stringify({ integrity_token: token }),
          });
          if (!res.ok) throw new Error(`decode_failed_${res.status}`);
          return ((await res.json()).tokenPayloadExternal ?? {}) as IntegrityVerdict;
        }
        : undefined,
      record: (e) => recordEvent({ ...e, userId, ip, device, app: typeof body.app === 'string' ? body.app.slice(0, 20) : null }),
    }));
  } catch (err) {
    return errorResponse(err);
  }
}));
