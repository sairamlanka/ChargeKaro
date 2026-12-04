# Data retention and account deletion

Migration: `supabase/migrations/20261115000200_data_retention.sql`. Everything runs inside the database
(pg_cron); no Edge Function is involved. Retention periods are product choices, not legal advice. Confirm
how long payment, refund and tax records must be kept with your CA. This cleanup never touches them.

## What is deleted, and when

| Data | Rule | Runs |
| --- | --- | --- |
| Booking QR codes (`booking_qr_tokens`) | 30 min after the slot ends; codes replaced by a newer one after 1 h | every 15 min |
| Sign-in codes (`phone_otp_codes`) | code hash, salt and encrypted copy wiped at expiry, use or cancel; row deleted after 24 h (the rate limits look back 24 h) | every 15 min |
| Demo message log (`dev_message_log`) | after 2 days | every 15 min |
| Customer messages (`customer_messages`) | 90 days after the booking ended (queued messages never) | daily 03:00 IST |
| Notifications | read: after 90 days; all: after 1 year | daily |
| Push tokens | revoked ones (sign-out, moved, dead) | daily |
| Check-in logs (`booking_checkin_logs`) | after 1 year (still append-only for everything else) | daily |
| Roadside requests | 90 days after close: contact name/phone, vehicle, address and description removed, GPS rounded to about 1 km | daily |
| Razorpay webhook events | after 180 days | daily |
| pg_cron run history (`cron.job_run_details`) | after 7 days | daily |

Kept: bookings, payments, refunds, ledger, `check_ins`, audit log, reviews.

Run it by hand (service role or SQL Editor): `select public.run_data_retention('all');` It returns how many rows each rule removed.

## Account deletion

When an admin approves a deletion request (`admin_decide_account_deletion`), the server:

1. **Refuses** if the customer has an active booking, a refund in progress, or an open roadside request.
2. **Profile:** blanks name, phone, email, receipt email and photo; turns WhatsApp off; clears preferences.
3. **Bookings:** kept for finance and GST, shown as "Deleted customer", with the driver phone and vehicle
   removed. QR codes are deleted.
4. **Deletes** their messages, notifications, push tokens, waitlist entries, sign-in codes and test-number
   entries.
5. **Roadside requests:** closed ones are stripped as described above. Customer reports are kept without
   the reporter.
6. **Login:** phone and email removed, banned, and sessions and identities deleted. The same number
   signing up again gets a new, empty account.

## On the phone

- **Customer app, on sign-out:** booking QR codes and the unfinished booking (name, phone, email) are
  removed, and code send times older than 1 hour are pruned. Settings, recent stations and the saved
  vehicle stay.
- **Old bookings:** after 90 days they show "Message history is kept for 90 days after a booking"
  instead of delivery status.
- **Business app, on sign-out:** the downloaded offline check-in lists are removed. Scans waiting to sync
  are never removed.

## Customer reports

Admin panel → **Customer reports** (permission `stations.manage`) lists "Report a problem" submissions with
station, type, message and date. **Acknowledge** and **Mark resolved** (with an optional note) are audited.

## Before launch: remove the demo accounts

`supabase/seed.sql` created two demo logins with the password `DemoPass#2026` on the hosted project. When you
have real owner and staff accounts, delete them in the Supabase dashboard (Authentication → Users), or ask
for a cleanup script. Their test stations can stay or go.
