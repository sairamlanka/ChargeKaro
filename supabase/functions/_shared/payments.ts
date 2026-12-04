// Booking payment handlers (booking fee, plus the prepaid charging bill for
// walk-ins, split to the station's business with Razorpay Route). Pure functions over injected ports (Db,
// PaymentGateway) so the full flow is unit-tested without network access.
//
// Trust rules
//   * The amount always comes from the database (set when the hold was made).
//   * A client-reported success is never trusted: the checkout signature is
//     verified AND the payment is re-fetched from Razorpay before recording.
//   * Webhooks are verified with the webhook secret and de-duplicated by
//     event id; recording functions are idempotent per gateway payment id.

import type { Db } from './db.ts';
import { HttpError } from './http.ts';
import { log } from './log.ts';
import {
  GatewayError,
  type PaymentGateway,
  type RazorpayPayment,
  type RouteGateway,
  verifyPaymentSignature,
  verifyWebhookSignature,
} from './razorpay.ts';
import { recordFoodPayment, recordFoodRefundEvent } from './food_payments.ts';

const ORDER_ID = /^order_[A-Za-z0-9]{6,40}$/;
const PAYMENT_ID = /^pay_[A-Za-z0-9]{6,40}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

interface PreparedOrder {
  booking_id: string;
  amount_paise: number;
  currency: string;
  receipt: string;
  hold_expires_at: string;
  existing_gateway_order_id: string | null;
  booking_fee_paise?: number;
  charge_amount_paise?: number;
  /** Route: the business's linked account and its share, held until charging is done. */
  transfer?: { account: string; amount_paise: number } | null;
}

export async function createOrder(deps: { db: Db; gateway: PaymentGateway }, userId: string, bookingId: unknown) {
  if (typeof bookingId !== 'string' || !UUID.test(bookingId)) {
    throw new HttpError(400, 'invalid_booking_id');
  }
  const prepared = await deps.db.rpc<PreparedOrder>('prepare_payment_order', {
    p_booking_id: bookingId,
    p_customer_id: userId,
  });
  const response = (orderId: string) => ({
    order_id: orderId,
    key_id: deps.gateway.keyId,
    amount_paise: prepared.amount_paise,
    currency: prepared.currency,
    booking_id: bookingId,
    hold_expires_at: prepared.hold_expires_at,
    booking_fee_paise: prepared.booking_fee_paise ?? prepared.amount_paise,
    charge_amount_paise: prepared.charge_amount_paise ?? 0,
  });
  if (prepared.existing_gateway_order_id) {
    return response(prepared.existing_gateway_order_id);
  }
  const order = await deps.gateway.createOrder({
    amount: prepared.amount_paise,
    currency: prepared.currency,
    receipt: prepared.receipt,
    notes: { booking_id: bookingId },
    ...(prepared.transfer
      ? {
        transfers: [{
          account: prepared.transfer.account,
          amount: prepared.transfer.amount_paise,
          currency: prepared.currency,
          on_hold: true,
          notes: { booking_id: bookingId, receipt: prepared.receipt },
        }],
      }
      : {}),
  });
  if (order.amount !== prepared.amount_paise || order.currency !== prepared.currency) {
    log('error', 'payment.order_amount_mismatch', { booking_id: bookingId, order_id: order.id });
    throw new HttpError(502, 'gateway_mismatch', 'Payment could not be started. Please try again.');
  }
  await deps.db.rpc('record_payment_order', {
    p_booking_id: bookingId,
    p_gateway_order_id: order.id,
    p_amount_paise: order.amount,
    p_currency: order.currency,
    p_receipt: prepared.receipt,
  });
  if (prepared.transfer) {
    await deps.db.rpc('record_payment_order_transfer', { p_gateway_order_id: order.id });
  }
  log('info', 'payment.order_created', { booking_id: bookingId, order_id: order.id, route: Boolean(prepared.transfer) });
  return response(order.id);
}

function toPaymentStatus(p: RazorpayPayment): 'captured' | 'authorized' | 'failed' | null {
  switch (p.status) {
    case 'captured':
    case 'refunded': // A refunded payment was captured first; refunds are recorded separately.
      return 'captured';
    case 'authorized':
      return 'authorized';
    case 'failed':
      return 'failed';
    default:
      return null;
  }
}

export function recordPayment(db: Db, p: RazorpayPayment) {
  const status = toPaymentStatus(p);
  if (!status) return Promise.resolve({ result: 'pending' });
  return db.rpc<{ result: string; reason?: string }>('record_gateway_payment', {
    p_gateway_order_id: p.order_id,
    p_gateway_payment_id: p.id,
    p_amount_paise: p.amount,
    p_currency: p.currency,
    p_status: status,
    p_method: p.method ?? null,
    p_fee_paise: p.fee ?? null,
    p_fee_tax_paise: p.tax ?? null,
    p_error_code: p.error_code ?? null,
    p_error_description: p.error_description ?? null,
    p_event_at: new Date((p.created_at ?? Date.now() / 1000) * 1000).toISOString(),
  });
}

export async function verifyPayment(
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
  const owner = await deps.db.orderOwner(orderId);
  if (!owner || owner.customer_id !== userId) {
    throw new HttpError(404, 'payment_order_not_found');
  }
  if (!(await verifyPaymentSignature(orderId, paymentId, signature, deps.keySecret))) {
    log('warn', 'payment.invalid_signature', { order_id: orderId, payment_id: paymentId });
    throw new HttpError(400, 'invalid_signature', 'Payment could not be verified');
  }
  // Authoritative state from the gateway, not from the client.
  const payment = await deps.gateway.fetchPayment(paymentId);
  if (payment.order_id !== orderId) {
    log('warn', 'payment.order_mismatch', { order_id: orderId, payment_id: paymentId });
    throw new HttpError(400, 'invalid_request', 'Payment does not belong to this order');
  }
  const res = await recordPayment(deps.db, payment);
  log('info', 'payment.verified', { order_id: orderId, payment_id: paymentId, result: res.result });
  return { booking_id: owner.booking_id, result: res.result };
}

// ---------------------------------------------------------------------------
// Webhooks
// ---------------------------------------------------------------------------

interface WebhookEvent {
  event: string;
  created_at?: number;
  payload?: {
    payment?: { entity: RazorpayPayment };
    refund?: { entity: { id: string; payment_id: string; amount: number; status: string; notes?: Record<string, string> | [] } };
  };
}

/** Keeps only the fields needed for reconciliation; drops customer contact data. */
function sanitize(e: WebhookEvent) {
  const p = e.payload?.payment?.entity;
  const r = e.payload?.refund?.entity;
  return {
    event: e.event,
    created_at: e.created_at,
    payment: p && { id: p.id, order_id: p.order_id, amount: p.amount, currency: p.currency, status: p.status, method: p.method, fee: p.fee, tax: p.tax, error_code: p.error_code },
    refund: r && { id: r.id, payment_id: r.payment_id, amount: r.amount, status: r.status },
  };
}

export async function handleWebhook(
  deps: { db: Db; webhookSecret: string },
  rawBody: string,
  headers: Headers,
): Promise<{ status: string }> {
  if (!(await verifyWebhookSignature(rawBody, headers.get('x-razorpay-signature'), deps.webhookSecret))) {
    log('warn', 'webhook.invalid_signature', {});
    throw new HttpError(400, 'invalid_signature');
  }
  let event: WebhookEvent;
  try {
    event = JSON.parse(rawBody);
  } catch {
    throw new HttpError(400, 'invalid_json');
  }
  if (typeof event?.event !== 'string') throw new HttpError(400, 'invalid_event');

  const eventId = headers.get('x-razorpay-event-id') ??
    `${event.event}:${event.payload?.payment?.entity?.id ?? event.payload?.refund?.entity?.id ?? ''}:${event.created_at ?? ''}`;
  const isNew = await deps.db.rpc<boolean>('record_webhook_event', {
    p_event_id: eventId,
    p_event_type: event.event,
    p_payload: sanitize(event),
  });
  if (!isNew) {
    log('info', 'webhook.duplicate', { event_id: eventId, type: event.event });
    return { status: 'duplicate' };
  }

  try {
    const status = await dispatchWebhook(deps.db, event);
    await deps.db.rpc('complete_webhook_event', { p_event_id: eventId, p_status: status, p_error: null });
    log('info', 'webhook.processed', { event_id: eventId, type: event.event, status });
    return { status };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    await deps.db.rpc('complete_webhook_event', { p_event_id: eventId, p_status: 'failed', p_error: message }).catch(() => {});
    log('error', 'webhook.failed', { event_id: eventId, type: event.event, error: message });
    throw err; // non-2xx makes Razorpay retry
  }
}

async function dispatchWebhook(db: Db, event: WebhookEvent): Promise<'processed' | 'ignored'> {
  switch (event.event) {
    case 'payment.captured':
    case 'payment.failed':
    case 'payment.authorized':
    case 'order.paid': {
      const p = event.payload?.payment?.entity;
      if (!p?.order_id) return 'ignored';
      try {
        await recordPayment(db, p);
      } catch (err) {
        if (!(err instanceof HttpError && err.code === 'payment_order_not_found')) throw err;
        // Not a booking order: maybe a food pre-order.
        try {
          await recordFoodPayment(db, p);
        } catch (foodErr) {
          // Orders not created by this platform (e.g. other products on the account).
          if (foodErr instanceof HttpError && foodErr.code === 'payment_order_not_found') return 'ignored';
          throw foodErr;
        }
      }
      return 'processed';
    }
    case 'refund.created':
    case 'refund.processed':
    case 'refund.failed': {
      const r = event.payload?.refund?.entity;
      if (!r) return 'ignored';
      if (await recordFoodRefundEvent(db, event.event, r)) return 'processed';
      const notes = Array.isArray(r.notes) ? {} : (r.notes ?? {});
      const refundId = typeof notes.refund_id === 'string' && UUID.test(notes.refund_id) ? notes.refund_id : null;
      try {
        await db.rpc('record_refund_result', {
          p_refund_id: refundId,
          p_gateway_refund_id: r.id,
          p_gateway_payment_id: r.payment_id,
          p_amount_paise: r.amount,
          p_status: event.event === 'refund.processed' ? 'processed' : event.event === 'refund.failed' ? 'failed' : 'processing',
          p_failure_reason: event.event === 'refund.failed' ? 'Gateway reported refund failure' : null,
          p_event_at: new Date((event.created_at ?? Date.now() / 1000) * 1000).toISOString(),
        });
      } catch (err) {
        if (err instanceof HttpError && err.code === 'payment_not_found') return 'ignored';
        throw err;
      }
      return 'processed';
    }
    default:
      return 'ignored';
  }
}

// ---------------------------------------------------------------------------
// Refund worker
// ---------------------------------------------------------------------------

interface ClaimedRefund {
  refund_id: string;
  gateway_payment_id: string;
  amount_paise: number;
  idempotency_key: string;
  reason: string;
  /** Route: charging money to take back from the business's transfer before refunding. */
  reverse_paise?: number;
  gateway_reversal_id?: string | null;
}

/** Thrown when a Route transfer isn't visible yet; the refund is offered again later. */
class NotReady extends Error {}

/**
 * Takes the charging part of a refund back from the business's (on-hold)
 * transfer. Idempotent: a reversal already made for this refund is reused.
 */
async function reverseForRefund(db: Db, route: RouteGateway, r: ClaimedRefund) {
  const transfers = await route.listPaymentTransfers(r.gateway_payment_id);
  const transfer = transfers[0];
  if (!transfer) throw new NotReady('transfer not created yet');
  const existing = (await route.listTransferReversals(transfer.id)).find((x) =>
    !Array.isArray(x.notes) && x.notes?.refund_id === r.refund_id
  );
  const reversal = existing ?? await route.reverseTransfer(transfer.id, {
    amount: r.reverse_paise!,
    notes: { refund_id: r.refund_id },
  });
  await db.rpc('record_refund_reversal', { p_refund_id: r.refund_id, p_gateway_reversal_id: reversal.id });
}

export async function processRefunds(deps: { db: Db; gateway: PaymentGateway & Partial<RouteGateway> }, limit = 20) {
  const claimed = await deps.db.rpc<ClaimedRefund[]>('claim_refunds', { p_limit: limit });
  const summary = { claimed: claimed.length, submitted: 0, failed: 0, retry_later: 0 };
  for (const r of claimed) {
    try {
      if ((r.reverse_paise ?? 0) > 0 && !r.gateway_reversal_id) {
        if (!deps.gateway.listPaymentTransfers) throw new Error('Route is not available on this gateway');
        await reverseForRefund(deps.db, deps.gateway as RouteGateway, r);
      }
      // A previous attempt may have reached Razorpay before crashing: reuse it.
      const existing = (await deps.gateway.listRefunds(r.gateway_payment_id)).find((x) =>
        !Array.isArray(x.notes) && x.notes?.refund_id === r.refund_id
      );
      const refund = existing ?? await deps.gateway.createRefund(r.gateway_payment_id, {
        amount: r.amount_paise,
        receipt: r.refund_id.replaceAll('-', '').slice(0, 40),
        notes: { refund_id: r.refund_id },
      });
      await deps.db.rpc('record_refund_result', {
        p_refund_id: r.refund_id,
        p_gateway_refund_id: refund.id,
        p_gateway_payment_id: r.gateway_payment_id,
        p_amount_paise: refund.amount,
        p_status: refund.status === 'processed' ? 'processed' : refund.status === 'failed' ? 'failed' : 'processing',
        p_failure_reason: refund.status === 'failed' ? 'Gateway reported refund failure' : null,
        p_event_at: new Date().toISOString(),
      });
      summary.submitted++;
    } catch (err) {
      if (err instanceof NotReady) {
        await deps.db.rpc('release_refund_claim', { p_refund_id: r.refund_id, p_note: err.message });
        summary.retry_later++;
        continue;
      }
      if (err instanceof GatewayError && err.status >= 400 && err.status < 500) {
        // Permanent rejection (e.g. already fully refunded): record and alert finance.
        await deps.db.rpc('record_refund_result', {
          p_refund_id: r.refund_id,
          p_gateway_refund_id: null,
          p_gateway_payment_id: r.gateway_payment_id,
          p_amount_paise: r.amount_paise,
          p_status: 'failed',
          p_failure_reason: `${err.code}: ${err.message}`.slice(0, 500),
          p_event_at: new Date().toISOString(),
        });
        summary.failed++;
      } else {
        // Network / 5xx: leave it 'processing'; claim_refunds re-offers it later.
        log('warn', 'refund.retry_later', { refund_id: r.refund_id, error: err instanceof Error ? err.message : String(err) });
        summary.retry_later++;
      }
    }
  }
  return summary;
}

// ---------------------------------------------------------------------------
// Route payouts: release the business's transfer once charging is done
// ---------------------------------------------------------------------------

interface ClaimedSettlement {
  booking_id: string;
  gateway_payment_id: string;
  transfer_id: string | null;
  linked_account_id: string | null;
  payout_paise: number | null;
}

/**
 * Releases held Route transfers for completed charges (after any refund for
 * unused units has been reversed). Failures are recorded and retried; after
 * several failures the payout is marked failed and admins are alerted.
 */
export async function processSettlements(deps: { db: Db; gateway: RouteGateway }, limit = 20) {
  const claimed = await deps.db.rpc<ClaimedSettlement[]>('claim_settlements', { p_limit: limit });
  const summary = { claimed: claimed.length, released: 0, retry_later: 0 };
  for (const s of claimed) {
    let transferId = s.transfer_id;
    try {
      if (!transferId) {
        const transfers = await deps.gateway.listPaymentTransfers(s.gateway_payment_id);
        transferId = transfers.find((t) => !s.linked_account_id || t.recipient === s.linked_account_id)?.id ?? null;
      }
      if (!transferId) throw new Error('Route transfer not found for this payment');
      await deps.gateway.releaseTransfer(transferId);
      await deps.db.rpc('record_settlement_release', { p_booking_id: s.booking_id, p_transfer_id: transferId, p_error: null });
      summary.released++;
    } catch (err) {
      const message = err instanceof GatewayError ? `${err.code}: ${err.message}` : err instanceof Error ? err.message : String(err);
      log('warn', 'settlement.retry_later', { booking_id: s.booking_id, error: message });
      await deps.db.rpc('record_settlement_release', {
        p_booking_id: s.booking_id,
        p_transfer_id: transferId,
        p_error: message.slice(0, 500),
      });
      summary.retry_later++;
    }
  }
  return summary;
}
