// Scheduled (every few minutes) with header x-cron-secret: submits requested
// refunds to Razorpay (reversing the charging part from a Route transfer
// first), then releases Route payouts for completed charges, then refunds
// rejected / auto-cancelled food orders. Safe to run
// concurrently; claims use SKIP LOCKED.
import { errorResponse, json } from '../_shared/http.ts';
import { serviceDb } from '../_shared/db.ts';
import { requireEnv } from '../_shared/env.ts';
import { requireCronSecret } from '../_shared/cron.ts';
import { RazorpayClient } from '../_shared/razorpay.ts';
import { processRefunds, processSettlements } from '../_shared/payments.ts';
import { processFoodRefunds } from '../_shared/food_payments.ts';
import { withLogging } from '../_shared/log.ts';

Deno.serve(withLogging('process-refunds', async (req) => {
  try {
    requireCronSecret(req);
    const gateway = new RazorpayClient(requireEnv('RAZORPAY_KEY_ID'), requireEnv('RAZORPAY_KEY_SECRET'));
    const db = serviceDb();
    const refunds = await processRefunds({ db, gateway });
    const settlements = await processSettlements({ db, gateway });
    const food = await processFoodRefunds({ db, gateway });
    return json({ ...refunds, settlements, food });
  } catch (err) {
    return errorResponse(err);
  }
}, { okLevel: 'debug' }));
