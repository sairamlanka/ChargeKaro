import { assertEquals, assertRejects } from 'jsr:@std/assert@1.0.13';
import { createFoodOrder, processFoodRefunds, verifyFoodPayment } from '../_shared/food_payments.ts';
import { handleWebhook } from '../_shared/payments.ts';
import { GatewayError, hmacSha256Hex, type PaymentGateway, type RazorpayPayment } from '../_shared/razorpay.ts';
import { HttpError } from '../_shared/http.ts';
import type { Db } from '../_shared/db.ts';

const CHECKOUT = '33333333-3333-4333-8333-333333333333';
const FOOD = '44444444-4444-4444-8444-444444444444';
const USER = '22222222-2222-4222-8222-222222222222';
const KEY_SECRET = 'test_key_secret';
const WEBHOOK_SECRET = 'test_webhook_secret';

type Call = { fn: string; args: Record<string, unknown> };

function fakeDb(handlers: Record<string, (args: Record<string, unknown>) => unknown> = {}) {
  const calls: Call[] = [];
  const db: Db = {
    rpc<T>(fn: string, args: Record<string, unknown> = {}) {
      calls.push({ fn, args });
      try {
        return Promise.resolve((handlers[fn] ? handlers[fn](args) : null) as T);
      } catch (e) {
        return Promise.reject(e);
      }
    },
    orderOwner: () => Promise.resolve(null),
  };
  return { db, calls };
}

const payment = (p: Partial<RazorpayPayment> = {}): RazorpayPayment => ({
  id: 'pay_FOOD123456',
  order_id: 'order_FOOD123456',
  amount: 21344,
  currency: 'INR',
  status: 'captured',
  method: 'upi',
  created_at: 1_760_000_000,
  ...p,
});

function fakeGateway(overrides: Partial<PaymentGateway> = {}): PaymentGateway & { created: unknown[]; refunds: unknown[] } {
  const created: unknown[] = [];
  const refunds: unknown[] = [];
  return {
    keyId: 'rzp_test_key',
    created,
    refunds,
    createOrder: (input) => {
      created.push(input);
      return Promise.resolve({ id: 'order_FOOD123456', amount: input.amount, currency: input.currency, receipt: input.receipt, status: 'created' });
    },
    fetchPayment: (id) => Promise.resolve(payment({ id })),
    listRefunds: () => Promise.resolve([]),
    createRefund: (paymentId, input) => {
      refunds.push(input);
      return Promise.resolve({ id: 'rfnd_FOOD123456', payment_id: paymentId, amount: input.amount, status: 'processed', notes: input.notes, created_at: 0 });
    },
    ...overrides,
  };
}

const prepared = (existing: string | null = null) => ({
  checkout_id: CHECKOUT,
  amount_paise: 21344,
  currency: 'INR',
  receipt: 'food_x',
  restaurant_name: 'Annapurna Tiffin',
  existing_gateway_order_id: existing,
  expires_at: '2026-11-29T10:00:00Z',
});

Deno.test('food: creates a Razorpay order for the amount from the database', async () => {
  const { db, calls } = fakeDb({ prepare_food_payment: () => prepared() });
  const gw = fakeGateway();
  const res = await createFoodOrder({ db, gateway: gw }, USER, CHECKOUT);
  assertEquals(res.order_id, 'order_FOOD123456');
  assertEquals(res.amount_paise, 21344);
  assertEquals((gw.created[0] as { amount: number }).amount, 21344);
  assertEquals(calls.map((c) => c.fn), ['prepare_food_payment', 'record_food_payment_order']);
});

Deno.test('food: reuses an existing order and rejects a bad checkout id', async () => {
  const { db } = fakeDb({ prepare_food_payment: () => prepared('order_OLD1234567') });
  const gw = fakeGateway();
  assertEquals((await createFoodOrder({ db, gateway: gw }, USER, CHECKOUT)).order_id, 'order_OLD1234567');
  assertEquals(gw.created.length, 0);
  await assertRejects(() => createFoodOrder({ db, gateway: gw }, USER, 'nope'), HttpError);
});

Deno.test('food: verify checks owner + signature and re-fetches the payment', async () => {
  const signature = await hmacSha256Hex(KEY_SECRET, 'order_FOOD123456|pay_FOOD123456');
  const { db, calls } = fakeDb({
    food_payment_owner: () => ({ checkout_id: CHECKOUT, customer_id: USER }),
    record_food_gateway_payment: () => ({ result: 'placed', food_order_id: FOOD, checkout_id: CHECKOUT }),
  });
  const res = await verifyFoodPayment({ db, gateway: fakeGateway(), keySecret: KEY_SECRET }, USER, {
    razorpay_order_id: 'order_FOOD123456', razorpay_payment_id: 'pay_FOOD123456', razorpay_signature: signature,
  });
  assertEquals(res, { checkout_id: CHECKOUT, food_order_id: FOOD, result: 'placed' });
  assertEquals(calls.at(-1)?.args.p_status, 'captured');

  await assertRejects(() =>
    verifyFoodPayment({ db, gateway: fakeGateway(), keySecret: KEY_SECRET }, USER, {
      razorpay_order_id: 'order_FOOD123456', razorpay_payment_id: 'pay_FOOD123456', razorpay_signature: 'bad',
    }), HttpError);
  await assertRejects(() =>
    verifyFoodPayment({ db, gateway: fakeGateway(), keySecret: KEY_SECRET }, 'someone-else', {
      razorpay_order_id: 'order_FOOD123456', razorpay_payment_id: 'pay_FOOD123456', razorpay_signature: signature,
    }), HttpError);
});

Deno.test('food: webhook payment falls through from bookings to food orders', async () => {
  const { db, calls } = fakeDb({
    record_webhook_event: () => true,
    record_gateway_payment: () => {
      throw new HttpError(404, 'payment_order_not_found');
    },
    record_food_gateway_payment: () => ({ result: 'placed', food_order_id: FOOD, checkout_id: CHECKOUT }),
  });
  const body = JSON.stringify({ event: 'payment.captured', created_at: 1, payload: { payment: { entity: payment() } } });
  const sig = await hmacSha256Hex(WEBHOOK_SECRET, body);
  const res = await handleWebhook({ db, webhookSecret: WEBHOOK_SECRET }, body, new Headers({ 'x-razorpay-signature': sig, 'x-razorpay-event-id': 'evt_1' }));
  assertEquals(res.status, 'processed');
  assertEquals(calls.some((c) => c.fn === 'record_food_gateway_payment'), true);
});

Deno.test('food: webhook refund with food_order_id note is recorded on the food order', async () => {
  const { db, calls } = fakeDb({ record_webhook_event: () => true });
  const body = JSON.stringify({
    event: 'refund.processed', created_at: 1,
    payload: { refund: { entity: { id: 'rfnd_1', payment_id: 'pay_FOOD123456', amount: 21344, status: 'processed', notes: { food_order_id: FOOD } } } },
  });
  const sig = await hmacSha256Hex(WEBHOOK_SECRET, body);
  await handleWebhook({ db, webhookSecret: WEBHOOK_SECRET }, body, new Headers({ 'x-razorpay-signature': sig, 'x-razorpay-event-id': 'evt_2' }));
  const call = calls.find((c) => c.fn === 'record_food_refund_result');
  assertEquals(call?.args.p_status, 'processed');
  assertEquals(calls.some((c) => c.fn === 'record_refund_result'), false);
});

Deno.test('food: refund worker refunds in full, reuses an earlier refund, records permanent failures', async () => {
  const claimed = [{ food_order_id: FOOD, gateway_payment_id: 'pay_FOOD123456', amount_paise: 21344, order_no: 'FD-1001' }];
  let { db, calls } = fakeDb({ claim_food_refunds: () => claimed });
  const gw = fakeGateway();
  assertEquals((await processFoodRefunds({ db, gateway: gw })).submitted, 1);
  assertEquals((gw.refunds[0] as { amount: number }).amount, 21344);
  assertEquals(calls.at(-1)?.args.p_status, 'processed');

  ({ db, calls } = fakeDb({ claim_food_refunds: () => claimed }));
  const reuse = fakeGateway({
    listRefunds: () => Promise.resolve([{ id: 'rfnd_OLD', payment_id: 'pay_FOOD123456', amount: 21344, status: 'pending', notes: { food_order_id: FOOD }, created_at: 0 }]),
  });
  await processFoodRefunds({ db, gateway: reuse });
  assertEquals(reuse.refunds.length, 0);
  assertEquals(calls.at(-1)?.args.p_status, 'processing');

  ({ db, calls } = fakeDb({ claim_food_refunds: () => claimed }));
  const broken = fakeGateway({ createRefund: () => Promise.reject(new GatewayError(400, 'BAD_REQUEST_ERROR', 'fully refunded')) });
  assertEquals((await processFoodRefunds({ db, gateway: broken })).failed, 1);
  assertEquals(calls.at(-1)?.args.p_status, 'failed');
});
