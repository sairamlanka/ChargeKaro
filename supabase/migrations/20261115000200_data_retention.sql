-- Data retention and complete account deletion (2026-11-15).
--
-- 1. Scheduled cleanup (pg_cron):
--      every 15 minutes  booking QR codes (30 min after the slot ends), sign-in
--                        codes (code wiped at expiry, row deleted after 24 h:
--                        the rate limits look back 24 h), demo message log (2 days)
--      daily 03:00 IST   customer messages (90 days after the booking), notifications
--                        (read: 90 days, all: 1 year), revoked push tokens,
--                        check-in logs (1 year), roadside contact details and exact
--                        GPS (90 days after close), Razorpay webhook events
--                        (180 days), pg_cron run history (7 days)
--    Bookings, payments, refunds, ledger and check_ins rows are never deleted.
-- 2. Approving an account deletion anonymises the customer everywhere and
--    blocks the login; anonymised bookings and payments stay for finance/GST.
-- 3. Admin list of customer reports ("Report a problem"), with a status action.

-------------------------------------------------------------------------------
-- Indexes for the cleanup
-------------------------------------------------------------------------------

create index if not exists notifications_created_idx on public.notifications (created_at);
create index if not exists booking_checkin_logs_created_idx on public.booking_checkin_logs (created_at);
create index if not exists payment_webhook_events_received_idx on public.payment_webhook_events (received_at);
create index if not exists booking_qr_tokens_booking_idx on public.booking_qr_tokens (booking_id);
create index if not exists phone_otp_codes_created_idx on public.phone_otp_codes (created_at);
create index if not exists device_tokens_revoked_idx on public.device_tokens (revoked_at) where revoked_at is not null;
create index if not exists customer_messages_created_idx on public.customer_messages (created_at);

-------------------------------------------------------------------------------
-- Check-in logs stay append-only, except for the retention job
-------------------------------------------------------------------------------

-- Like private.prevent_mutation, but a DELETE inside the retention job
-- (transaction-local app.retention = 'on') is allowed. Updates never are.
create or replace function private.prevent_mutation_except_retention()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and current_setting('app.retention', true) = 'on' then
    return old;
  end if;
  raise exception using
    errcode = 'PT403',
    message = 'immutable_record',
    detail = format('%s rows are append-only', tg_table_name);
end;
$$;

drop trigger booking_checkin_logs_immutable on public.booking_checkin_logs;
create trigger booking_checkin_logs_immutable before update or delete on public.booking_checkin_logs
  for each row execute function private.prevent_mutation_except_retention();

-------------------------------------------------------------------------------
-- Roadside requests: contact details can be removed after the job
-------------------------------------------------------------------------------

alter table public.assistance_requests
  alter column contact_phone drop not null,
  add column personal_data_removed_at timestamptz;

comment on column public.assistance_requests.personal_data_removed_at is
  'When contact details, vehicle number and address were removed and GPS rounded to about 1 km (90 days after close, or on account deletion).';

-- Contact details, vehicle number and address removed; GPS rounded to 2
-- decimals (about 1 km) so history and maps still work. Closed requests only.
create or replace function private.strip_assistance_request(p_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.assistance_requests
     set contact_phone = null, contact_name = null, vehicle_number = null, vehicle_make_model = null,
         address_text = null, landmark = null, description = null,
         latitude = round(latitude, 2), longitude = round(longitude, 2),
         personal_data_removed_at = now()
   where id = p_id and closed_at is not null and personal_data_removed_at is null;
$$;

-------------------------------------------------------------------------------
-- 1. Cleanup
-------------------------------------------------------------------------------

-- Every 15 minutes: short-lived data.
create or replace function private.retention_frequent()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_qr int;
  v_otp_wiped int;
  v_otp_deleted int;
  v_dev int;
begin
  -- Booking QR codes: 30 minutes after the slot ends (check-in, and a
  -- manager override of an expired code, are over by then). Codes replaced
  -- by a newer one go after an hour (the reissue limit counts the last hour).
  delete from public.booking_qr_tokens t
   using public.bookings b
   where b.id = t.booking_id
     and (upper(b.period) < now() - interval '30 minutes'
          or (t.revoked_at is not null and t.issued_at < now() - interval '1 hour'));
  get diagnostics v_qr = row_count;

  -- Sign-in codes: nothing about the code survives expiry, use or cancel.
  update public.phone_otp_codes
     set code_hash = '', salt = '', code_enc = null
   where code_hash <> '' and (expires_at < now() or used_at is not null or cancelled_at is not null);
  get diagnostics v_otp_wiped = row_count;
  -- Rows (phone, time, hashed IP/device) only feed the 24 h rate limits.
  delete from public.phone_otp_codes where created_at < now() - interval '24 hours';
  get diagnostics v_otp_deleted = row_count;

  delete from public.dev_message_log where created_at < now() - interval '2 days';
  get diagnostics v_dev = row_count;

  return jsonb_build_object('qr_tokens', v_qr, 'otp_codes_wiped', v_otp_wiped, 'otp_rows_deleted', v_otp_deleted,
                            'dev_messages', v_dev);
end;
$$;

-- Daily: history that is only useful for a while.
create or replace function private.retention_daily()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_messages int;
  v_notifications int;
  v_tokens int;
  v_logs int;
  v_roadside int := 0;
  v_webhooks int;
  v_cron int := 0;
  r record;
begin
  -- Customer messages: 90 days after the booking ended (or was created).
  -- Queued and in-flight messages are never touched.
  delete from public.customer_messages m
   where m.id in (
     select m2.id from public.customer_messages m2
       left join public.bookings b on b.id = m2.booking_id
      where m2.status in ('sent', 'skipped', 'failed')
        and coalesce(upper(b.period), m2.created_at) < now() - interval '90 days'
        and m2.created_at < now() - interval '90 days'
      limit 20000);
  get diagnostics v_messages = row_count;

  delete from public.notifications
   where id in (select id from public.notifications
                 where (read_at is not null and created_at < now() - interval '90 days')
                    or created_at < now() - interval '1 year'
                 limit 20000);
  get diagnostics v_notifications = row_count;

  -- Push tokens are never used once revoked (sign-out, moved, or dead).
  delete from public.device_tokens where revoked_at is not null;
  get diagnostics v_tokens = row_count;

  perform set_config('app.retention', 'on', true);
  delete from public.booking_checkin_logs
   where id in (select id from public.booking_checkin_logs where created_at < now() - interval '1 year' limit 20000);
  get diagnostics v_logs = row_count;
  perform set_config('app.retention', 'off', true);

  -- Roadside requests: contact details and exact GPS, 90 days after close.
  for r in select id from public.assistance_requests
            where closed_at < now() - interval '90 days' and personal_data_removed_at is null
            limit 5000
  loop
    perform private.strip_assistance_request(r.id);
    v_roadside := v_roadside + 1;
  end loop;

  -- Razorpay events are only kept to ignore re-sent webhooks.
  delete from public.payment_webhook_events
   where received_at < now() - interval '180 days' and status in ('processed', 'ignored', 'failed');
  get diagnostics v_webhooks = row_count;

  -- pg_cron's own run history (one row per job run).
  if to_regclass('cron.job_run_details') is not null then
    execute 'delete from cron.job_run_details where end_time < now() - interval ''7 days''';
    get diagnostics v_cron = row_count;
  end if;

  return jsonb_build_object('customer_messages', v_messages, 'notifications', v_notifications,
                            'revoked_push_tokens', v_tokens, 'checkin_logs', v_logs, 'roadside_requests', v_roadside,
                            'webhook_events', v_webhooks, 'cron_runs', v_cron);
end;
$$;

-- Service role / scheduler: run the cleanup ('frequent', 'daily' or 'all').
create or replace function public.run_data_retention(p_kind text default 'all')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_out jsonb := '{}'::jsonb;
begin
  if p_kind not in ('frequent', 'daily', 'all') then
    perform private.raise_error(422, 'invalid_kind');
  end if;
  if p_kind in ('frequent', 'all') then
    v_out := v_out || private.retention_frequent();
  end if;
  if p_kind in ('daily', 'all') then
    v_out := v_out || private.retention_daily();
  end if;
  return v_out;
end;
$$;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('chargekaro-retention-frequent', '*/15 * * * *', 'select public.run_data_retention(''frequent'')');
    -- 21:30 UTC = 03:00 IST
    perform cron.schedule('chargekaro-retention-daily', '30 21 * * *', 'select public.run_data_retention(''daily'')');
  end if;
end;
$$;

-------------------------------------------------------------------------------
-- 2. Complete account deletion
-------------------------------------------------------------------------------

-- Removes a customer's personal data everywhere and blocks the login.
-- Bookings, payments and refunds stay (anonymised) for finance and GST.
create or replace function private.anonymise_customer(p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phones text[];
  r record;
begin
  select array_remove(array[p.phone, '+' || u.phone], null) into v_phones
    from public.profiles p left join auth.users u on u.id = p.id
   where p.id = p_user;

  update public.profiles
     set full_name = null, phone = null, email = null, receipt_email = null, avatar_path = null,
         whatsapp_opt_in = false, whatsapp_opt_in_at = null, notification_prefs = '{}'::jsonb,
         deleted_at = coalesce(deleted_at, now())
   where id = p_user;

  update public.bookings
     set customer_display_name = 'Deleted customer', driver_phone = null, vehicle_label = null
   where customer_id = p_user;
  delete from public.booking_qr_tokens t using public.bookings b where b.id = t.booking_id and b.customer_id = p_user;

  delete from public.customer_messages where recipient_id = p_user;
  delete from public.notifications where recipient_id = p_user;
  delete from public.device_tokens where user_id = p_user;
  delete from public.station_waitlist where customer_id = p_user;
  update public.customer_reports set reporter_id = null where reporter_id = p_user;
  if coalesce(array_length(v_phones, 1), 0) > 0 then
    delete from public.phone_otp_codes where phone = any (v_phones);
    delete from public.messaging_test_numbers where phone = any (v_phones);
  end if;

  for r in select id from public.assistance_requests where customer_id = p_user and closed_at is not null loop
    perform private.strip_assistance_request(r.id);
  end loop;

  -- The login: no phone or email (the same number signing up again gets a
  -- new, empty account), no sessions, and banned where Supabase Auth supports it.
  update auth.users set phone = null, email = null, raw_user_meta_data = '{}'::jsonb where id = p_user;
  if exists (select 1 from information_schema.columns where table_schema = 'auth' and table_name = 'users' and column_name = 'banned_until') then
    execute format('update auth.users set banned_until = ''infinity'' where id = %L', p_user);
  end if;
  if to_regclass('auth.identities') is not null then
    execute format('delete from auth.identities where user_id = %L', p_user);
  end if;
  if to_regclass('auth.sessions') is not null then
    execute format('delete from auth.sessions where user_id = %L', p_user);
  end if;
  if to_regclass('auth.refresh_tokens') is not null then
    execute format('delete from auth.refresh_tokens where user_id = %L', p_user::text);
  end if;
end;
$$;

-- Same as 20261107000200, plus: refused while a refund is pending or a
-- roadside request is open, and approval anonymises everything.
create or replace function public.admin_decide_account_deletion(p_request_id uuid, p_approve boolean, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.account_deletion_requests;
begin
  perform private.require_platform_permission('users.manage');
  if char_length(trim(coalesce(p_note, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  select * into v_d from public.account_deletion_requests where id = p_request_id for update;
  if not found then
    perform private.raise_error(404, 'request_not_found');
  end if;
  if v_d.status <> 'pending' then
    perform private.raise_error(409, 'request_already_decided');
  end if;
  if p_approve then
    if exists (select 1 from public.bookings where customer_id = v_d.user_id
                 and status in ('payment_pending', 'confirmed', 'arrived', 'in_progress')) then
      perform private.raise_error(409, 'deletion_blocked', 'The customer still has active bookings');
    end if;
    if exists (select 1 from public.refunds r join public.bookings b on b.id = r.booking_id
                where b.customer_id = v_d.user_id and r.status in ('requested', 'processing')) then
      perform private.raise_error(409, 'deletion_blocked', 'The customer has a refund in progress');
    end if;
    if exists (select 1 from public.assistance_requests where customer_id = v_d.user_id and closed_at is null) then
      perform private.raise_error(409, 'deletion_blocked', 'The customer has an open roadside request');
    end if;
    perform private.anonymise_customer(v_d.user_id);
  end if;
  update public.account_deletion_requests
     set status = case when p_approve then 'completed' else 'cancelled' end, processed_at = now()
   where id = p_request_id;
  perform private.write_audit(case when p_approve then 'users.deletion_approved' else 'users.deletion_rejected' end,
                              'profiles', v_d.user_id::text, null, null, p_note,
                              jsonb_build_object('request_id', p_request_id));
  if not p_approve then
    perform private.notify(v_d.user_id, 'system', 'account.deletion_rejected', 'Account deletion request closed',
                           p_note, jsonb_build_object('request_id', p_request_id), 'deletion_rejected:' || p_request_id);
  end if;
end;
$$;

-------------------------------------------------------------------------------
-- 3. Customer reports for the admin panel
-------------------------------------------------------------------------------

alter table public.customer_reports
  add column resolved_at timestamptz,
  add column resolved_by uuid references public.profiles (id),
  add column admin_note text check (admin_note is null or char_length(admin_note) <= 500);

-- Admin (stations.manage): reports, newest first, optionally by status.
create or replace function public.admin_list_customer_reports(p_status text default null, p_limit int default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('stations.manage');
  if p_status is not null and p_status not in ('open', 'acknowledged', 'resolved') then
    perform private.raise_error(422, 'invalid_status');
  end if;
  return coalesce((
    select jsonb_agg(x.row_data order by x.created_at desc)
      from (select r.created_at, jsonb_build_object(
                     'id', r.id, 'reference', r.reference, 'kind', r.kind, 'message', r.message, 'status', r.status,
                     'created_at', r.created_at, 'resolved_at', r.resolved_at, 'admin_note', r.admin_note,
                     'station_id', s.id, 'station_name', s.name, 'station_city', s.city,
                     'booking_reference', b.reference) as row_data
              from public.customer_reports r
              left join public.bookings b on b.id = r.booking_id
              left join public.stations s on s.id = coalesce(r.station_id, b.station_id)
             where p_status is null or r.status = p_status
             order by r.created_at desc
             limit least(greatest(coalesce(p_limit, 200), 1), 1000)) x), '[]'::jsonb);
end;
$$;

-- Admin (stations.manage): acknowledge or resolve a report (audited).
create or replace function public.admin_set_customer_report_status(p_id uuid, p_status text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old text;
begin
  perform private.require_platform_permission('stations.manage');
  if p_status not in ('open', 'acknowledged', 'resolved') then
    perform private.raise_error(422, 'invalid_status');
  end if;
  select status into v_old from public.customer_reports where id = p_id for update;
  if not found then
    perform private.raise_error(404, 'report_not_found');
  end if;
  update public.customer_reports
     set status = p_status,
         resolved_at = case when p_status = 'resolved' then now() end,
         resolved_by = case when p_status = 'resolved' then (select auth.uid()) end,
         admin_note = coalesce(nullif(trim(coalesce(p_note, '')), ''), admin_note)
   where id = p_id;
  perform private.write_audit('customer_reports.status', 'customer_reports', p_id::text,
                              jsonb_build_object('status', v_old), jsonb_build_object('status', p_status), p_note);
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke all on function
  private.prevent_mutation_except_retention(),
  private.strip_assistance_request(uuid),
  private.retention_frequent(),
  private.retention_daily(),
  private.anonymise_customer(uuid),
  public.run_data_retention(text),
  public.admin_list_customer_reports(text, int),
  public.admin_set_customer_report_status(uuid, text, text)
from public, anon, authenticated;

grant execute on function public.run_data_retention(text) to service_role;
grant execute on function
  public.admin_list_customer_reports(text, int),
  public.admin_set_customer_report_status(uuid, text, text)
to authenticated;
