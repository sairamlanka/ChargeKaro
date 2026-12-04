// Scheduled (pg_cron, only when a ticket is overdue) with header x-cron-secret:
// emails support tickets not accepted within 15 minutes. See handler.ts.
import { errorResponse, json } from '../_shared/http.ts';
import { serviceDb } from '../_shared/db.ts';
import { requireCronSecret } from '../_shared/cron.ts';
import { log, withLogging } from '../_shared/log.ts';
import { emailSender, runEscalations } from './handler.ts';

const env = (n: string) => Deno.env.get(n);

Deno.serve(withLogging('support-escalations', async (req) => {
  try {
    requireCronSecret(req);
    const db = serviceDb();
    const result = await runEscalations({ rpc: (fn, args) => db.rpc(fn, args), send: emailSender(env), env });
    if (result.outcome !== 'nothing_due') log(result.outcome === 'sent' ? 'info' : 'warn', 'support.escalation', result);
    return json(result);
  } catch (err) {
    return errorResponse(err);
  }
}, { okLevel: 'debug' }));
