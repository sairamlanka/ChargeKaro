# WhatsApp + SMS sign-in codes and customer messages

The customer app can sign people in with a 6-digit code that ChargeKaro sends itself:
**WhatsApp first** (Meta WhatsApp Cloud API), **SMS** (MSG91) as the fallback. Booking messages
also go WhatsApp-first. Everything starts in **demo mode**, which only messages numbers you list.

## Channel switches: email-only sign-in until Meta / MSG91 are ready

| Switch | Where | Default | Effect when off |
| --- | --- | --- | --- |
| `WHATSAPP_ENABLED` | function secret | off | No WhatsApp sender. WhatsApp messages are marked skipped; phone-otp never uses WhatsApp. |
| `SMS_ENABLED` | function secret | off | No SMS sender (MSG91/Twilio/mock). SMS messages are marked skipped. |
| `OTP_CHANNELS` | app build (`env/*.json`) | `email` | `email` alone means sign-in by email code; `whatsapp,sms` brings back phone sign-in. |

**With both server switches off:**
- `phone-otp` answers `phone_otp_disabled`.
- The app signs customers in with an **email code**: Edge Function `email-otp` (verify_jwt off), migration
  `20261116000100_email_signin.sql`.
- **Registration** asks name, mobile and email. The email is required in this mode.
- **Code rules:** 10 minutes, single use, 5 tries. Limits: per email 1/60 s, 5/hour, 10/day; per IP 10/hour.
- **A correct code** signs in the login with that email (created the first time), marks the email verified,
  and stores the mobile on the login **unconfirmed** (`phone_confirmed_at` null). Profile shows it as
  "Not verified", and changing it in Profile saves it without a code.
- **Booking messages:** WhatsApp/SMS are skipped; email goes to the verified address.

**Turning WhatsApp/SMS back on:**
1. Set the secrets to `true`.
2. Build the app with `OTP_CHANNELS=whatsapp,sms`.

No other change is needed. Logins created by email keep their unconfirmed mobile. Before enabling phone
sign-in for everyone, decide whether a phone code for such a number should sign in to that email login
(the current behaviour of `auth_user_id_for_phone`).

## Start screen

- **Opening tab:** Explore opens on **Near me**. A saved trip waits on the Route tab.
- **First time ever:** it asks "Which connector does your car use?" ("Not sure? Show all" is fine), then
  explains why it needs the location ("Allow location" / "Choose a location instead"), then searches nearby.
- **After that:** the charger choice is remembered on the device. The chip above the results changes it,
  and later opens go straight to the location.
- **On sign-in:** a number known (on this device) to have opted in to WhatsApp is not asked the WhatsApp
  question again. It shows "Your code will be sent on WhatsApp." The device keeps only a hash of the number.

## WhatsApp opt-in decides the channel order

Meta needs a customer's opt-in before a business messages them on WhatsApp, so the order depends on
`profiles.whatsapp_opt_in` (migration `20261115000100_whatsapp_opt_in.sql`).

| Customer | Sign-in code | Booking confirmed / cancelled | Refunds | Reminder (no push token) |
| --- | --- | --- | --- | --- |
| Opted in | WhatsApp, then SMS | WhatsApp, then SMS | WhatsApp + email | WhatsApp |
| Not opted in | SMS only | SMS (+ email) | SMS + email | SMS |

Customers opt in three ways:
- the unticked box **Send OTP and booking updates on WhatsApp**, when they give their name and number
  before booking or when they sign in. That sign-in code already follows the box, and the choice is
  saved once they are signed in;
- the **WhatsApp notifications** switch in Profile;
- the one-time **Get updates on WhatsApp → Enable** card on Explore.

The RPC `set_whatsapp_opt_in(p_enabled)` is the only way the opt-in changes (own row).

If you decide to message customers on WhatsApp when their SMS fails even without opt-in, set the
function secret `WHATSAPP_FALLBACK_WITHOUT_OPT_IN=true`. It is off by default.

## How it works

| Piece | Where |
| --- | --- |
| Tables `phone_otp_codes`, `messaging_test_numbers`, `dev_message_log`; WhatsApp-first `customer_messages` | `supabase/migrations/20261114000100_whatsapp_otp.sql` |
| Sign-in codes (`send`, `resend_sms`, `verify`) | `supabase/functions/phone-otp/` |
| Meta delivery reports | `supabase/functions/whatsapp-webhook/` |
| WhatsApp / MSG91 / demo senders | `supabase/functions/_shared/messaging.ts` |
| Customer app login | `apps/retailer_app/lib/ui/booking/phone_verification.dart`, `lib/data/whatsapp_otp.dart` |

**Sign-in code**

1. The app calls `phone-otp` `{action: "send", phone}`. The server makes a random 6-digit code and
   stores only a salted SHA-256 hash, plus an encrypted copy so the same code can be sent by SMS.
   The encrypted copy is cleared once the code is used or cancelled.
2. The code goes by WhatsApp. If Meta refuses it (for example, the number is not on WhatsApp), the
   same code goes by SMS straight away. If Meta reports the failure later through the webhook,
   SMS is sent then.
3. After 20 seconds the app shows **Send by SMS instead**, which sends the same code by SMS, once.
4. `{action: "verify", phone, code}` checks the hash and marks the code used. It then signs in the
   same way `firebase-phone-auth` does: it finds or creates the login for that phone, gives it a
   fresh random password and returns a Supabase session.

Rules: codes last 5 minutes and work once, and 5 wrong tries cancel a code. Each phone gets at
most 1 code per 60 s, 5 per hour and 10 per day. Each IP or device gets at most 10 codes per hour.
In live mode only `+91` mobiles (10 digits, starting 6–9) are accepted. The code and full phone
numbers are never logged; logs show `+91******3210`.

**Customer messages** (`dispatch-customer-messages`, every minute)

| Event | Channels |
| --- | --- |
| Booking confirmed / cancelled | WhatsApp. SMS if WhatsApp fails or the message is not delivered within 2 minutes |
| Refund initiated / processed | WhatsApp and email (SMS only if WhatsApp fails and there is no email) |
| Reminder | Push if the customer has the app's push token, otherwise WhatsApp only |
| Check-in, charging, no-show, slot lost | SMS and email, as before |

Email works as before. `dedupe_key` makes sure each fallback is sent only once
(`whatsapp:<key>` becomes `sms:<key>`).

## Modes

`MESSAGING_MODE` is a function secret. It is `demo` unless set to exactly `live`.

- **demo**: only numbers in `public.messaging_test_numbers` get anything. WhatsApp is really sent
  to them. SMS is **not** sent: the mock writes it to `public.dev_message_log` (masked phone, text).
  Other numbers get the error "this number is not on the test list". The default WhatsApp OTP
  template is Meta's `hello_world`, which cannot carry a code. With it, read the code from
  `dev_message_log` (see the SQL below).
- **demo with MSG91 connected** (`MSG91_AUTH_KEY` set): test numbers still get the mock row, so you
  can read the code there. In addition:
  - if the template has a flow (`MSG91_FLOW_OTP`, ...), the SMS is also sent through MSG91;
  - without a flow, only the auth key is checked (MSG91 balance endpoint) and nothing is sent.

  Either way the outcome is a second row with template `msg91_send` or `msg91_check`. The key is
  never logged.
- **live**: WhatsApp and MSG91 are sent for real, to anyone with a valid Indian mobile number.

A channel without its secrets is "skipped", never "sent".

## Secrets (Edge Functions)

| Secret | Needed for | Notes |
| --- | --- | --- |
| `MESSAGING_MODE` | all | `demo` (default) or `live` |
| `WHATSAPP_ACCESS_TOKEN` | WhatsApp | From Meta > WhatsApp > API Setup. The temporary token lasts 24 h; use a System User token for anything longer |
| `WHATSAPP_PHONE_NUMBER_ID` | WhatsApp | Test number: `1393630467175553` |
| `WHATSAPP_OTP_TEMPLATE` | WhatsApp OTP | An approved **Authentication** template (code + copy-code button). Default `hello_world` |
| `WHATSAPP_OTP_LANGUAGE` | | Default `en` (`en_US` for `hello_world`) |
| `WHATSAPP_TEMPLATE_BOOKING_CONFIRMED` (and `_BOOKING_CANCELLED`, `_BOOKING_REMINDER`, `_REFUND_INITIATED`, `_REFUND_PROCESSED`) | WhatsApp booking messages | Utility templates with body `{{1}}` reference, `{{2}}` station, `{{3}}` time. Demo falls back to `hello_world`; live without a template → SMS |
| `WHATSAPP_TEMPLATE_LANGUAGE` | | Default `en` |
| `WHATSAPP_WEBHOOK_VERIFY_TOKEN` | webhook | Any random string you make up; type the same value in Meta |
| `WHATSAPP_APP_SECRET` | webhook | Meta App > Settings > Basic > App secret. Without it every webhook POST is refused |
| `MSG91_AUTH_KEY` | SMS (live) | MSG91 auth key |
| `MSG91_SENDER_ID` | SMS (live) | DLT sender id, e.g. `CHGKRO` |
| `MSG91_FLOW_OTP` | SMS OTP | MSG91 flow id whose DLT template has the variable `##otp##` |
| `MSG91_FLOW_BOOKING_CONFIRMED` (and `_BOOKING_CANCELLED`, `_REFUND_INITIATED`, `_REFUND_PROCESSED`) | SMS fallback | Variables `##ref##`, `##station##`, `##time##` |
| `OTP_SECRET` | optional | Key for the encrypted code copy and the IP/device hashes. Defaults to a key derived from the service role key |

The Meta test values are not secret: App ID `1780244230108462`, WABA ID `1155712073705107`,
Phone Number ID `1393630467175553` (test sender +1 555 155 9070). A Meta test number can only message
the up-to-5 recipients you verify on the API Setup page.

## Email (Brevo)

Booking emails (confirmed, cancelled, reminders, refunds, receipts) go through Brevo when `BREVO_API_KEY` and
`BREVO_SENDER_EMAIL` are set (`BREVO_SENDER_NAME` and `BREVO_REPLY_TO` are optional). Otherwise they go through
Resend (`RESEND_API_KEY` + `EMAIL_FROM`). With neither, emails are marked "skipped".

- **Mode:** email follows `EMAIL_MODE` (`live` or `demo`) when it is set, otherwise `MESSAGING_MODE`.
  - **Live:** `EMAIL_MODE=live` sends booking emails and verification codes to any address, with no test
    list and nothing in `dev_message_log`, while WhatsApp/SMS can stay in demo.
  - **Demo:** only addresses in `public.messaging_test_emails` get emails.
- **Errors:** a 400 from Brevo (bad address) is final. Key, quota and outage errors are retried.
- **Not built yet:** Brevo bounce webhooks.
- **Sender address:** a `@gmail.com` sender sent through Brevo often lands in spam. Use your own domain,
  authenticated in Brevo, before launch.
- **Supabase Auth emails** (sign-in and password reset for the business/admin apps) use Brevo SMTP. You set
  it in the dashboard: Authentication → Emails → SMTP Settings, host `smtp-relay.brevo.com`, port 587, your
  SMTP login, and the SMTP key as the password.

## Email verification (customers)

Migration `20261115000400_email_verification.sql`, Edge Function `email-verify` (signed-in customers,
verify_jwt on).

- **Codes:** 6 digits, salted hash only, valid 10 minutes, single use, 5 wrong tries cancel. A customer
  gets at most 1 code per 60 s and 5 per hour. The code is wiped at expiry, and the row is deleted after 24 h
  by the retention job.
- **Changing the address:** `profiles.email_verified_at` is cleared whenever the contact email
  (receipt email, else account email) changes.
- **Booking emails** go only to a verified address. Bookings work either way. "Email receipt" on an
  unverified address saves it and asks the customer to verify.
- **Demo mode:** only addresses in `messaging_test_emails` get a code email. The code is also written to
  `dev_message_log`, so you can read it there even without Brevo.
- **At registration** (name, mobile, optional email, WhatsApp box), email stays optional:
  - **With an email:** right after the phone code, the email code is sent automatically and asked for in
    the same flow. "Verify later" skips it; booking never waits.
  - **Without an email:** phone only. After login, a one-time "Add your email" sheet (field, Send code,
    Later) appears.
- **In the app:**
  - Profile shows "Not verified · Verify", "Verified", or "Add email" next to the email.
  - An amber dot on the Profile tab while the email is unverified, or while there is no email and the
    "Add your email" sheet has not been answered.
  - A one-time "Verify your email" sheet after login, or after adding an email in Profile.
  - There are no cards on Explore.

## Customer app

Build flag `OTP_PROVIDER` (in `env/development.json`):

- `whatsapp`: sign-in uses `phone-otp`. The app says "Code sent on WhatsApp", shows **Send by SMS
  instead** after 20 s, and explains rate limits in plain words.
- anything else (e.g. `firebase`): the old paths stay as they were. `FIREBASE_OTP=true` uses
  Firebase; otherwise Supabase phone OTP is used.

Changing the mobile number in Profile still uses the old path.

## Set up (demo)

Run in Command Prompt from the repo root:

```
npx supabase db push
npx supabase functions deploy phone-otp --no-verify-jwt
npx supabase functions deploy whatsapp-webhook --no-verify-jwt
npx supabase functions deploy dispatch-customer-messages --no-verify-jwt
npx supabase secrets set MESSAGING_MODE=demo WHATSAPP_PHONE_NUMBER_ID=1393630467175553 WHATSAPP_WEBHOOK_VERIFY_TOKEN=<your random string>
npx supabase secrets set WHATSAPP_ACCESS_TOKEN=<token from Meta API Setup> WHATSAPP_APP_SECRET=<Meta app secret>
```

Add your phone to the test list (Supabase dashboard > SQL Editor):

```sql
insert into public.messaging_test_numbers (phone, label) values ('+91XXXXXXXXXX', 'owner')
on conflict (phone) do nothing;
```

Webhook in Meta (WhatsApp > Configuration > Webhook):
Callback URL `https://uonxnnqyeubepfmvwmaf.supabase.co/functions/v1/whatsapp-webhook`, Verify token
= your `WHATSAPP_WEBHOOK_VERIFY_TOKEN`. Then subscribe to the **messages** field.

To see what demo mode "sent" (including mock SMS with the code):

```sql
select created_at, channel, phone_masked, template, body from public.dev_message_log order by created_at desc limit 20;
select phone, channel_sent, delivery_status, attempts, expires_at, used_at from public.phone_otp_codes order by created_at desc limit 10;
```

Demo log rows are deleted after 2 days.

## Going live

1. Get an Authentication template and the booking Utility templates approved in Meta. Set the
   `WHATSAPP_OTP_TEMPLATE` / `WHATSAPP_TEMPLATE_*` secrets.
2. Register the DLT templates in MSG91. Set `MSG91_AUTH_KEY`, `MSG91_SENDER_ID` and the `MSG91_FLOW_*` ids.
3. Use a permanent System User access token.
4. `npx supabase secrets set MESSAGING_MODE=live`.

## Tests

- `cd supabase/functions && deno test --allow-env --allow-net=127.0.0.1,localhost _tests/` covers hashing,
  expiry, wrong tries, rate limits, the fallback decision, the senders and the webhook signature
  (`_tests/phone_otp_test.ts`).
- `supabase/tests/whatsapp_otp.test.mjs` covers grants, single use, fallbacks and reminders against a test database.
- `cd apps/retailer_app && flutter test test/whatsapp_otp_test.dart` covers the login screen.
