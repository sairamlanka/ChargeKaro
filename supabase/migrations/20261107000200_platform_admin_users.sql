-- Platform admin, part 2: permissions, role rules and the admin Users area.
--
-- Roles, highest first:
--   platform_admin  every permission. The only role that can write, approve,
--                   reject or export user data, manage platform admins, and
--                   grant platform_admin_only permissions to a super admin.
--   super_admin     every permission EXCEPT those marked platform_admin_only
--                   (so user data is read-only and cannot be exported), unless
--                   a platform admin grants one through an override.
--   admin, compliance_reviewer  role defaults plus overrides, as before.
--
-- Everything is enforced here; the Admin Panel only hides what the caller
-- cannot use. Safe to re-run.

-------------------------------------------------------------------------------
-- Permissions
-------------------------------------------------------------------------------

alter table public.platform_permissions
  add column if not exists platform_admin_only boolean not null default false;

comment on column public.platform_permissions.platform_admin_only is
  'Not implied for super admins. Held by platform admins, or by a staff member a platform admin granted it to.';

insert into public.platform_permissions (code, description, platform_admin_only) values
  ('users.read', 'View customers, business owners and staff, and garage teams', false),
  ('users.manage', 'Edit user details, revoke or restore business access, decide account deletion requests', true),
  ('users.export', 'Export user data (CSV)', true)
on conflict (code) do update
  set description = excluded.description, platform_admin_only = excluded.platform_admin_only;

-------------------------------------------------------------------------------
-- Authorization helpers
-------------------------------------------------------------------------------

-- Whether p_user holds p_permission. Order: platform admin (everything),
-- explicit override, super admin (everything not platform_admin_only), role
-- defaults.
create or replace function private.has_platform_permission_for(p_user uuid, p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with staff as (
    select role from public.platform_staff where user_id = p_user and is_active
  ), override as (
    select granted from public.platform_staff_permission_overrides
     where user_id = p_user and permission = p_permission
  )
  select case
    when p_user is null or not exists (select 1 from staff) then false
    when (select role from staff) = 'platform_admin' then true
    when exists (select 1 from override) then (select granted from override)
    when (select role from staff) = 'super_admin' then
      coalesce((select not p.platform_admin_only from public.platform_permissions p where p.code = p_permission), true)
    else exists (select 1 from public.platform_role_permissions rp, staff
                  where rp.role = staff.role and rp.permission = p_permission)
  end;
$$;

create or replace function private.has_platform_permission(p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_platform_permission_for((select auth.uid()), p_permission);
$$;

revoke execute on function private.has_platform_permission_for(uuid, text) from public, anon, authenticated;

-- Role of a staff row whether active or not (for "who may change whom").
create or replace function private.platform_role_any(p_user uuid)
returns public.platform_role
language sql
stable
security definer
set search_path = ''
as $$
  select role from public.platform_staff where user_id = p_user;
$$;

create or replace function private.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.platform_role_of((select auth.uid())) is not distinct from 'platform_admin'::public.platform_role;
$$;

revoke execute on function private.platform_role_any(uuid) from public, anon, authenticated;
revoke execute on function private.is_platform_admin() from public, anon, authenticated;

-- Notifications for staff holding a permission now follow the same rules.
create or replace function private.notify_platform_staff(
  p_permission text,
  p_category public.notification_category,
  p_type text,
  p_title text,
  p_body text,
  p_data jsonb default '{}'::jsonb,
  p_dedupe_key text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
begin
  for r in
    select s.user_id from public.platform_staff s
     where s.is_active and private.has_platform_permission_for(s.user_id, p_permission)
  loop
    perform private.notify(r.user_id, p_category, p_type, p_title, p_body, p_data, p_dedupe_key);
  end loop;
end;
$$;

-------------------------------------------------------------------------------
-- Staff management
-------------------------------------------------------------------------------

-- One-time provisioning of the first platform admin. Trusted context only
-- (SQL editor, `supabase db query --linked`, service role). Refuses once an
-- active platform admin exists; after that, platform admins grant the role
-- from the Admin Panel.
create or replace function public.bootstrap_platform_admin(p_email text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_before public.platform_role;
begin
  if exists (select 1 from public.platform_staff where role = 'platform_admin' and is_active) then
    perform private.raise_error(409, 'platform_admin_exists', 'A platform admin already exists; grant the role from the Admin Panel');
  end if;
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then
    perform private.raise_error(404, 'user_not_found', 'Create the user in Supabase Auth first, then bootstrap');
  end if;
  v_before := private.platform_role_any(v_user);
  insert into public.platform_staff (user_id, role) values (v_user, 'platform_admin')
  on conflict (user_id) do update set role = 'platform_admin', is_active = true;
  -- A platform admin holds everything; old overrides would only confuse.
  delete from public.platform_staff_permission_overrides where user_id = v_user;
  perform private.write_audit('platform_staff.bootstrap', 'platform_staff', v_user::text,
                              jsonb_build_object('role', v_before), jsonb_build_object('role', 'platform_admin'));
  return v_user;
end;
$$;

revoke execute on function public.bootstrap_platform_admin(text) from public, anon, authenticated;
grant execute on function public.bootstrap_platform_admin(text) to service_role;

create or replace function public.grant_platform_role(p_user_id uuid, p_role public.platform_role)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.platform_role;
  v_target public.platform_role;
begin
  perform private.require_platform_permission('admins.manage');
  if p_user_id = (select auth.uid()) then
    perform private.raise_error(403, 'cannot_change_own_role');
  end if;
  v_me := private.platform_role_of((select auth.uid()));
  v_target := private.platform_role_any(p_user_id);
  if (p_role = 'platform_admin' or v_target = 'platform_admin') and v_me is distinct from 'platform_admin' then
    perform private.raise_error(403, 'forbidden', 'Only a platform admin can manage platform admins');
  end if;
  if (p_role = 'super_admin' or v_target = 'super_admin') and v_me not in ('platform_admin', 'super_admin') then
    perform private.raise_error(403, 'forbidden', 'Only a platform admin or super admin can manage super admins');
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    perform private.raise_error(404, 'user_not_found');
  end if;
  insert into public.platform_staff (user_id, role, granted_by, is_active)
  values (p_user_id, p_role, (select auth.uid()), true)
  on conflict (user_id) do update
    set role = excluded.role, is_active = true, granted_by = excluded.granted_by;
  if p_role = 'platform_admin' then
    delete from public.platform_staff_permission_overrides where user_id = p_user_id;
  end if;
end;
$$;

create or replace function public.revoke_platform_role(p_user_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.platform_role;
  v_target public.platform_role;
begin
  perform private.require_platform_permission('admins.manage');
  if p_user_id = (select auth.uid()) then
    perform private.raise_error(403, 'cannot_change_own_role');
  end if;
  if coalesce(trim(p_reason), '') = '' then
    perform private.raise_error(422, 'reason_required');
  end if;
  v_me := private.platform_role_of((select auth.uid()));
  v_target := private.platform_role_any(p_user_id);
  if v_target = 'platform_admin' and v_me is distinct from 'platform_admin' then
    perform private.raise_error(403, 'forbidden', 'Only a platform admin can revoke a platform admin');
  end if;
  if v_target = 'super_admin' and v_me not in ('platform_admin', 'super_admin') then
    perform private.raise_error(403, 'forbidden', 'Only a platform admin or super admin can revoke a super admin');
  end if;
  update public.platform_staff set is_active = false where user_id = p_user_id;
  if not found then
    perform private.raise_error(404, 'staff_not_found');
  end if;
  perform private.write_audit('platform_staff.revoke', 'platform_staff', p_user_id::text, null, null, p_reason);
end;
$$;

-- Overrides: only a platform admin may change a super admin's permissions or
-- hand out a platform_admin_only permission to anyone.
create or replace function public.set_platform_permission_override(p_user_id uuid, p_permission text, p_granted boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_target public.platform_role;
  v_restricted boolean;
begin
  perform private.require_platform_permission('admins.manage');
  if p_user_id = (select auth.uid()) then
    perform private.raise_error(403, 'cannot_change_own_role');
  end if;
  v_target := private.platform_role_any(p_user_id);
  if v_target is null then
    perform private.raise_error(404, 'staff_not_found');
  end if;
  select platform_admin_only into v_restricted from public.platform_permissions where code = p_permission;
  if not found then
    perform private.raise_error(404, 'permission_not_found');
  end if;
  if v_target = 'platform_admin' then
    perform private.raise_error(409, 'platform_admin_has_all', 'A platform admin already holds every permission');
  end if;
  if (v_target = 'super_admin' or v_restricted) and not private.is_platform_admin() then
    perform private.raise_error(403, 'forbidden',
      case when v_restricted then format('Only a platform admin can grant %s', p_permission)
           else 'Only a platform admin can change a super admin''s permissions' end);
  end if;
  if p_granted is null then
    delete from public.platform_staff_permission_overrides where user_id = p_user_id and permission = p_permission;
  else
    insert into public.platform_staff_permission_overrides (user_id, permission, granted, granted_by)
    values (p_user_id, p_permission, p_granted, (select auth.uid()))
    on conflict (user_id, permission) do update set granted = excluded.granted, granted_by = excluded.granted_by;
  end if;
end;
$$;

-- Separation of duties on expenses: platform admins may approve their own, like super admins.
create or replace function public.decide_expense(p_expense_id uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_e public.platform_expenses;
begin
  perform private.require_platform_permission('finance.expenses.approve');
  select * into v_e from public.platform_expenses where id = p_expense_id for update;
  if not found then
    perform private.raise_error(404, 'expense_not_found');
  end if;
  if v_e.status <> 'submitted' then
    perform private.raise_error(409, 'expense_already_decided');
  end if;
  -- Separation of duties, except for a platform or super admin running a small team.
  if v_e.recorded_by = (select auth.uid()) and private.platform_role_of((select auth.uid())) not in ('super_admin', 'platform_admin') then
    perform private.raise_error(403, 'cannot_approve_own_expense');
  end if;
  if not p_approve and char_length(trim(coalesce(p_note, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  update public.platform_expenses
     set status = case when p_approve then 'approved'::public.expense_status else 'rejected' end,
         decided_by = (select auth.uid()), decided_at = now(), decision_note = p_note
   where id = p_expense_id;
  if p_approve then
    perform private.post_ledger('operating_expense', -v_e.amount_paise,
      (v_e.expense_date::timestamp at time zone 'Asia/Kolkata'), 'expense:' || v_e.id, null, null, null, v_e.id, v_e.description);
  end if;
end;
$$;

-------------------------------------------------------------------------------
-- Users area: lists, detail, edits, deletion requests, export
-------------------------------------------------------------------------------
--
-- Kinds:
--   retail   customers: accounts that are neither platform staff nor business
--            members (same rule as the dashboard customer count). One row per person.
--   station  owners, managers and staff of businesses that run charging
--            stations. One row per membership.
--   garage   owners, mechanics and members with roadside permissions of
--            businesses that run a garage. One row per membership.
-- A business that does both shows its owner on both tabs.

create or replace function private.admin_user_rows(p_kind text, p_search text)
returns table (sort_at timestamptz, row_data jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  with q as (select nullif(trim(coalesce(p_search, '')), '') as s)
  select p.created_at,
         jsonb_build_object(
           'kind', 'retail',
           'user_id', p.id,
           'full_name', p.full_name,
           'phone', p.phone,
           'email', p.email,
           'created_at', p.created_at,
           'deleted_at', p.deleted_at,
           'bookings_total', (select count(*) from public.bookings b where b.customer_id = p.id),
           'bookings_completed', (select count(*) from public.bookings b where b.customer_id = p.id and b.status = 'completed'),
           'last_booking_at', (select max(lower(b.period)) from public.bookings b where b.customer_id = p.id),
           'assistance_total', (select count(*) from public.assistance_requests a where a.customer_id = p.id),
           'deletion_request', (select jsonb_build_object('id', d.id, 'created_at', d.created_at, 'reason', d.reason)
                                  from public.account_deletion_requests d where d.user_id = p.id and d.status = 'pending'))
    from public.profiles p, q
   where p_kind = 'retail'
     and not exists (select 1 from public.platform_staff ps where ps.user_id = p.id)
     and not exists (select 1 from public.business_members bm where bm.user_id = p.id)
     and (q.s is null or p.full_name ilike '%' || q.s || '%' or p.email ilike '%' || q.s || '%'
          or p.phone ilike '%' || q.s || '%')
  union all
  select m.created_at,
         jsonb_build_object(
           'kind', p_kind,
           'user_id', p.id,
           'member_id', m.id,
           'full_name', p.full_name,
           'phone', p.phone,
           'email', p.email,
           'created_at', p.created_at,
           'deleted_at', p.deleted_at,
           'role', m.role,
           'member_status', m.status,
           'member_since', m.created_at,
           'business_id', b.id,
           'business_name', coalesce(b.display_name, b.legal_name),
           'business_status', b.status,
           'capabilities', to_jsonb(b.capabilities),
           'station_count', case when m.role = 'owner'
                              then (select count(*) from public.stations s where s.business_id = b.id and s.status <> 'deactivated')
                              else (select count(*) from public.station_assignments sa where sa.member_id = m.id) end,
           'garage_count', case when m.role = 'owner'
                             then (select count(*) from public.garages g where g.business_id = b.id)
                             else (select count(*) from public.garage_assignments ga where ga.member_id = m.id) end)
    from public.business_members m
    join public.businesses b on b.id = m.business_id
    join public.profiles p on p.id = m.user_id
    cross join q
   where (p_kind = 'station' and 'charging' = any (b.capabilities) and m.role::text in ('owner', 'station_manager', 'station_staff')
          or p_kind = 'garage' and 'garage' = any (b.capabilities)
             and (m.role::text in ('owner', 'mechanic') or m.permissions && array['garage.edit', 'assist.respond', 'assist.manage']))
     and (q.s is null or p.full_name ilike '%' || q.s || '%' or p.email ilike '%' || q.s || '%'
          or p.phone ilike '%' || q.s || '%' or b.legal_name ilike '%' || q.s || '%' or b.display_name ilike '%' || q.s || '%');
$$;

revoke execute on function private.admin_user_rows(text, text) from public, anon, authenticated;

create or replace function private.check_user_kind(p_kind text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_kind is null or p_kind not in ('retail', 'station', 'garage') then
    perform private.raise_error(422, 'invalid_kind', 'kind must be retail, station or garage');
  end if;
end;
$$;

revoke execute on function private.check_user_kind(text) from public, anon, authenticated;

-- One page of users. Needs users.read (platform admins and super admins).
create or replace function public.admin_list_users(
  p_kind text,
  p_search text default null,
  p_limit int default 50,
  p_offset int default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit int := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  perform private.require_platform_permission('users.read');
  perform private.check_user_kind(p_kind);
  return (
    with r as (select * from private.admin_user_rows(p_kind, p_search))
    select jsonb_build_object(
      'total', (select count(*) from r),
      'rows', coalesce((select jsonb_agg(x.row_data order by x.sort_at desc)
                          from (select * from r order by sort_at desc limit v_limit offset v_offset) x), '[]'::jsonb))
  );
end;
$$;

-- Tab badges.
create or replace function public.admin_user_counts()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('users.read');
  return jsonb_build_object(
    'retail', (select count(*) from private.admin_user_rows('retail', null)),
    'station', (select count(*) from private.admin_user_rows('station', null)),
    'garage', (select count(*) from private.admin_user_rows('garage', null)),
    'deletion_pending', (select count(*) from public.account_deletion_requests where status = 'pending'));
end;
$$;

-- Everything about one person, for the detail view.
create or replace function public.admin_get_user(p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_p public.profiles;
begin
  perform private.require_platform_permission('users.read');
  select * into v_p from public.profiles where id = p_user_id;
  if not found then
    perform private.raise_error(404, 'user_not_found');
  end if;
  return jsonb_build_object(
    'user_id', v_p.id,
    'full_name', v_p.full_name,
    'phone', v_p.phone,
    'email', v_p.email,
    'receipt_email', v_p.receipt_email,
    'created_at', v_p.created_at,
    'deleted_at', v_p.deleted_at,
    'platform_role', private.platform_role_of(v_p.id),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object(
               'member_id', m.id, 'business_id', b.id, 'business_name', coalesce(b.display_name, b.legal_name),
               'business_status', b.status, 'capabilities', to_jsonb(b.capabilities), 'role', m.role,
               'member_status', m.status, 'member_since', m.created_at,
               'stations', coalesce((select jsonb_agg(s.name order by s.name) from public.stations s
                                      where s.business_id = b.id and (m.role = 'owner'
                                            or exists (select 1 from public.station_assignments sa where sa.member_id = m.id and sa.station_id = s.id))), '[]'::jsonb),
               'garages', coalesce((select jsonb_agg(g.name order by g.name) from public.garages g
                                     where g.business_id = b.id and (m.role = 'owner'
                                           or exists (select 1 from public.garage_assignments ga where ga.member_id = m.id and ga.garage_id = g.id))), '[]'::jsonb))
             order by m.created_at)
        from public.business_members m join public.businesses b on b.id = m.business_id
       where m.user_id = v_p.id), '[]'::jsonb),
    'bookings', jsonb_build_object(
      'total', (select count(*) from public.bookings where customer_id = v_p.id),
      'completed', (select count(*) from public.bookings where customer_id = v_p.id and status = 'completed'),
      'cancelled', (select count(*) from public.bookings where customer_id = v_p.id and status = 'cancelled'),
      'no_show', (select count(*) from public.bookings where customer_id = v_p.id and status = 'no_show'),
      'recent', coalesce((
        select jsonb_agg(x order by x.slot_start desc) from (
          select b.reference, b.status, lower(b.period) as slot_start, s.name as station_name
            from public.bookings b join public.stations s on s.id = b.station_id
           where b.customer_id = v_p.id
           order by lower(b.period) desc limit 10) x), '[]'::jsonb)),
    'assistance_total', (select count(*) from public.assistance_requests where customer_id = v_p.id),
    'deletion_requests', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'status', d.status, 'reason', d.reason,
                                          'created_at', d.created_at, 'processed_at', d.processed_at)
             order by d.created_at desc)
        from public.account_deletion_requests d where d.user_id = v_p.id), '[]'::jsonb));
end;
$$;

-- Pending account deletion requests (customers), oldest first.
create or replace function public.admin_list_deletion_requests()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('users.read');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', d.id, 'user_id', d.user_id, 'reason', d.reason, 'created_at', d.created_at,
             'full_name', p.full_name, 'phone', p.phone, 'email', p.email,
             'active_bookings', (select count(*) from public.bookings b where b.customer_id = d.user_id
                                   and b.status in ('payment_pending', 'confirmed', 'arrived', 'in_progress')))
           order by d.created_at)
      from public.account_deletion_requests d join public.profiles p on p.id = d.user_id
     where d.status = 'pending'), '[]'::jsonb);
end;
$$;

-- Writes: users.manage (platform admins, or a staff member they granted it to).

create or replace function public.admin_update_user_name(p_user_id uuid, p_full_name text, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before text;
  v_name text := nullif(trim(coalesce(p_full_name, '')), '');
begin
  perform private.require_platform_permission('users.manage');
  if char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  if v_name is null or char_length(v_name) > 120 then
    perform private.raise_error(422, 'invalid_name', 'Name must be 1 to 120 characters');
  end if;
  if exists (select 1 from public.platform_staff where user_id = p_user_id) then
    perform private.raise_error(403, 'forbidden', 'Platform staff edit their own profile');
  end if;
  select full_name into v_before from public.profiles where id = p_user_id and deleted_at is null for update;
  if not found then
    perform private.raise_error(404, 'user_not_found');
  end if;
  update public.profiles set full_name = v_name where id = p_user_id;
  perform private.write_audit('users.update_name', 'profiles', p_user_id::text,
                              jsonb_build_object('full_name', v_before), jsonb_build_object('full_name', v_name), p_reason);
end;
$$;

-- Revoke or restore one business membership. Owners are handled by
-- suspending the business instead.
create or replace function public.admin_set_member_status(p_member_id uuid, p_active boolean, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_m public.business_members;
begin
  perform private.require_platform_permission('users.manage');
  if char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  select * into v_m from public.business_members where id = p_member_id for update;
  if not found then
    perform private.raise_error(404, 'member_not_found');
  end if;
  if v_m.role = 'owner' then
    perform private.raise_error(409, 'owner_membership', 'Suspend the business to stop an owner');
  end if;
  update public.business_members
     set status = case when p_active then 'active'::public.member_status else 'revoked' end
   where id = p_member_id;
  perform private.write_audit(case when p_active then 'users.member_restored' else 'users.member_revoked' end,
                              'business_members', p_member_id::text,
                              jsonb_build_object('status', v_m.status),
                              jsonb_build_object('status', case when p_active then 'active' else 'revoked' end), p_reason);
end;
$$;

-- Approve: the customer's personal details are removed and the profile is
-- marked deleted (bookings stay for finance and audit, without the name).
-- Reject: the request is closed and the customer keeps the account.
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
    update public.profiles
       set full_name = null, phone = null, email = null, receipt_email = null, avatar_path = null, deleted_at = now()
     where id = v_d.user_id;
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

-- Full list for a CSV download. users.export only; every export is audited.
create or replace function public.admin_export_users(p_kind text, p_search text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  perform private.require_platform_permission('users.export');
  perform private.check_user_kind(p_kind);
  select coalesce(jsonb_agg(x.row_data order by x.sort_at desc), '[]'::jsonb) into v_rows
    from (select * from private.admin_user_rows(p_kind, p_search) order by sort_at desc limit 50000) x;
  perform private.write_audit('users.export', 'users', p_kind, null, null, null,
                              jsonb_build_object('rows', jsonb_array_length(v_rows), 'search', p_search));
  return v_rows;
end;
$$;

revoke execute on function public.admin_list_users(text, text, int, int) from public, anon;
revoke execute on function public.admin_user_counts() from public, anon;
revoke execute on function public.admin_get_user(uuid) from public, anon;
revoke execute on function public.admin_list_deletion_requests() from public, anon;
revoke execute on function public.admin_update_user_name(uuid, text, text) from public, anon;
revoke execute on function public.admin_set_member_status(uuid, boolean, text) from public, anon;
revoke execute on function public.admin_decide_account_deletion(uuid, boolean, text) from public, anon;
revoke execute on function public.admin_export_users(text, text) from public, anon;
grant execute on function public.admin_list_users(text, text, int, int) to authenticated;
grant execute on function public.admin_user_counts() to authenticated;
grant execute on function public.admin_get_user(uuid) to authenticated;
grant execute on function public.admin_list_deletion_requests() to authenticated;
grant execute on function public.admin_update_user_name(uuid, text, text) to authenticated;
grant execute on function public.admin_set_member_status(uuid, boolean, text) to authenticated;
grant execute on function public.admin_decide_account_deletion(uuid, boolean, text) to authenticated;
grant execute on function public.admin_export_users(text, text) to authenticated;
