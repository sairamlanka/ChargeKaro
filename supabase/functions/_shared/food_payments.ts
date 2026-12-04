// Food pre-order payments: Razorpay order for a priced food checkout, payment
// verification, and refunds for rejected / auto-cancelled orders. Same trust
// rules as booking payments (payments.ts): the amount comes from the
// database, a client-reported success is never trusted (signature checked and
// the payment re-fetched), and recording is idempotent per checkout.

import type { Db } from './db.ts';
import { HttpError } from './http.ts';
import { log } from './log.ts';
import { GatewayError, type PaymentGateway, type RazorpayPayment, verifyPaymentSignature } from './razorpay.ts';

const ORDER_ID = /^order_[A-Za-z0-9]{6,40}$/;
const PAYMENT_ID = /^pay_[A-Za-z0-9]{6,40}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

interface PreparedFoodPayment {
  checkout_id: string;
  amount_paise: number;
  currency: string;
  receipt: string;
  restaurant_name: string;
  existing_gateway_order_id: string | null;
  expires_at: string;
}

export async function createFoodOrder(deps: { db: Db; gateway: PaymentGateway }, userId: string, checkoutId: unknown) {
  if (typeof checkoutId !== 'string' || !UUID.test(checkoutId)) throw new HttpError(400, 'invalid_checkout_id');
  const p = await deps.db.rpc<PreparedFoodPayment>('prepare_food_payment', { p_checkout_id: checkoutId, p_customer_id: userId });
  const response = (orderId: string) => ({
    order_id: orderId,
    key_id: deps.gateway.keyId,
    amount_paise: p.amount_paise,
    currency: p.currency,
    checkout_id: checkoutId,
    restaurant_name: p.restaurant_name,
    expires_at: p.expires_at,
  });
  if (p.existing_gateway_order_id) return response(p.existing_gateway_order_id);
  const order = await deps.gateway.createOrder({
    amount: p.amount_paise,
    currency: p.currency,
    receipt: p.receipt,
    notes: { food_checkout_id: checkoutId },
  });
  if (order.amount !== p.amount_paise || order.currency !== p.currency) {
    log('error', 'food_payment.order_amount_mismatch', { checkout_id: checkoutId, order_id: order.id });
    throw new HttpError(502, 'gateway_mismatch', 'Payment could not be started. Please try again.');
  }
  await deps.db.rpc('record_food_payment_order', { p_checkout_id: checkoutId, p_gateway_order_id: order.id });
  log('info', 'food_payment.order_created', { checkout_id: checkoutId, order_id: order.id });
  return response(order.id);
}

/** Records a Razorpay payment against a food checkout. Throws payment_order_not_found for other orders. */
export function recordFoodPayment(db: Db, p: RazorpayPayment) {
  const status = p.status === 'captured' || p.status === 'refunded'
    ? 'captured'
    : p.status === 'failed'
    ? 'failed'
    : 'pending';
  return db.rpc<{ result: string; food_order_id?: string; checkout_id: string }>('record_food_gateway_payment', {
    p_gateway_order_id: p.order_id,
    p_gateway_payment_id: p.id,
    p_amount_paise: p.amount,
    p_currency: p.currency,
    p_status: status,
    p_error_description: p.error_description ?? null,
  });
}

export async function verifyFoodPayment(
  deps: { db: Db; gateway: PaymentGateway; keySecret: string },
  userId: string,
  body: { razorpay_order_id?: unknown; razorpay_payment_id?: unknown; razorpay_signature?: unknown },
) {
  const orderId = body.razorpay_order_id;
  const paymentId = body.razorpay_payment_id;
  const signature = body.razorpay_signature;
  if (typeof orderId !== 'string' || !ORDER_ID.test(orderId) || typeof paymentId !== 'string' || !PAYMENT_ID.test(paymentId) ||
    typeof signature !== 'string') {
    throw new HttpError(400, 'invalid_request');
  }
  const owner = await deps.db.rpc<{ checkout_id: string; customer_id: string } | null>('food_payment_owner', {
    p_gateway_order_id: orderId,
  });
  if (!owner || owner.customer_id !== userId) throw new HttpError(404, 'payment_order_not_found');
  if (!(await verifyPaymentSignature(orderId, paymentId, signature, deps.keySecret))) {
    log('warn', 'food_payment.invalid_signature', { order_id: orderId, payment_id: paymentId });
    throw new HttpError(400, 'invalid_signature', 'Payment could not be verified');
  }
  const payment = await deps.gateway.fetchPayment(paymentId);
  if (payment.order_id !== orderId) throw new HttpError(400, 'invalid_request', 'Payment does not belong to this order');
  const res = await recordFoodPayment(deps.db, payment);
  log('info', 'food_payment.verified', { order_id: orderId, payment_id: paymentId, result: res.result });
  return { checkout_id: owner.checkout_id, food_order_id: res.food_order_id ?? null, result: res.result };
}

// ---------------------------------------------------------------------------
// Refund worker (called from process-refunds)
// ---------------------------------------------------------------------------

interface ClaimedFoodRefund {
  food_order_id: string;
  gateway_payment_id: string;
  amount_paise: number;
  order_no: string;
}

export async function processFoodRefunds(deps: { db: Db; gateway: PaymentGateway }, limit = 20) {
  const claimed = await deps.db.rpc<ClaimedFoodRefund[]>('claim_food_refunds', { p_limit: limit });
  const summary = { claimed: claimed.length, submitted: 0, failed: 0, retry_later: 0 };
  for (const r of claimed) {
    try {
      // A previous attempt may have reached Razorpay before crashing: reuse it.
      const existing = (await deps.gateway.listRefunds(r.gateway_payment_id)).find((x) =>
        !Array.isArray(x.notes) && x.notes?.food_order_id === r.food_order_id
      );
      const refund = existing ?? await deps.gateway.createRefund(r.gateway_payment_id, {
        amount: r.amount_paise,
        receipt: `food_${r.food_order_id.replaceAll('-', '')}`.slice(0, 40),
        notes: { food_order_id: r.food_order_id, order_no: r.order_no },
      });
      await deps.db.rpc('record_food_refund_result', {
        p_food_order_id: r.food_order_id,
        p_gateway_refund_id: refund.id,
        p_status: refund.status === 'processed' ? 'processed' : refund.status === 'failed' ? 'failed' : 'processing',
        p_reason: refund.status === 'failed' ? 'Gateway reported refund failure' : null,
      });
      summary.submitted++;
    } catch (err) {
      const permanent = err instanceof GatewayError && err.status >= 400 && err.status < 500;
      const message = err instanceof GatewayError ? `${err.code}: ${err.message}` : err instanceof Error ? err.message : String(err);
      if (permanent) {
        await deps.db.rpc('record_food_refund_result', {
          p_food_order_id: r.food_order_id,
          p_gateway_refund_id: null,
          p_status: 'failed',
          p_reason: message.slice(0, 500),
        });
        summary.failed++;
      } else {
        // Network / 5xx: stays 'processing'; claim_food_refunds offers it again after 10 minutes.
        log('warn', 'food_refund.retry_later', { food_order_id: r.food_order_id, error: message });
        summary.retry_later++;
      }
    }
  }
  return summary;
}

/** Webhook refund events for food refunds (notes.food_order_id). Returns false when not a food refund. */
export async function recordFoodRefundEvent(
  db: Db,
  event: string,
  r: { id: string; notes?: Record<string, string> | [] },
): Promise<boolean> {
  const notes = Array.isArray(r.notes) ? {} : (r.notes ?? {});
  const id = typeof notes.food_order_id === 'string' && UUID.test(notes.food_order_id) ? notes.food_order_id : null;
  if (!id) return false;
  await db.rpc('record_food_refund_result', {
    p_food_order_id: id,
    p_gateway_refund_id: r.id,
    p_status: event === 'refund.processed' ? 'processed' : event === 'refund.failed' ? 'failed' : 'processing',
    p_reason: event === 'refund.failed' ? 'Gateway reported refund failure' : null,
  });
  return true;
}
