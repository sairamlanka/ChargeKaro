-- WhatsApp opt-in (2026-11-15). Meta requires a customer's opt-in before a
-- business messages them on WhatsApp, so the channel order now follows it:
--   opted in      -> WhatsApp first, SMS as fallback (as in 20261114000100)
--   not opted in  -> SMS first; no WhatsApp (email still goes as before).
-- The customer ticks "Send OTP and booking updates on WhatsApp" before
-- booking or signing in, or turns it on later in Profile.
-- (The Edge Functions can still allow a WhatsApp fallback without opt-in
-- with WHATSAPP_FALLBACK_WITHOUT_OPT_IN=true; it is off by default.)

alter table public.profiles
  add column whatsapp_opt_in boolean not null default false,
  add column whatsapp_opt_in_at timestamptz;

comment on column public.profiles.whatsapp_opt_in is
  'Customer agreed to WhatsApp messages (sign-in codes and booking updates). Change only through set_whatsapp_opt_in.';

-- Customer: turn WhatsApp messages on or off for their own profile.
create or replace function public.set_whatsapp_opt_in(p_enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  update public.profiles
     set whatsapp_opt_in = coalesce(p_enabled, false),
         whatsapp_opt_in_at = case when coalesce(p_enabled, false) then now() else whatsapp_opt_in_at end
   where id = v_uid;
  return jsonb_build_object('whatsapp_opt_in', coalesce(p_enabled, false));
end;
$$;

-- Service role (phone-otp): has the login with this phone opted in?
create or replace function public.whatsapp_opt_in_for_phone(p_phone text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select p.whatsapp_opt_in from public.profiles p
                    where p.id = public.auth_user_id_for_phone(p_phone) and p.deleted_at is null), false);
$$;

-- Same rules as 20261114000100, but WhatsApp only for opted-in customers.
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
  v_has_push boolean;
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
    v_has_push := exists (select 1 from public.device_tokens t
                           where t.user_id = v_customer and t.app = 'retailer' and t.revoked_at is null);
    v_channel := case
      when p_template = 'booking_reminder' and v_has_push then null
      when p_template in ('booking_confirmed', 'booking_cancelled', 'refund_initiated', 'refund_processed', 'booking_reminder')
           and v_profile.whatsapp_opt_in then 'whatsapp'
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

-- WhatsApp fallback for an SMS that could not be sent: only when the
-- dispatcher allows it (WHATSAPP_FALLBACK_WITHOUT_OPT_IN) or the customer
-- opted in. Booking confirmed/cancelled only; dedupe whatsapp:<same key>.
create or replace function private.queue_whatsapp_fallback(p_m public.customer_messages, p_allow_without_opt_in boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_base text := substr(p_m.dedupe_key, length('sms:') + 1);
begin
  if p_m.channel <> 'sms' or p_m.dedupe_key not like 'sms:%' or p_m.dedupe_key like 'sms:driver:%'
     or p_m.template not in ('booking_confirmed', 'booking_cancelled') then
    return false;
  end if;
  if not coalesce(p_allow_without_opt_in, false)
     and not exists (select 1 from public.profiles where id = p_m.recipient_id and whatsapp_opt_in) then
    return false;
  end if;
  insert into public.customer_messages (recipient_id, booking_id, channel, template, destination, payload, dedupe_key)
  values (p_m.recipient_id, p_m.booking_id, 'whatsapp', p_m.template, p_m.destination, p_m.payload, 'whatsapp:' || v_base)
  on conflict (dedupe_key) do nothing;
  return found;
end;
$$;

-- Service role: fallback for a message that failed to send. WhatsApp -> SMS
-- as before; SMS -> WhatsApp only as described above.
drop function public.queue_customer_message_fallback(uuid);
create or replace function public.queue_customer_message_fallback(p_id uuid, p_allow_whatsapp_without_opt_in boolean default false)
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
  if v_m.channel = 'whatsapp' then
    return private.queue_sms_fallback(v_m);
  end if;
  if v_m.channel = 'sms' then
    return private.queue_whatsapp_fallback(v_m, p_allow_whatsapp_without_opt_in);
  end if;
  return false;
end;
$$;

revoke all on function
  public.set_whatsapp_opt_in(boolean),
  public.whatsapp_opt_in_for_phone(text),
  public.queue_customer_message_fallback(uuid, boolean),
  private.queue_whatsapp_fallback(public.customer_messages, boolean)
from public, anon, authenticated;

grant execute on function public.set_whatsapp_opt_in(boolean) to authenticated;
grant execute on function
  public.whatsapp_opt_in_for_phone(text),
  public.queue_customer_message_fallback(uuid, boolean)
to service_role;
