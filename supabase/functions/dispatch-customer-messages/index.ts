// Scheduled (every minute) with header x-cron-secret: queues booking
// reminders and SMS fallbacks for undelivered WhatsApp messages, then sends
// queued customer WhatsApp/SMS/email. Channels without provider secrets are
// marked skipped. Booking status never depends on delivery.
// MESSAGING_MODE=demo (default): only test numbers are messaged, SMS is mocked.
import { errorResponse, json } from '../_shared/http.ts';
import { serviceDb } from '../_shared/db.ts';
import { requireCronSecret } from '../_shared/cron.ts';
import { dbDirectory, dispatchCustomerMessages, sendersFromEnv, whatsappFallbackWithoutOptIn } from '../_shared/messaging.ts';
import { withLogging } from '../_shared/log.ts';

Deno.serve(withLogging('dispatch-customer-messages', async (req) => {
  try {
    requireCronSecret(req);
    const db = serviceDb();
    return json(await dispatchCustomerMessages({
      db,
      senders: sendersFromEnv(undefined, dbDirectory(db)),
      whatsappWithoutOptIn: whatsappFallbackWithoutOptIn(),
    }));
  } catch (err) {
    return errorResponse(err);
  }
}, { okLevel: 'debug' }));
