-- WhatsApp + MSG91 phone OTP and WhatsApp-first customer messages (2026-11-14).
--
--   1. phone_otp_codes: one row per code the phone-otp Edge Function sends.
--      Only a salted SHA-256 hash of the code is kept, plus the code
--      encrypted with a server key (so "Send by SMS instead" can send the
--      same code); the encrypted copy is cleared once the code is used,
--      cancelled or replaced.
--   2. messaging_test_numbers: in MESSAGING_MODE=demo only these numbers get
--      WhatsApp messages or (mock) SMS.
--   3. dev_message_log: what the demo mock SMS sender "sent" (masked phone).
--   4. Customer messages: booking confirmed/cancelled and refunds go by
--      WhatsApp first; reminders by WhatsApp only when the customer has no
--      push token. SMS fallbacks are queued by the dispatcher.
--
-- All new tables: RLS on, no policies, no anon/authenticated grants.

-------------------------------------------------------------------------------
-- 1. OTP codes
-------------------------------------------------------------------------------

create table public.phone_otp_codes (
  id uuid primary key default gen_random_uuid(),
  phone text not null check (phone ~ '^\+[1-9][0-9]{7,14}$'),
  code_hash text not null,
  salt text not null,
  code_enc text,
  channel_sent text[] not null default '{}',
  whatsapp_message_id text,
  sms_message_id text,
  delivery_status text,
  delivery_error text,
  attempts int not null default 0,
  expires_at timestamptz not null,
  used_at timestamptz,
  cancelled_at timestamptz,
  sms_resent_at timestamptz,
  ip_hash text,
  device_hash text,
  created_at timestamptz not null default now()
);

comment on table public.phone_otp_codes is
  'Phone sign-in codes sent by the phone-otp Edge Function. Code stored only as a salted hash (+ encrypted copy while active). Service role only.';

create index phone_otp_codes_phone_idx on public.phone_otp_codes (phone, created_at desc);
create index phone_otp_codes_ip_idx on public.phone_otp_codes (ip_hash, created_at desc) where ip_hash is not null;
create index phone_otp_codes_device_idx on public.phone_otp_codes (device_hash, created_at desc) where device_hash is not null;
create index phone_otp_codes_wamid_idx on public.phone_otp_codes (whatsapp_message_id) where whatsapp_message_id is not null;

alter table public.phone_otp_codes enable row level security;

-- Counts one wrong try; 5 wrong tries cancel the code. Returns the new count.
create or replace function public.phone_otp_register_failure(p_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_attempts int;
begin
  update public.phone_otp_codes
     set attempts = attempts + 1,
         cancelled_at = case when attempts + 1 >= 5 then now() else cancelled_at end,
         code_enc = case when attempts + 1 >= 5 then null else code_enc end
   where id = p_id
  returning attempts into v_attempts;
  return coalesce(v_attempts, 0);
end;
$$;

-- Marks a code used exactly once. False when it was already used/cancelled/expired.
create or replace function public.phone_otp_mark_used(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.phone_otp_codes
     set used_at = now(), code_enc = null
   where id = p_id and used_at is null and cancelled_at is null and expires_at > now();
  return found;
end;
$$;

-------------------------------------------------------------------------------
-- 2. Test numbers (demo mode allowlist)
-------------------------------------------------------------------------------

create table public.messaging_test_numbers (
  phone text primary key check (phone ~ '^\+[1-9][0-9]{7,14}$'),
  label text,
  created_at timestamptz not null default now()
);

comment on table public.messaging_test_numbers is
  'MESSAGING_MODE=demo: only these numbers receive WhatsApp or mock SMS. Add with: insert into public.messaging_test_numbers (phone, label) values (''+91XXXXXXXXXX'', ''me'');';

alter table public.messaging_test_numbers enable row level security;

create or replace function public.messaging_is_test_number(p_phone text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.messaging_test_numbers where phone = p_phone);
$$;

-------------------------------------------------------------------------------
-- 3. Demo message log
-------------------------------------------------------------------------------

create table public.dev_message_log (
  id bigint generated always as identity primary key,
  phone_masked text not null,
  channel text not null check (channel in ('sms', 'whatsapp')),
  template text,
  body text,
  provider_message_id text,
  created_at timestamptz not null default now()
);

comment on table public.dev_message_log is
  'MESSAGING_MODE=demo only: messages the mock SMS sender (and demo WhatsApp) would send, for allowlisted test numbers. Rows older than 2 days are deleted.';

create index dev_message_log_created_idx on public.dev_message_log (created_at desc);

alter table public.dev_message_log enable row level security;

create or replace function public.log_dev_message(
  p_phone_masked text, p_channel text, p_template text, p_body text, p_provider_message_id text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.dev_message_log where created_at < now() - interval '2 days';
  insert into public.dev_message_log (phone_masked, channel, template, body, provider_message_id)
  values (left(p_phone_masked, 20), p_channel, left(p_template, 80), left(p_body, 2000), left(p_provider_message_id, 200));
end;
$$;

-------------------------------------------------------------------------------
-- 4. WhatsApp-first customer messages
-------------------------------------------------------------------------------

alter table public.customer_messages
  add column delivery_status text,
  add column delivery_updated_at timestamptz;

comment on column public.customer_messages.delivery_status is
  'Provider delivery report (WhatsApp webhook: sent, delivered, read, failed).';

create index customer_messages_provider_idx on public.customer_messages (provider_message_id) where provider_message_id is not null;
create index customer_messages_whatsapp_watch_idx on public.customer_messages (sent_at)
  where channel = 'whatsapp' and status = 'sent';

-- Same rules as before for who gets what; the phone channel now depends on
-- the template: booking confirmed/cancelled and refunds by WhatsApp first,
-- reminders by WhatsApp only when the customer has no push token, all other
-- updates by SMS as before. Email is unchanged.
create or replace function private.enqueue_booking_messages(p_booking uuid, p_template text, p_dedupe text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_customer uuid;
  v_profile public.profiles;
  v_payload jsonb;
  v_email text;
  v_channel public.message_channel;
begin
  select customer_id into v_customer from public.bookings where id = p_booking;
  select * into v_profile from public.profiles where id = v_customer;
  if not found or v_profile.deleted_at is not null then
    return;
  end if;
  if p_template = 'booking_reminder' and coalesce((v_profile.notification_prefs ->> 'reminders')::boolean, true) = false then
    return;
  end if;
  if p_template in ('checked_in', 'charging_started', 'charging_completed')
     and coalesce((v_profile.notification_prefs ->> 'status_updates')::boolean, true) = false then
    return;
  end if;
  v_payload := private.booking_message_payload(p_booking);
  if v_profile.phone is not null then
    v_channel := case
      when p_template in ('booking_confirmed', 'booking_cancelled', 'refund_initiated', 'refund_processed') then 'whatsapp'
      when p_template = 'booking_reminder' then
        case when exists (select 1 from public.device_tokens t
                           where t.user_id = v_customer and t.app = 'retailer' and t.revoked_at is null)
             then null else 'whatsapp' end
      else 'sms'
    end;
    if v_channel is not null then
      insert into public.customer_messages (recipient_id, booking_id, channel, template, destination, payload, dedupe_key)
      values (v_customer, p_booking, v_channel, p_template, v_profile.phone, v_payload, v_channel::text || ':' || p_dedupe)
      on conflict (dedupe_key) do nothing;
    end if;
  end if;
  v_email := coalesce(v_profile.receipt_email, v_profile.email);
  if v_email is not null and coalesce((v_profile.notification_prefs ->> 'email_receipts')::boolean, true) then
    insert into public.customer_messages (recipient_id, booking_id, channel, template, destination, payload, dedupe_key)
    values (v_customer, p_booking, 'email', p_template, v_email, v_payload, 'email:' || p_dedupe)
    on conflict (dedupe_key) do nothing;
  end if;
end;
$$;

-- SMS fallback for one WhatsApp message. Booking confirmed/cancelled always
-- fall back to SMS; refunds only when no email went for the same event;
-- reminders never. Dedupe key sms:<same key> makes it happen once.
create or replace function private.queue_sms_fallback(p_m public.customer_messages)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_base text := substr(p_m.dedupe_key, length('whatsapp:') + 1);
begin
  if p_m.channel <> 'whatsapp' or p_m.dedupe_key not like 'whatsapp:%' then
    return false;
  end if;
  if p_m.template in ('refund_initiated', 'refund_processed') then
    if exists (select 1 from public.customer_messages where dedupe_key = 'email:' || v_base) then
      return false;
    end if;
  elsif p_m.template not in ('booking_confirmed', 'booking_cancelled') then
    return false;
  end if;
  insert into public.customer_messages (recipient_id, booking_id, channel, template, destination, payload, dedupe_key)
  values (p_m.recipient_id, p_m.booking_id, 'sms', p_m.template, p_m.destination, p_m.payload, 'sms:' || v_base)
  on conflict (dedupe_key) do nothing;
  return found;
end;
$$;

-- Service role: fallback for a WhatsApp message that failed to send.
create or replace function public.queue_customer_message_fallback(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_m public.customer_messages;
begin
  select * into v_m from public.customer_messages where id = p_id;
  if not found then
    return false;
  end if;
  return private.queue_sms_fallback(v_m);
end;
$$;

-- Service role (each dispatcher run): SMS for WhatsApp messages that the
-- webhook reported failed, or that were not delivered within 2 minutes.
create or replace function public.enqueue_whatsapp_fallbacks()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.customer_messages;
  v_n int := 0;
begin
  for r in
    select * from public.customer_messages m
     where m.channel = 'whatsapp' and m.status = 'sent'
       and m.sent_at > now() - interval '1 day'
       and (m.delivery_status = 'failed'
            or (m.sent_at < now() - interval '2 minutes' and coalesce(m.delivery_status, '') not in ('delivered', 'read')))
       and not exists (select 1 from public.customer_messages s
                        where s.dedupe_key = 'sms:' || substr(m.dedupe_key, length('whatsapp:') + 1))
     limit 200
  loop
    if private.queue_sms_fallback(r) then
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

-- Service role (whatsapp-webhook): records a WhatsApp delivery report on
-- the customer message or OTP row with that message id. Statuses only move
-- forward (sent < delivered < read); failed always wins.
create or replace function public.record_whatsapp_status(p_message_id text, p_status text, p_error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rank jsonb := '{"sent": 1, "delivered": 2, "read": 3, "failed": 9}'::jsonb;
  v_messages int;
  v_otp uuid;
begin
  if p_status is null or not (v_rank ? p_status) or coalesce(p_message_id, '') = '' then
    return jsonb_build_object('updated', 0);
  end if;
  update public.customer_messages
     set delivery_status = p_status, delivery_updated_at = now(),
         last_error = case when p_status = 'failed' then left(p_error, 500) else last_error end
   where provider_message_id = p_message_id and channel = 'whatsapp'
     and coalesce((v_rank ->> delivery_status)::int, 0) < (v_rank ->> p_status)::int;
  get diagnostics v_messages = row_count;
  update public.phone_otp_codes
     set delivery_status = p_status,
         delivery_error = case when p_status = 'failed' then left(p_error, 200) else delivery_error end
   where whatsapp_message_id = p_message_id
     and coalesce((v_rank ->> delivery_status)::int, 0) < (v_rank ->> p_status)::int
  returning id into v_otp;
  return jsonb_build_object('updated', v_messages + case when v_otp is null then 0 else 1 end, 'otp_id', v_otp);
end;
$$;

-------------------------------------------------------------------------------
-- Grants: service role only
-------------------------------------------------------------------------------

revoke all on public.phone_otp_codes, public.messaging_test_numbers, public.dev_message_log from public, anon, authenticated;
grant all on public.phone_otp_codes, public.messaging_test_numbers, public.dev_message_log to service_role;
grant usage, select on sequence public.dev_message_log_id_seq to service_role;

revoke all on function
  public.phone_otp_register_failure(uuid),
  public.phone_otp_mark_used(uuid),
  public.messaging_is_test_number(text),
  public.log_dev_message(text, text, text, text, text),
  public.queue_customer_message_fallback(uuid),
  public.enqueue_whatsapp_fallbacks(),
  public.record_whatsapp_status(text, text, text),
  private.queue_sms_fallback(public.customer_messages)
from public, anon, authenticated;

grant execute on function
  public.phone_otp_register_failure(uuid),
  public.phone_otp_mark_used(uuid),
  public.messaging_is_test_number(text),
  public.log_dev_message(text, text, text, text, text),
  public.queue_customer_message_fallback(uuid),
  public.enqueue_whatsapp_fallbacks(),
  public.record_whatsapp_status(text, text, text)
to service_role;
