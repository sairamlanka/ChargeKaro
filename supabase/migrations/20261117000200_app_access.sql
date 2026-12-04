-- Each app signs in only its own kind of account (2026-11-17).
--
-- Kinds (same rule the admin Users area and the dashboard customer count
-- already use):
--   platform  an active platform_staff row (super admin, admin, reviewer)
--   business  an active business_members row (owner, manager, staff, mechanic)
--   customer  neither of the above
-- Apps:
--   retail    customers only
--   business  business members, or an account with no role yet (that is how
--             a new owner signs up before the business exists); never platform
--   admin     platform staff only
-- The customer sign-in Edge Functions check the kind on the server before a
-- code is sent and before a session is made; the apps check again right
-- after any sign-in (my_app_access) and sign out when it is the wrong app.
-- RLS stays the backstop: a wrong-app session still only sees its own data.

create or replace function private.account_kind(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
           when exists (select 1 from public.platform_staff s where s.user_id = p_user and s.is_active) then 'platform'
           when exists (select 1 from public.business_members m where m.user_id = p_user and m.status = 'active') then 'business'
           else 'customer'
         end;
$$;

revoke execute on function private.account_kind(uuid) from public, anon, authenticated;

create or replace function private.app_allows(p_app text, p_kind text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case p_app
           when 'retail' then p_kind = 'customer'
           when 'business' then p_kind in ('business', 'customer')
           when 'admin' then p_kind = 'platform'
           else false
         end;
$$;

revoke execute on function private.app_allows(text, text) from public, anon, authenticated;

-- Service role (sign-in Edge Functions): the kind of an existing login.
create or replace function public.account_kind_of(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select private.account_kind(p_user);
$$;

revoke all on function public.account_kind_of(uuid) from public, anon, authenticated;
grant execute on function public.account_kind_of(uuid) to service_role;

-- Signed-in caller: may this account use [p_app] ('retail', 'business',
-- 'admin')? The kind itself is not returned, so a wrong-app sign-in learns
-- nothing about the account.
create or replace function public.my_app_access(p_app text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    return false;
  end if;
  if p_app is null or p_app not in ('retail', 'business', 'admin') then
    perform private.raise_error(422, 'invalid_app', 'app must be retail, business or admin');
  end if;
  return private.app_allows(p_app, private.account_kind(v_uid));
end;
$$;

revoke all on function public.my_app_access(text) from public, anon;
grant execute on function public.my_app_access(text) to authenticated;
