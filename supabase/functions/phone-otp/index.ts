// Customer app phone sign-in with codes sent by WhatsApp (Meta Cloud API) or
// SMS (MSG91). Callers are not signed in yet (verify_jwt off). See handler.ts.
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { withLogging } from '../_shared/log.ts';
import { withOtpGuard } from '../_shared/security.ts';
import { otpDeps } from '../_shared/phone_otp_store.ts';
import { handle } from './handler.ts';

Deno.serve(withLogging('phone-otp', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const body = await readJson<Record<string, unknown>>(req);
    return await withOtpGuard('phone', async (req, body) => {
      try {
        return json(await handle(body, otpDeps(req, body)));
      } catch (err) {
        return errorResponse(err);
      }
    })(req, body);
  } catch (err) {
    return errorResponse(err);
  }
}));
