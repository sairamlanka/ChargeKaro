# Roadside assistance

Customers with a breakdown ask nearby garages for help. Garages run in the
same Business app as charging stations; a business can offer charging,
roadside assistance, or both.

Migrations: `supabase/migrations/20261105000100..400_*.sql`. Tests:
`supabase/tests/assistance.test.mjs` (database) and
`packages/shared_models/test/assistance_test.dart` (models, against real RPC
output in `test/fixtures/assistance`).

## Flow

1. **Garage onboarding (Business app).** The owner picks Garage (or both) when
   creating the business, or later in More > What we offer. They add a garage
   (address, map pin, services, vehicle types, hours, jobs at once), upload an
   ID proof and a shop photo, and submit. Admin verifies it in Admin > Garages.
   Once verified, the garage can switch Online. An online garage gets
   requests only during its opening hours. To close for a while, the owner
   switches it off and picks until when (1 hour, 4 hours, until the shop
   opens next, a date and time, or until they turn it back on). The
   per-minute job puts it back online when that time passes
   (`set_garage_offline_until`, `garages.offline_until`).
2. **Request (Customer app).** Explore > "Breakdown? Get roadside help". The
   app takes GPS (or a pin set by hand), lists verified garages within 5 km,
   and the signed-in customer sends a request with the problem, vehicle and
   phone. Guests can browse but must sign in to send.
3. **Broadcast.** `create_assistance_request` sends an offer to every eligible
   garage within 5 km: verified, online, open now, below its job limit, and
   offering that service and vehicle type. Each round lasts
   `assistance_offer_timeout_seconds` (60).
4. **Accept.** `accept_assistance_offer` locks the request row, re-checks
   everything, and assigns the first garage. Other offers are withdrawn and
   those garages are told. A late accept gets `already_taken`.
5. **No answer.** When the round ends with nobody accepting, the request moves
   to `no_response`. The customer chooses to search 10 km, then 15 km
   (`expand_assistance_search`), or try again. Garages that ignored the offer
   get a strike; 3 in a row switches the garage offline.
6. **Job.** The garage moves the job through On the way, Arrived, Inspection,
   Estimate (customer approves in the app), Repair, Completed. While on the
   way, the Business app shares the garage's location every 15 s and the
   customer sees it on a map with the ETA.
7. **Cancel.** Either side can cancel with a reason (customers not once the
   repair has started). When the garage cancels, the customer taps "Find
   another garage" and a new round starts without that garage.
8. **Rating.** After completion the customer rates the garage (1 to 5).

Before a garage accepts it sees the problem, vehicle type, area and distance,
but not the customer's phone, vehicle number, landmark or exact pin.

Payment is between the customer and the garage in this version; ChargeKaro
records the estimate and final amount only.

## Roles

| Who | Can |
| --- | --- |
| Owner | Everything, including adding garages and members |
| Mechanic (new role) | Receive and handle requests for the garages they are assigned to |
| Platform admin | `garages.manage` (verify, reject, suspend, reactivate, review documents), `assistance.read_all`, `assistance.override` (cancel a request) |
| Compliance reviewer | `garages.manage` |

## Timeouts and app closure

- `public.run_assistance_jobs()` runs every minute (pg_cron job
  `chargekaro-assistance-jobs`): closes finished rounds (their offers expire)
  and closes requests left in `no_response` / `garage_cancelled` for
  `assistance_idle_close_minutes` (30).
- Every read of a request also closes an expired round, so the apps never
  wait for the cron.
- All state is on the server. Closing either app loses nothing: the customer
  app shows the open request on Explore when it starts, and the Business app
  rebuilds its inbox from `list_garage_requests`.
- Both apps listen on Supabase Realtime and also poll (customer every 10 s,
  garage every 15 s) in case Realtime drops.
- A retried "Send request" reuses the same `client_request_id`, so a dropped
  connection never creates two requests. A customer can have one open
  request at a time.

## Push notifications

Every event writes a row to `notifications` (category `assistance`), which the
in-app lists show. To push new offers to garages within seconds instead of on
the next per-minute dispatch, add one Vault secret on the hosted project
(SQL editor), next to the `cron_secret` from `docs/deployment.md`:

```sql
select vault.create_secret('https://<project-ref>.supabase.co/functions/v1', 'functions_base_url');
```

Push itself needs the Firebase setup in `docs/deployment.md` (business app
built with `FCM_ENABLED=true`). Without it, garages still get the ringing
pop-up while the Business app is open.

New offers (`assistance.new_offer`) and their withdrawal go out as data-only,
high-priority FCM messages. The Business app shows a full-screen alarm with
ChargeKaro's own sound (`res/raw/chargekaro_alert.wav`), not the phone
ringtone, until the garage answers or the offer ends, even when the app is
closed.

## Settings (`app_settings`)

| Key | Default |
| --- | --- |
| `assistance_offer_timeout_seconds` | 60 |
| `assistance_radii_km` | `[5, 10, 15]` |
| `assistance_auto_pause_after_ignored` | 3 |
| `assistance_idle_close_minutes` | 30 |
