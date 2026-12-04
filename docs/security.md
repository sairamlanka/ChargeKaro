# Security model

## Principles

1. **The database is the authority.** Every rule that matters (who may do what,
   booking overlap, payment state, ledger correctness) is enforced in Postgres,
   not in the apps. Client UI filtering is convenience only.
2. **Roles come from tables, never from the client.** Platform roles live in
   `platform_staff`; business roles in `business_members` and
   `station_assignments`. Both are read via `auth.uid()`. JWT claims and user
   metadata are never trusted for authorization.
3. **Clients hold only the publishable key.** `AppConfig.looksPrivileged`
   refuses to start an app configured with an `sb_secret_...` key or a JWT whose
   role is `service_role`.
4. **No open admin sign-up.** The first super admin is created once with
   `bootstrap_super_admin(email)`, which only `service_role` may execute and
   which refuses if an active super admin exists. Further staff are granted by a
   super admin through `grant_platform_role`. Signing up through the apps can
   never produce platform access.

## Enforcement layers

| Layer | What it does |
|---|---|
| RLS | Enabled on every `public` table. `anon` has no table access. Policies scope rows to the caller's businesses/stations or platform permissions. |
| Column grants | Sensitive columns (for example `bookings.qr_token`) are not selectable by clients; clients use `get_my_booking_qr`. |
| `SECURITY DEFINER` RPCs | All privileged state changes. `search_path = ''`, explicit permission checks, validation, audit entry. Execute revoked from `public`/`anon`. |
| Guard triggers | Block direct client writes to workflow columns (status, approval, payment fields) so they can only change through RPCs. |
| Append-only triggers | `audit_logs`, `ledger_entries`, `application_events`, `booking_events`, `document_reviews` reject update/delete. |
| Service-role-only functions | Payment, refund, webhook, notification-claim and scheduled-job functions are executable only by `service_role` (Edge Functions). |
| Storage policies | Private buckets for documents, maintenance photos and receipts, path-scoped by business id; read through 5-minute signed URLs. Only station media is public. |

## Platform permissions

Roles have default permissions (`platform_role_permissions`) and a super admin
can grant or deny individual permissions per person
(`platform_staff_permission_overrides`). Every change is audited.
`SUPER_ADMIN` implicitly holds all permissions.

## Payments

* The booking fee amount is read from `platform_settings` in the database,
  never from the request.
* Razorpay signatures (checkout and webhook) are verified with constant-time
  comparison; the payment is then re-fetched from Razorpay before recording.
* Webhook events are stored by event id and processed idempotently.
* Refunds use idempotency keys; the ledger has a unique key per source event.
* The platform never collects or routes charging fees. No Razorpay Route,
  split settlement or charging-payment code exists.

## Scheduled endpoints

`process-refunds` and `dispatch-notifications` require the `x-cron-secret`
header (constant-time compared to `CRON_SECRET`).

## Secrets handling

* Never commit: service-role key, Razorpay key secret / webhook secret,
  `CRON_SECRET`, FCM service account, keystores, `google-services.json`,
  `GoogleService-Info.plist`, Maps keys. `.gitignore` covers all of these.
* Edge Function secrets are set with `supabase secrets set` (see deployment.md).
* GitHub Actions uses placeholders for build checks; real values belong in
  repository/environment secrets used only by deployment jobs.

## Hardening (November 2026)

| Area | What runs | Where |
|---|---|---|
| Station staff | Read-only: see bookings only after the customer checks in, QR and manual check-in only, no export. Permissions clamped by trigger and in `BusinessAccess.can`. | `20261120000100`, business app |
| Customer cancel | Customers cannot cancel a paid booking (409 `customer_cancel_disabled`); only an unpaid hold can be released. The ₹12 fee is non-refundable. | `20261120000100`, retail app |
| Security center | `security_events`, `security_blocks`, `login_attempts`, `known_devices`, rate counters, request nonces. Admin page "Suspicious activity" (`security.read` / `security.manage`). | `20261120000200`, admin app |
| Login lockout | 5 wrong passwords in 15 min locks the email for 15 min; 20 from one IP in an hour blocks the IP. Alerts to `SECURITY_ALERT_EMAIL` and the user; new-device alert. | `secure-login`, access token hook |
| OTP / sign-up bombing | Block list, per-number and per-IP limits, captcha after 3 sends when `CAPTCHA_SECRET` (Cloudflare Turnstile) is set. | `withOtpGuard` in `_shared/security.ts` |
| Scraping | Public read RPCs wrapped with a per-IP limit (120/min, 2,000/hour, in `platform_settings.security`). | `private.guard_public_read` |
| Replay | `x-ck-nonce` + `x-ck-ts` on payments and check-in functions; logs by default, refuses with `REPLAY_PROTECTION=enforce`. | `checkReplay` |
| Price tampering / Razorpay | Server recalculates price; amount mismatch and bad signatures are logged as critical. | payments functions, webhook |
| Two-step sign-in | TOTP for platform staff and business owners. DB needs aal2 for anyone with a verified factor, or for all staff/owners when `security.mfa_required` is on. Apps make admins and owners enrol at next sign-in. Admins can reset a lost authenticator (audited). | `20261120000300`, `TwoFactorGate` |
| Grants | No TRUNCATE/REFERENCES/TRIGGER for client roles; anon cannot write tables. | `20261120000300` |
| Dev OTP | If `dev_otp.sql` was ever loaded, `dev_otp_code` only answers for `messaging_test_numbers`, 10 per IP per hour, every lookup logged. | `20261120000300` |
| CORS | Only origins in `CORS_ALLOWED_ORIGINS` (default: the Netlify admin site) plus localhost. Add a new domain by updating that secret. Apps send no Origin and are unaffected. | `_shared/cors.ts` |
| Admin web headers | CSP, HSTS, X-Frame-Options DENY, nosniff, Referrer-Policy, Permissions-Policy. | `apps/admin_panel/web/_headers` |
| Apps | Tokens in Keystore/Keychain (`flutter_secure_storage`); FLAG_SECURE on OTP and payment screens; root/emulator check and Play Integrity, log only; R8 + `--obfuscate`; certificate pinning to a set of root CAs when built with `CERT_PINNING=true`. | `shared_data/lib/src/security`, `SecurityChannel.kt` |
| Partner data | `connector-availability` (demo by default) and a static-IP relay for partner APIs that need IP allow-listing. | `supabase/functions/connector-availability`, `relay/` |

Secrets: `SECURITY_ALERT_EMAIL`, `CORS_ALLOWED_ORIGINS`, optional `CAPTCHA_SECRET`, `REPLAY_PROTECTION`, `PLAY_INTEGRITY_SA_JSON`, `RELAY_MODE`, `RELAY_URL`, `RELAY_SECRET`, `STATION_PARTNERS_JSON`.

## Not claimed

The platform does not claim compliance with any regulation (for example CEA
guidelines, DPDP Act) and does not control chargers remotely. Document review
records what an admin checked; it is not a certification.

## Pre-launch checklist

- [ ] Rotate all demo passwords; do not run `seed.sql` in production
- [ ] Bootstrap exactly one super admin; enable MFA for staff in Supabase Auth
- [ ] Restrict Maps keys to app ids; restrict Auth redirect URLs
- [ ] Set `CORS_ALLOWED_ORIGIN` to the single web origin that calls the payment functions (a Retailer web app, if any)
- [ ] Confirm the refund policy and set `policy_confirmed_for_production = true`
- [ ] Switch Razorpay to live keys only after a full test-mode run
- [ ] Review Storage bucket size/mime limits
- [ ] Enable Point-in-Time Recovery / backups on the Supabase project
