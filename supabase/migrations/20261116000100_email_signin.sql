-- Customer sign-in by email code (2026-11-16), while WhatsApp and SMS are
-- switched off (WHATSAPP_ENABLED / SMS_ENABLED). The email-otp Edge Function
-- sends a 6-digit code by email and signs the customer in with their email.
-- The mobile number they typed is kept on the login as UNCONFIRMED
-- (phone_confirmed_at null) so bookings and stations still have it.
--   email_otp_codes: salted hash only, 10 minutes, single use, 5 tries.
--   Code wiped at expiry, row deleted after 24 h (retention job).

create table public.email_otp_codes (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(email) and char_length(email) <= 254),
  code_hash text not null,
  salt text not null,
  attempts int not null default 0,
  expires_at timestamptz not null,
  used_at timestamptz,
  cancelled_at timestamptz,
  ip_hash text,
  device_hash text,
  created_at timestamptz not null default now()
);

comment on table public.email_otp_codes is
  'Sign-in codes sent by the email-otp Edge Function. Salted hash only. Service role only.';

create index email_otp_codes_email_idx on public.email_otp_codes (email, created_at desc);
create index email_otp_codes_ip_idx on public.email_otp_codes (ip_hash, created_at desc) where ip_hash is not null;
create index email_otp_codes_device_idx on public.email_otp_codes (device_hash, created_at desc) where device_hash is not null;
create index email_otp_codes_created_idx on public.email_otp_codes (created_at);

alter table public.email_otp_codes enable row level security;

create or replace function public.email_otp_register_failure(p_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v int;
begin
  update public.email_otp_codes
     set attempts = attempts + 1,
         cancelled_at = case when attempts + 1 >= 5 then now() else cancelled_at end
   where id = p_id
  returning attempts into v;
  return coalesce(v, 0);
end;
$$;

create or replace function public.email_otp_mark_used(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.email_otp_codes
     set used_at = now(), code_hash = '', salt = ''
   where id = p_id and used_at is null and cancelled_at is null and expires_at > now();
  return found;
end;
$$;

-- Service role: the login with this email (any case), oldest first.
create or replace function public.auth_user_id_for_email(p_email text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select u.id from auth.users u
   where lower(u.email) = lower(trim(coalesce(p_email, '')))
   order by u.created_at
   limit 1;
$$;

-- Service role, after a correct email code: the address is verified.
create or replace function public.mark_signin_email_verified(p_user uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.profiles
     set email_verified_at = now()
   where id = p_user and lower(coalesce(receipt_email, email, '')) = lower(coalesce(email, ''));
$$;

-------------------------------------------------------------------------------
-- Retention and account deletion also cover email sign-in codes
-------------------------------------------------------------------------------

create or replace function private.retention_email_codes()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_wiped int;
  v_deleted int;
  v_signin_wiped int;
  v_signin_deleted int;
begin
  update public.email_verification_codes
     set code_hash = '', salt = ''
   where code_hash <> '' and (expires_at < now() or used_at is not null or cancelled_at is not null);
  get diagnostics v_wiped = row_count;
  delete from public.email_verification_codes where created_at < now() - interval '24 hours';
  get diagnostics v_deleted = row_count;
  update public.email_otp_codes
     set code_hash = '', salt = ''
   where code_hash <> '' and (expires_at < now() or used_at is not null or cancelled_at is not null);
  get diagnostics v_signin_wiped = row_count;
  delete from public.email_otp_codes where created_at < now() - interval '24 hours';
  get diagnostics v_signin_deleted = row_count;
  return jsonb_build_object('email_codes_wiped', v_wiped, 'email_codes_deleted', v_deleted,
                            'signin_codes_wiped', v_signin_wiped, 'signin_codes_deleted', v_signin_deleted);
end;
$$;

create or replace function private.delete_email_codes_on_anonymise()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.deleted_at is not null and old.deleted_at is null then
    delete from public.email_verification_codes where user_id = new.id;
    delete from public.email_otp_codes
     where email in (lower(coalesce(old.email, '')), lower(coalesce(old.receipt_email, '')));
  end if;
  return null;
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke all on public.email_otp_codes from public, anon, authenticated;
grant all on public.email_otp_codes to service_role;

revoke all on function
  public.email_otp_register_failure(uuid),
  public.email_otp_mark_used(uuid),
  public.auth_user_id_for_email(text),
  public.mark_signin_email_verified(uuid)
from public, anon, authenticated;

grant execute on function
  public.email_otp_register_failure(uuid),
  public.email_otp_mark_used(uuid),
  public.auth_user_id_for_email(text),
  public.mark_signin_email_verified(uuid)
to service_role;
