-- Customer email verification (2026-11-15).
--   * profiles.email_verified_at: set when the customer types the 6-digit
--     code from the email-verify Edge Function; cleared whenever their
--     contact email (receipt_email, else email) changes.
--   * Booking emails go only to a verified contact email. Bookings work either
--     way; an unverified address simply gets no emails.
--   * email_verification_codes: like phone_otp_codes (salted hash only,
--     10-minute expiry, single use, 5 tries). Code wiped at expiry, row
--     deleted after 24 h by the retention job.

alter table public.profiles add column email_verified_at timestamptz;

comment on column public.profiles.email_verified_at is
  'When the contact email (receipt_email, else email) was verified with a code. Cleared when it changes.';

create or replace function private.reset_email_verification()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if lower(coalesce(new.receipt_email, new.email, '')) is distinct from lower(coalesce(old.receipt_email, old.email, '')) then
    new.email_verified_at := null;
  end if;
  return new;
end;
$$;

create trigger profiles_email_verification before update of email, receipt_email on public.profiles
  for each row execute function private.reset_email_verification();

-------------------------------------------------------------------------------
-- Codes
-------------------------------------------------------------------------------

create table public.email_verification_codes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  email text not null check (char_length(email) <= 254),
  code_hash text not null,
  salt text not null,
  attempts int not null default 0,
  expires_at timestamptz not null,
  used_at timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now()
);

comment on table public.email_verification_codes is
  'Email verification codes sent by the email-verify Edge Function. Salted hash only. Service role only.';

create index email_verification_codes_user_idx on public.email_verification_codes (user_id, created_at desc);
create index email_verification_codes_created_idx on public.email_verification_codes (created_at);

alter table public.email_verification_codes enable row level security;

create or replace function public.email_code_register_failure(p_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v int;
begin
  update public.email_verification_codes
     set attempts = attempts + 1,
         cancelled_at = case when attempts + 1 >= 5 then now() else cancelled_at end
   where id = p_id
  returning attempts into v;
  return coalesce(v, 0);
end;
$$;

-- Marks the code used and the email verified, only if the customer's contact
-- email is still the one the code was sent to.
create or replace function public.confirm_email_code(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code public.email_verification_codes;
begin
  update public.email_verification_codes
     set used_at = now(), code_hash = '', salt = ''
   where id = p_id and used_at is null and cancelled_at is null and expires_at > now()
  returning * into v_code;
  if not found then
    return false;
  end if;
  update public.profiles
     set email_verified_at = now()
   where id = v_code.user_id and lower(coalesce(receipt_email, email, '')) = lower(v_code.email);
  return found;
end;
$$;

-- The customer's contact email and whether it is verified (service role).
create or replace function public.customer_contact_email(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('email', coalesce(p.receipt_email, p.email), 'verified', p.email_verified_at is not null)
    from public.profiles p where p.id = p_user and p.deleted_at is null;
$$;

-------------------------------------------------------------------------------
-- Booking emails only to a verified address
-------------------------------------------------------------------------------

create or replace function private.skip_unverified_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.channel = 'email' and not exists (
       select 1 from public.profiles p
        where p.id = new.recipient_id and p.email_verified_at is not null
          and lower(coalesce(p.receipt_email, p.email, '')) = lower(new.destination)) then
    return null;
  end if;
  return new;
end;
$$;

create trigger customer_messages_verified_email before insert on public.customer_messages
  for each row execute function private.skip_unverified_email();

-- Same as 20261022000100, but nothing is queued to an unverified address:
-- the answer is {queued: false, reason: 'email_not_verified'} (not an error,
-- so a new address is still saved and can be verified next).
create or replace function public.resend_booking_email(p_booking_id uuid, p_email text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_email text := nullif(trim(coalesce(p_email, '')), '');
  v_n int;
begin
  select * into v_b from public.bookings where id = p_booking_id and customer_id = (select auth.uid());
  if not found then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if v_b.status not in ('confirmed', 'arrived', 'in_progress', 'completed') then
    perform private.raise_error(409, 'booking_not_confirmed', 'Only confirmed bookings have a confirmation email');
  end if;
  if v_email is not null then
    if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(v_email) > 254 then
      perform private.raise_error(422, 'invalid_email');
    end if;
    update public.profiles set receipt_email = v_email where id = v_b.customer_id;
  end if;
  if not exists (select 1 from public.profiles where id = v_b.customer_id and email_verified_at is not null
                   and coalesce(receipt_email, email) is not null) then
    return jsonb_build_object('queued', false, 'reason', 'email_not_verified');
  end if;
  select count(*) into v_n from public.customer_messages
   where booking_id = p_booking_id and channel = 'email' and created_at > now() - interval '1 hour';
  if v_n >= 4 then
    perform private.raise_error(409, 'rate_limited', 'Too many attempts; try again later');
  end if;
  perform private.enqueue_booking_messages(p_booking_id, 'booking_confirmed',
    'booking_confirmed:' || p_booking_id || ':resend:' || gen_random_uuid());
  return jsonb_build_object('queued', true);
end;
$$;

-------------------------------------------------------------------------------
-- Demo log can hold emails; retention and account deletion cover the codes
-------------------------------------------------------------------------------

alter table public.dev_message_log drop constraint dev_message_log_channel_check;
alter table public.dev_message_log add constraint dev_message_log_channel_check check (channel in ('sms', 'whatsapp', 'email'));

create or replace function private.retention_email_codes()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_wiped int;
  v_deleted int;
begin
  update public.email_verification_codes
     set code_hash = '', salt = ''
   where code_hash <> '' and (expires_at < now() or used_at is not null or cancelled_at is not null);
  get diagnostics v_wiped = row_count;
  delete from public.email_verification_codes where created_at < now() - interval '24 hours';
  get diagnostics v_deleted = row_count;
  return jsonb_build_object('email_codes_wiped', v_wiped, 'email_codes_deleted', v_deleted);
end;
$$;

-- Same as 20261115000200, plus email codes in the frequent run.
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
    v_out := v_out || private.retention_frequent() || private.retention_email_codes();
  end if;
  if p_kind in ('daily', 'all') then
    v_out := v_out || private.retention_daily();
  end if;
  return v_out;
end;
$$;

-- Account deletion: codes go with the account (anonymise_customer keeps the
-- profile row, so the cascade does not fire).
create or replace function private.delete_email_codes_on_anonymise()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.deleted_at is not null and old.deleted_at is null then
    delete from public.email_verification_codes where user_id = new.id;
  end if;
  return null;
end;
$$;

create trigger profiles_deleted_email_codes after update of deleted_at on public.profiles
  for each row execute function private.delete_email_codes_on_anonymise();

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke all on public.email_verification_codes from public, anon, authenticated;
grant all on public.email_verification_codes to service_role;

revoke all on function
  private.reset_email_verification(),
  private.skip_unverified_email(),
  private.retention_email_codes(),
  private.delete_email_codes_on_anonymise(),
  public.email_code_register_failure(uuid),
  public.confirm_email_code(uuid),
  public.customer_contact_email(uuid)
from public, anon, authenticated;

grant execute on function
  public.email_code_register_failure(uuid),
  public.confirm_email_code(uuid),
  public.customer_contact_email(uuid)
to service_role;
