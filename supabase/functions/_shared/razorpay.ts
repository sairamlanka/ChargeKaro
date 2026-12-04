// Razorpay client limited to what the payment flows need: orders (with Route
// transfers for prepaid charging), payment lookup, refunds, transfer
// reversal/release and signature verification.

import { timingSafeEqual } from './http.ts';

const API = 'https://api.razorpay.com/v1';

export interface RazorpayOrder {
  id: string;
  amount: number;
  currency: string;
  receipt: string;
  status: string;
}

export interface RazorpayPayment {
  id: string;
  order_id: string;
  amount: number;
  currency: string;
  status: 'created' | 'authorized' | 'captured' | 'refunded' | 'failed';
  method?: string;
  fee?: number | null;
  tax?: number | null;
  error_code?: string | null;
  error_description?: string | null;
  created_at: number;
}

export interface RazorpayRefund {
  id: string;
  payment_id: string;
  amount: number;
  status: 'pending' | 'processed' | 'failed';
  notes?: Record<string, string> | [];
  created_at: number;
}

/** A Route transfer on an order: the business's share, held until released. */
export interface OrderTransfer {
  account: string;
  amount: number;
  currency: string;
  on_hold: boolean;
  notes?: Record<string, string>;
}

export interface RazorpayTransfer {
  id: string;
  source?: string;
  recipient: string;
  amount: number;
  amount_reversed?: number;
  on_hold?: boolean;
  notes?: Record<string, string> | [];
}

export interface RazorpayReversal {
  id: string;
  transfer_id: string;
  amount: number;
  notes?: Record<string, string> | [];
}

export interface OrderInput {
  amount: number;
  currency: string;
  receipt: string;
  notes: Record<string, string>;
  transfers?: OrderTransfer[];
}

export interface PaymentGateway {
  keyId: string;
  createOrder(input: OrderInput): Promise<RazorpayOrder>;
  fetchPayment(paymentId: string): Promise<RazorpayPayment>;
  listRefunds(paymentId: string): Promise<RazorpayRefund[]>;
  createRefund(paymentId: string, input: { amount: number; notes: Record<string, string>; receipt: string }): Promise<RazorpayRefund>;
}

/** Route: transfers made from a payment, reversing part of one, releasing the hold. */
export interface RouteGateway {
  listPaymentTransfers(paymentId: string): Promise<RazorpayTransfer[]>;
  listTransferReversals(transferId: string): Promise<RazorpayReversal[]>;
  reverseTransfer(transferId: string, input: { amount: number; notes: Record<string, string> }): Promise<RazorpayReversal>;
  releaseTransfer(transferId: string): Promise<RazorpayTransfer>;
}

export class GatewayError extends Error {
  constructor(public status: number, public code: string, message: string) {
    super(message);
  }
}

export class RazorpayClient implements PaymentGateway, RouteGateway {
  constructor(public keyId: string, private keySecret: string, private fetchImpl: typeof fetch = fetch) {}

  private async request<T>(method: string, path: string, body?: unknown): Promise<T> {
    const res = await this.fetchImpl(`${API}${path}`, {
      method,
      headers: {
        Authorization: `Basic ${btoa(`${this.keyId}:${this.keySecret}`)}`,
        'Content-Type': 'application/json',
      },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(15_000),
    });
    const text = await res.text();
    const data = text ? JSON.parse(text) : {};
    if (!res.ok) {
      throw new GatewayError(res.status, data?.error?.code ?? 'gateway_error', data?.error?.description ?? `Razorpay ${res.status}`);
    }
    return data as T;
  }

  createOrder(input: OrderInput) {
    return this.request<RazorpayOrder>('POST', '/orders', input);
  }

  async listPaymentTransfers(paymentId: string) {
    const res = await this.request<{ items: RazorpayTransfer[] }>('GET', `/payments/${encodeURIComponent(paymentId)}/transfers`);
    return res.items ?? [];
  }

  async listTransferReversals(transferId: string) {
    const res = await this.request<{ items: RazorpayReversal[] }>('GET', `/transfers/${encodeURIComponent(transferId)}/reversals`);
    return res.items ?? [];
  }

  reverseTransfer(transferId: string, input: { amount: number; notes: Record<string, string> }) {
    return this.request<RazorpayReversal>('POST', `/transfers/${encodeURIComponent(transferId)}/reversals`, input);
  }

  /** Releases a transfer that was created on hold, so it settles to the business. */
  releaseTransfer(transferId: string) {
    return this.request<RazorpayTransfer>('PATCH', `/transfers/${encodeURIComponent(transferId)}`, { on_hold: false });
  }

  fetchPayment(paymentId: string) {
    return this.request<RazorpayPayment>('GET', `/payments/${encodeURIComponent(paymentId)}`);
  }

  async listRefunds(paymentId: string) {
    const res = await this.request<{ items: RazorpayRefund[] }>('GET', `/payments/${encodeURIComponent(paymentId)}/refunds?count=100`);
    return res.items ?? [];
  }

  createRefund(paymentId: string, input: { amount: number; notes: Record<string, string>; receipt: string }) {
    return this.request<RazorpayRefund>('POST', `/payments/${encodeURIComponent(paymentId)}/refund`, { ...input, speed: 'normal' });
  }
}

async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, enc.encode(message));
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** Checkout signature: HMAC_SHA256(order_id + "|" + payment_id, key_secret). */
export async function verifyPaymentSignature(orderId: string, paymentId: string, signature: string, keySecret: string) {
  if (!orderId || !paymentId || !signature) return false;
  const expected = await hmacSha256Hex(keySecret, `${orderId}|${paymentId}`);
  return timingSafeEqual(expected, signature);
}

/** Webhook signature: HMAC_SHA256(raw request body, webhook_secret). */
export async function verifyWebhookSignature(rawBody: string, signature: string | null, webhookSecret: string) {
  if (!signature) return false;
  const expected = await hmacSha256Hex(webhookSecret, rawBody);
  return timingSafeEqual(expected, signature);
}

export { hmacSha256Hex };
