-- Security hardening, part 1 (2026-11-20).
--
-- 1. Customers can no longer cancel a booking. The only thing a customer can
--    still "cancel" is their own unpaid hold (status payment_pending), which
--    releases the slot when they pick another time. No refund can follow
--    from it because nothing was paid.
-- 2. Station staff (role station_staff) are read-only. They can only check a
--    customer in (QR scan or manual) and see a booking's details once that
--    booking is checked in. They cannot change points, report maintenance,
--    export anything or see bookings before arrival. This is enforced here in
--    the database, whatever permissions the member row lists, and again in
--    the business app UI.
--
-- Safe to re-run.

-------------------------------------------------------------------------------
-- Staff permission ceiling
-------------------------------------------------------------------------------

-- The only permissions a station_staff member can ever hold.
create or replace function private.staff_permission_ceiling()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['bookings.view', 'bookings.checkin'];
$$;

create or replace function private.default_member_permissions(p_role public.business_member_role)
returns text[]
language sql
immutable
set search_path = ''
as $$
  select case p_role::text
    when 'owner' then private.business_permission_codes()
    when 'station_manager' then array[
      'station.edit', 'availability.edit', 'points.manage', 'points.status',
      'bookings.view', 'bookings.checkin', 'bookings.manage',
      'maintenance.report', 'maintenance.manage', 'reports.view']
    when 'mechanic' then array['assist.respond']
    else private.staff_permission_ceiling()
  end;
$$;

-- Trims a staff member's permissions to the ceiling on every write, so an
-- older app, a team request or a direct RPC cannot widen them.
create or replace function private.clamp_staff_permissions()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.role::text = 'station_staff' then
    new.permissions := coalesce((
      select array_agg(distinct p order by p)
        from unnest(coalesce(new.permissions, '{}')) p
       where p = any (private.staff_permission_ceiling())), '{}');
  end if;
  return new;
end;
$$;

drop trigger if exists business_members_clamp_staff on public.business_members;
create trigger business_members_clamp_staff
  before insert or update of role, permissions on public.business_members
  for each row execute function private.clamp_staff_permissions();

-- Existing staff rows.
update public.business_members
   set permissions = permissions
 where role::text = 'station_staff'
   and not (permissions <@ private.staff_permission_ceiling());

-- Is the caller a station_staff member (not owner/manager) of this station's business?
create or replace function private.is_station_staff_only(p_station uuid)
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
       and m.role::text = 'station_staff')
    and not exists (
    select 1
      from public.stations s
      join public.business_members m on m.business_id = s.business_id
     where s.id = p_station
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and m.role::text in ('owner', 'station_manager'));
$$;

-- Owner: every permission on every station of the business.
-- Manager: listed permissions on assigned stations.
-- Staff: listed permissions on assigned stations, but never more than
-- bookings.view and bookings.checkin.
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
       and (m.role = 'owner'
            or (p_permission = any (m.permissions)
                and (m.role::text <> 'station_staff' or p_permission = any (private.staff_permission_ceiling()))
                and exists (select 1 from public.station_assignments a
                             where a.member_id = m.id and a.station_id = s.id)))
  );
$$;

-------------------------------------------------------------------------------
-- Staff see a booking only after check-in
-------------------------------------------------------------------------------

create or replace function private.can_read_booking_row(p_customer uuid, p_station uuid, p_checked_in_at timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_customer = (select auth.uid())
      or private.has_platform_permission('bookings.read_all')
      or (private.has_station_permission(p_station, 'bookings.view')
          and (p_checked_in_at is not null or not private.is_station_staff_only(p_station)));
$$;

revoke execute on function private.can_read_booking_row(uuid, uuid, timestamptz) from public, anon;
grant execute on function private.can_read_booking_row(uuid, uuid, timestamptz) to authenticated, service_role;
revoke execute on function private.is_station_staff_only(uuid) from public, anon;
grant execute on function private.is_station_staff_only(uuid) to authenticated, service_role;

drop policy if exists bookings_select on public.bookings;
create policy bookings_select on public.bookings for select to authenticated
  using (private.can_read_booking_row(customer_id, station_id, checked_in_at));

drop policy if exists booking_events_select on public.booking_events;
create policy booking_events_select on public.booking_events for select to authenticated using (
  exists (select 1 from public.bookings b where b.id = booking_id
           and private.can_read_booking_row(b.customer_id, b.station_id, b.checked_in_at)));

drop policy if exists check_ins_select on public.check_ins;
create policy check_ins_select on public.check_ins for select to authenticated using (
  exists (select 1 from public.bookings b where b.id = booking_id
           and private.can_read_booking_row(b.customer_id, b.station_id, b.checked_in_at)));

-- Customer problem reports: owners and managers only (not staff).
drop policy if exists customer_reports_select on public.customer_reports;
create policy customer_reports_select on public.customer_reports for select to authenticated using (
  reporter_id = (select auth.uid())
  or (station_id is not null and private.has_station_permission(station_id, 'bookings.manage'))
  or private.has_platform_permission('bookings.read_all')
);

create or replace function public.get_station_bookings(
  p_station_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_statuses public.booking_status[] default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_staff boolean;
begin
  perform private.require_station_permission(p_station_id, 'bookings.view');
  if p_to <= p_from or p_to - p_from > interval '93 days' then
    perform private.raise_error(422, 'range_too_large');
  end if;
  v_staff := private.is_station_staff_only(p_station_id);
  return coalesce((
    select jsonb_agg(private.staff_booking_json(b) order by lower(b.period))
      from public.bookings b
     where b.station_id = p_station_id
       and b.period && tstzrange(p_from, p_to, '[)')
       and (not v_staff or b.checked_in_at is not null)
       and (p_statuses is null or cardinality(p_statuses) = 0 or b.status = any (p_statuses))), '[]'::jsonb);
end;
$$;

create or replace function public.get_station_booking(p_booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v_b from public.bookings where id = p_booking_id;
  if not found
     or not (private.has_platform_permission('bookings.read_all')
             or (private.has_station_permission(v_b.station_id, 'bookings.view')
                 and (v_b.checked_in_at is not null or not private.is_station_staff_only(v_b.station_id)))) then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  return private.staff_booking_json(v_b);
end;
$$;

-- Staff are told only about check-ins; owners and managers get everything
-- they have the permission for, as before.
create or replace function private.notify_business(
  p_business uuid,
  p_station uuid,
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
    select distinct m.user_id
      from public.business_members m
     where m.business_id = p_business
       and m.status = 'active'
       and (m.role = 'owner'
            or (p_permission is not null and p_permission = any (m.permissions)
                and (m.role::text <> 'station_staff' or p_type = 'booking.checked_in')
                and (p_station is null or exists (
                  select 1 from public.station_assignments a where a.member_id = m.id and a.station_id = p_station))))
  loop
    perform private.notify(r.user_id, p_category, p_type, p_title, p_body, p_data, p_dedupe_key);
  end loop;
end;
$$;

-------------------------------------------------------------------------------
-- No customer cancellation
-------------------------------------------------------------------------------

create or replace function public.cancel_booking(p_booking_id uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_actor public.actor_kind;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v_b from public.bookings where id = p_booking_id;
  if not found then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if v_b.customer_id = (select auth.uid()) then
    -- Only an unpaid hold can be let go (to pick another time). A booking
    -- whose fee is paid (or free and confirmed) cannot be cancelled by the
    -- customer: the booking fee is non-refundable.
    if v_b.status <> 'payment_pending' or v_b.payment_status = 'paid' then
      perform private.raise_error(409, 'customer_cancel_disabled',
        'Bookings cannot be cancelled. You can reschedule or contact support.');
    end if;
    v_actor := 'customer';
  elsif private.has_station_permission(v_b.station_id, 'bookings.manage') then
    v_actor := 'business';
    if char_length(trim(coalesce(p_reason, ''))) < 3 then
      perform private.raise_error(422, 'reason_required');
    end if;
  else
    perform private.raise_error(404, 'booking_not_found');
  end if;
  v_b := private.cancel_booking_internal(p_booking_id, v_actor, nullif(trim(p_reason), ''));
  perform private.write_audit('booking.cancel', 'bookings', p_booking_id::text, null,
    jsonb_build_object('actor', v_actor, 'refund_eligible', v_b.refund_eligible), p_reason);
  return private.booking_json(v_b);
end;
$$;

-- The customer app no longer offers cancellation; this keeps older app
-- versions from offering it either.
create or replace function public.preview_cancellation(p_booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
begin
  select * into v_b from public.bookings where id = p_booking_id and customer_id = (select auth.uid());
  if not found then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if v_b.status = 'payment_pending' and v_b.payment_status <> 'paid' then
    return jsonb_build_object('allowed', true, 'reason', null, 'status', v_b.status,
      'payment_status', v_b.payment_status, 'payment_in_progress', false,
      'refund_eligible', false, 'refund_amount_paise', 0, 'refund_until', null, 'cancel_until', null,
      'policy_confirmed', true);
  end if;
  return jsonb_build_object('allowed', false, 'reason', 'customer_cancel_disabled', 'status', v_b.status,
                            'policy_confirmed', true);
end;
$$;

-- Turn the station-level "customer can cancel until" off everywhere so the
-- setting cannot be mistaken for a live feature.
comment on column public.station_booking_policies.customer_cancel_until_minutes is
  'Unused since 2026-11-20: customers cannot cancel bookings.';

revoke execute on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated, service_role;
