-- Security hardening, part 3 (2026-11-20).
--
-- 1. Two-factor sign-in (TOTP authenticator app) for platform staff (admin
--    app) and business owners. Supabase Auth issues an "aal2" token once the
--    second factor is verified. Platform permissions and owner rights now
--    need aal2 when:
--      * the user has a verified TOTP factor (always), or
--      * platform_settings.security.mfa_required is true (everyone in those
--        groups; turn on once every admin and owner has enrolled).
--    The apps make admins and owners enrol at their next sign-in.
-- 2. RLS / grant audit fixes: no TRUNCATE/REFERENCES/TRIGGER for client
--    roles, and anon cannot write any table directly.
-- 3. Dev OTP lockdown: if the local-only dev OTP helper
--    (supabase/dev/dev_otp.sql) was ever loaded on this project, its
--    public lookup now answers only for numbers in messaging_test_numbers,
--    is rate limited per IP, and every lookup is logged.
--
-- Safe to re-run.

-------------------------------------------------------------------------------
-- 1. MFA
-------------------------------------------------------------------------------

create or replace function private.has_verified_mfa(p_user uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_user is null or to_regclass('auth.mfa_factors') is null then
    return false;
  end if;
  return exists (select 1 from auth.mfa_factors f where f.user_id = p_user and f.status::text = 'verified');
end;
$$;

-- True when the caller's session meets the MFA rule above.
create or replace function private.mfa_ok()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select auth.jwt()) ->> 'aal', 'aal1') = 'aal2'
      or not (private.has_verified_mfa((select auth.uid()))
              or coalesce((private.setting('security') ->> 'mfa_required')::boolean, false));
$$;

create or replace function private.has_platform_permission(p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_platform_permission_for((select auth.uid()), p_permission) and private.mfa_ok();
$$;

create or replace function private.is_platform_staff()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.platform_staff where user_id = (select auth.uid()) and is_active)
     and private.mfa_ok();
$$;

create or replace function private.require_platform_permission(p_permission text)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if not private.has_platform_permission(p_permission) then
    if private.has_platform_permission_for((select auth.uid()), p_permission) then
      perform private.raise_error(403, 'mfa_required', 'Verify your authenticator code to continue');
    end if;
    perform private.raise_error(403, 'forbidden', format('Missing permission %s', p_permission));
  end if;
end;
$$;

-- Owner rights need MFA; manager and staff rights do not.
create or replace function private.business_role(p_business uuid)
returns public.business_member_role
language sql
stable
security definer
set search_path = ''
as $$
  select m.role from public.business_members m
   where m.business_id = p_business and m.user_id = (select auth.uid()) and m.status = 'active'
     and (m.role <> 'owner' or private.mfa_ok());
$$;

create or replace function private.has_station_permission(p_station uuid, p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.stations s
      join public.business_members m on m.business_id = s.business_id
     where s.id = p_station
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and ((m.role = 'owner' and private.mfa_ok())
            or (p_permission = any (m.permissions)
                and (m.role::text <> 'station_staff' or p_permission = any (private.staff_permission_ceiling()))
                and exists (select 1 from public.station_assignments a
                             where a.member_id = m.id and a.station_id = s.id)))
  );
$$;

create or replace function private.can_view_station(p_station uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.stations s
      join public.business_members m on m.business_id = s.business_id
     where s.id = p_station
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and ((m.role = 'owner' and private.mfa_ok())
            or exists (select 1 from public.station_assignments a where a.member_id = m.id and a.station_id = s.id))
  );
$$;

-- What the apps need to decide whether to ask for enrolment or a code.
create or replace function public.my_security_requirements()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select (select auth.uid()) as id)
  select jsonb_build_object(
    'is_platform_staff', exists (select 1 from public.platform_staff s, me where s.user_id = me.id and s.is_active),
    'is_business_owner', exists (select 1 from public.business_members m, me
                                  where m.user_id = me.id and m.status = 'active' and m.role = 'owner'),
    'has_verified_factor', private.has_verified_mfa((select id from me)),
    'aal', coalesce((select auth.jwt()) ->> 'aal', 'aal1'),
    'mfa_required_globally', coalesce((private.setting('security') ->> 'mfa_required')::boolean, false),
    -- The apps always ask admins and owners to enrol; this says whether the
    -- database already insists.
    'mfa_satisfied', private.mfa_ok())
  from me
  where (select id from me) is not null;
$$;

revoke execute on function public.my_security_requirements() from public, anon;
grant execute on function public.my_security_requirements() to authenticated;

-- Super admins can switch on "everyone must use MFA" from the SQL editor or
-- through this RPC (needs settings.manage, and an aal2 session itself).
create or replace function public.admin_set_mfa_required(p_required boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('settings.manage');
  if p_required and coalesce((select auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' then
    perform private.raise_error(409, 'enrol_first', 'Set up your own authenticator first');
  end if;
  update public.platform_settings
     set value = value || jsonb_build_object('mfa_required', coalesce(p_required, false)),
         updated_by = (select auth.uid()), updated_at = now()
   where key = 'security';
  perform private.write_audit('security.mfa_required', 'platform_settings', 'security', null,
    jsonb_build_object('mfa_required', p_required), null);
end;
$$;

revoke execute on function public.admin_set_mfa_required(boolean) from public, anon;
grant execute on function public.admin_set_mfa_required(boolean) to authenticated;

-- Lost phone: another admin removes someone's authenticator so they can set
-- it up again at the next sign-in. Platform staff need admins.manage;
-- business owners and other users need users.manage. Never your own.
create or replace function public.admin_reset_mfa(p_user uuid, p_reason text)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count int := 0;
begin
  if exists (select 1 from public.platform_staff where user_id = p_user) then
    perform private.require_platform_permission('admins.manage');
  else
    perform private.require_platform_permission('users.manage');
  end if;
  if p_user = (select auth.uid()) then
    perform private.raise_error(422, 'cannot_reset_self', 'Ask another admin to reset your two-step sign-in');
  end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  if to_regclass('auth.mfa_factors') is not null then
    delete from auth.mfa_factors where user_id = p_user;
    get diagnostics v_count = row_count;
  end if;
  perform private.write_audit('security.mfa_reset', 'profiles', p_user::text, null,
    jsonb_build_object('factors_removed', v_count), p_reason);
  return v_count;
end;
$$;

revoke execute on function public.admin_reset_mfa(uuid, text) from public, anon;
grant execute on function public.admin_reset_mfa(uuid, text) to authenticated;

-------------------------------------------------------------------------------
-- 2. Grant audit
-------------------------------------------------------------------------------

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke insert, update, delete on all tables in schema public from anon;
alter default privileges in schema public revoke truncate, references, trigger on tables from anon, authenticated;
alter default privileges in schema public revoke insert, update, delete on tables from anon;

-------------------------------------------------------------------------------
-- 3. Dev OTP lockdown
-------------------------------------------------------------------------------

do $outer$
begin
  if to_regclass('private.dev_otp_codes') is not null then
    execute $f$
      create or replace function public.dev_otp_code(p_phone text)
      returns text
      language plpgsql
      volatile
      security definer
      set search_path = ''
      as $$
      declare
        v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
        v_ip text := private.request_ip();
        v_code text;
      begin
        if not private.rate_limit_hit('dev_otp', coalesce(v_ip, 'unknown'), 10, interval '1 hour') then
          perform private.log_security_event('otp.dev_lookup_limited', 'warning', null, p_phone, v_ip, null, 'retail', '{}', 'blocked');
          return null;
        end if;
        if not exists (select 1 from public.messaging_test_numbers t
                        where regexp_replace(t.phone, '\D', '', 'g') = v_digits) then
          perform private.log_security_event('otp.dev_lookup_denied', 'warning', null, p_phone, v_ip, null, 'retail', '{}', 'blocked');
          return null;
        end if;
        select code into v_code
          from private.dev_otp_codes
         where phone = v_digits and created_at > now() - interval '10 minutes'
         order by created_at desc
         limit 1;
        perform private.log_security_event('otp.dev_lookup', 'info', null, p_phone, v_ip, null, 'retail', '{}', 'logged');
        return v_code;
      end;
      $$;
    $f$;
    execute 'revoke all on function public.dev_otp_code(text) from public';
    execute 'grant execute on function public.dev_otp_code(text) to anon, authenticated';
  end if;
end;
$outer$;

revoke execute on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated, service_role;
