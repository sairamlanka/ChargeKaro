// Food pre-order payments, with the customer's JWT:
//   POST { action: 'create', checkout_id }  -> Razorpay order for the priced cart
//   POST { action: 'verify', razorpay_order_id, razorpay_payment_id, razorpay_signature }
// The amount comes from the database. The razorpay-webhook records the same
// payment independently, so either path is enough.
import { corsHeaders, errorResponse, HttpError, json, readJson } from '../_shared/http.ts';
import { requireUserId, serviceDb } from '../_shared/db.ts';
import { requireEnv } from '../_shared/env.ts';
import { GatewayError, RazorpayClient } from '../_shared/razorpay.ts';
import { createFoodOrder, verifyFoodPayment } from '../_shared/food_payments.ts';
import { log, withLogging } from '../_shared/log.ts';
import { checkReplay, clientIp, deviceId, rateLimit, recordEvent } from '../_shared/security.ts';

Deno.serve(withLogging('food-payments', async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
    const userId = await requireUserId(req);
    const body = await readJson<Record<string, unknown>>(req);
    const action = body.action;
    if (action !== 'create' && action !== 'verify') throw new HttpError(400, 'invalid_action');
    await checkReplay(req, `food_payments.${action}`, { userId });
    await rateLimit('payments_user', userId, 30, 600, { userId, ip: clientIp(req), device: deviceId(req), app: 'retail' });
    const keySecret = requireEnv('RAZORPAY_KEY_SECRET');
    const gateway = new RazorpayClient(requireEnv('RAZORPAY_KEY_ID'), keySecret);
    const db = serviceDb();
    if (action === 'create') return json(await createFoodOrder({ db, gateway }, userId, body.checkout_id));
    return json(await verifyFoodPayment({ db, gateway, keySecret }, userId, body));
  } catch (err) {
    if (err instanceof GatewayError) {
      log('error', 'food_payment.gateway_error', { status: err.status, code: err.code });
      return json({ error: 'payment_gateway_unavailable', message: 'Payment is not available right now. Please try again.' }, 502);
    }
    if (err instanceof HttpError && ['invalid_signature', 'amount_mismatch', 'gateway_mismatch'].includes(err.code)) {
      await recordEvent({
        kind: `payment.${err.code}`, severity: 'critical', ip: clientIp(req), device: deviceId(req), app: 'retail',
        details: { fn: 'food-payments' }, action: 'blocked',
      });
    }
    if (!(err instanceof HttpError)) log('error', 'food_payment.failed', { error: String(err) });
    return errorResponse(err);
  }
}));
