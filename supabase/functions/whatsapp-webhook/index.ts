// Meta WhatsApp webhook (verify_jwt off; Meta signs requests instead). See handler.ts.
// Callback URL: https://<project-ref>.supabase.co/functions/v1/whatsapp-webhook
import { serviceDb } from '../_shared/db.ts';
import { withLogging } from '../_shared/log.ts';
import { otpDeps } from '../_shared/phone_otp_store.ts';
import { sendStoredCodeBySms } from '../phone-otp/handler.ts';
import { handleWebhook } from './handler.ts';

Deno.serve(withLogging('whatsapp-webhook', (req) => {
  const db = serviceDb();
  return handleWebhook(req, {
    verifyToken: Deno.env.get('WHATSAPP_WEBHOOK_VERIFY_TOKEN'),
    appSecret: Deno.env.get('WHATSAPP_APP_SECRET'),
    recordStatus: (id, status, error) =>
      db.rpc<{ otp_id?: string | null }>('record_whatsapp_status', { p_message_id: id, p_status: status, p_error: error }),
    async otpSmsFallback(otpId) {
      const deps = otpDeps();
      const row = await deps.store.byId(otpId);
      if (row && !row.channel_sent.includes('sms')) await sendStoredCodeBySms(row, deps);
    },
  });
}));
