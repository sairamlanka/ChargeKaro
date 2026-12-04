-- Customer sign-up / sign-in with Google (2026-11-21).
--
-- Google sign-in itself is Supabase Auth's Google provider (dashboard:
-- Authentication > Sign In / Providers > Google); nothing in this file turns
-- it on. A new Google user gets a profile from the existing
-- private.handle_new_auth_user trigger (name from Google's full_name, email
-- from Google, no phone: the app asks for the mobile when they first book).
-- An existing login with the same confirmed email gets Google linked to it
-- by Supabase, so it stays one account.
--
-- This file only marks the email as verified: Google has already confirmed
-- the address, so the "Verify your email" prompt and booking emails should
-- treat it like an address verified with our own code. Only when the
-- account's contact email (receipt_email, else email) is that Google address
-- and Google says it is verified.
--
-- Safe to re-run.

create or replace function private.mark_google_email_verified()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(trim(coalesce(new.identity_data ->> 'email', '')));
begin
  if new.provider <> 'google' or v_email = '' then
    return new;
  end if;
  if coalesce(new.identity_data ->> 'email_verified', 'false') not in ('true', 't') then
    return new;
  end if;
  update public.profiles
     set email_verified_at = now()
   where id = new.user_id
     and email_verified_at is null
     and lower(coalesce(receipt_email, email, '')) = v_email;
  return new;
end;
$$;

drop trigger if exists on_google_identity_verified on auth.identities;
create trigger on_google_identity_verified
  after insert or update of identity_data on auth.identities
  for each row execute function private.mark_google_email_verified();
