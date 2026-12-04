-- One email = one account (2026-11-16).
--
-- Bug: a customer could save another account's email as their receipt email
-- (e.g. a phone account adding the address another account signs in with).
-- Rule from now on (case-insensitive, trimmed):
--   * an address is either one account's sign-in email (profiles.email, kept
--     in sync with auth.users) or one account's receipt email, never both and
--     never on two accounts;
--   * a customer saving an address used elsewhere gets 409 email_in_use
--     ("This email is already used by another account."), without saying which;
--   * when a login is created with an email (email sign-in, staff sign-up),
--     the login owns it: the same address is removed from any other account's
--     receipt email (audited).
-- Existing duplicates are resolved first: the account that signs in with the
-- email keeps it; between receipt emails, the verified one, else the oldest.
-- Every change is written to audit_logs (masked address), and the totals
-- are printed as NOTICEs.

create or replace function private.mask_email(p_email text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p_email is null then null
              else left(split_part(p_email, '@', 1), 2) || '***@' || split_part(p_email, '@', 2) end;
$$;

-------------------------------------------------------------------------------
-- 1. Existing data
-------------------------------------------------------------------------------

-- Receipt emails are stored lower-case and trimmed from now on.
update public.profiles
   set receipt_email = nullif(lower(trim(receipt_email)), '')
 where receipt_email is distinct from nullif(lower(trim(receipt_email)), '');

do $$
declare
  r record;
  v_owned int := 0;
  v_dupes int := 0;
begin
  -- a) A receipt email that is another account's sign-in email: the sign-in
  --    account keeps it.
  for r in
    select p.id, p.receipt_email
      from public.profiles p
     where p.receipt_email is not null and p.deleted_at is null
       and exists (select 1 from public.profiles q
                    where q.id <> p.id and q.deleted_at is null and lower(q.email) = p.receipt_email)
  loop
    update public.profiles set receipt_email = null where id = r.id;
    perform private.write_audit('profiles.duplicate_email_cleared', 'profiles', r.id::text, null, null,
      'Receipt email is another account''s sign-in email',
      jsonb_build_object('email', private.mask_email(r.receipt_email), 'kept_on', 'sign_in_account'));
    v_owned := v_owned + 1;
  end loop;

  -- b) The same receipt email on several accounts: keep it on the verified
  --    one, else the oldest account.
  for r in
    select id, receipt_email from (
      select p.id, p.receipt_email,
             row_number() over (partition by p.receipt_email
                                order by (p.email_verified_at is not null) desc, p.created_at, p.id) as rn
        from public.profiles p
       where p.receipt_email is not null and p.deleted_at is null) x
     where x.rn > 1
  loop
    update public.profiles set receipt_email = null where id = r.id;
    perform private.write_audit('profiles.duplicate_email_cleared', 'profiles', r.id::text, null, null,
      'Receipt email already used by another account',
      jsonb_build_object('email', private.mask_email(r.receipt_email), 'kept_on', 'verified_or_oldest_account'));
    v_dupes := v_dupes + 1;
  end loop;

  raise notice 'duplicate emails resolved: % receipt emails that were another account''s sign-in email, % repeated receipt emails',
    v_owned, v_dupes;
end;
$$;

-------------------------------------------------------------------------------
-- 2. Enforcement
-------------------------------------------------------------------------------

create unique index profiles_receipt_email_unique on public.profiles (receipt_email)
  where receipt_email is not null and deleted_at is null;

-- Before a profile's email or receipt email is saved.
create or replace function private.enforce_unique_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(nullif(trim(coalesce(new.email, '')), ''));
  r record;
begin
  new.receipt_email := lower(nullif(trim(coalesce(new.receipt_email, '')), ''));

  -- A receipt email chosen by the customer must not belong to anyone else.
  if new.receipt_email is not null
     and (tg_op = 'INSERT' or new.receipt_email is distinct from lower(coalesce(old.receipt_email, '')))
     and new.deleted_at is null
     and exists (select 1 from public.profiles q
                  where q.id <> new.id and q.deleted_at is null
                    and (lower(q.email) = new.receipt_email or q.receipt_email = new.receipt_email)) then
    perform private.raise_error(409, 'email_in_use', 'This email is already used by another account.');
  end if;

  -- A sign-in email (set by Auth) owns the address: any other account's
  -- receipt email with it goes.
  if v_email is not null and (tg_op = 'INSERT' or v_email is distinct from lower(coalesce(old.email, ''))) then
    for r in select q.id from public.profiles q where q.id <> new.id and q.receipt_email = v_email loop
      update public.profiles set receipt_email = null where id = r.id;
      perform private.write_audit('profiles.duplicate_email_cleared', 'profiles', r.id::text, null, null,
        'Address became another account''s sign-in email',
        jsonb_build_object('email', private.mask_email(v_email), 'kept_on', 'sign_in_account'));
    end loop;
  end if;
  return new;
end;
$$;

create trigger profiles_email_unique before insert or update of email, receipt_email on public.profiles
  for each row execute function private.enforce_unique_email();

-- Email sign-in: the account that already uses this address, by sign-in
-- email first, else by VERIFIED receipt email (never a second account).
create or replace function public.auth_user_id_for_email(p_email text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select u.id from auth.users u
      where lower(u.email) = lower(trim(coalesce(p_email, '')))
      order by u.created_at limit 1),
    (select p.id from public.profiles p
      where p.receipt_email = lower(trim(coalesce(p_email, '')))
        and p.email_verified_at is not null and p.deleted_at is null
      order by p.created_at limit 1));
$$;

-------------------------------------------------------------------------------
-- 3. Phone numbers: one per account as well
-------------------------------------------------------------------------------

-- Auth already keeps phone numbers unique per login, and profiles copy them;
-- this index makes the profile side explicit. Duplicates (none expected) are
-- reported and the index is skipped so the migration never fails on data.
do $$
declare
  v_dupes int;
begin
  select count(*) into v_dupes from (
    select phone from public.profiles where phone is not null and deleted_at is null group by phone having count(*) > 1) d;
  if v_dupes = 0 then
    create unique index profiles_phone_unique on public.profiles (phone) where phone is not null and deleted_at is null;
  else
    raise notice 'profiles_phone_unique NOT created: % phone numbers are on more than one account; resolve them in Admin first', v_dupes;
  end if;
end;
$$;

revoke all on function private.mask_email(text), private.enforce_unique_email() from public, anon, authenticated;
