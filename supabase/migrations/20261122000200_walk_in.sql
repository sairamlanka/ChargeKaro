-- Walk-in charging: the customer is at (or next to) the station, picks a
-- connector and how much to charge (time, units or amount), pays and
-- starts now. It is an ordinary booking that starts now, so check-in,
-- payment, refunds and the station's own bookings all work unchanged; it
-- only skips the minimum notice and the slot grid for its start time.
--
-- bookings.booking_kind: 'advance' (picked a slot) or 'walk_in'.
-- bookings.charge_plan: what a walk-in asked for, e.g.
--   {"type":"units","value":20,"minutes":60}. Null for advance bookings.

alter table public.bookings
  add column if not exists booking_kind text not null default 'advance'
    check (booking_kind in ('advance', 'walk_in')),
  add column if not exists charge_plan jsonb;

comment on column public.bookings.booking_kind is 'advance = slot picked ahead; walk_in = started now from the station.';
comment on column public.bookings.charge_plan is 'Walk-in only: charge type (time, units, amount), value and minutes reserved.';

-- Same as 20261021000500_bookings.sql, plus the walk-in branch.
create or replace function private.assert_bookable(p_point uuid, p_start timestamptz, p_end timestamptz)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_point public.charging_points;
  v_station public.stations;
  v_policy public.station_booking_policies;
  v_business_status public.business_status;
  v_local_start timestamp;
  v_local_end timestamp;
  v_dow int;
  v_start_min int;
  v_end_min int;
  v_minutes numeric;
  v_max int;
  -- Walk-in charging (create_walk_in_hold): starts now, so the minimum
  -- notice and the slot grid don't apply, but the point must be free now.
  v_dow2 int;
  v_end2_min int;
  v_walk_in boolean := coalesce(current_setting('chargekaro.walk_in', true), '') = 'on';
begin
  if p_start is null or p_end is null or p_end <= p_start then
    perform private.raise_error(422, 'invalid_period', 'End must be after start');
  end if;
  select * into v_point from public.charging_points where id = p_point and archived_at is null;
  if not found then
    perform private.raise_error(404, 'charging_point_not_found');
  end if;
  select * into v_station from public.stations where id = v_point.station_id;
  select status into v_business_status from public.businesses where id = v_station.business_id;
  select * into v_policy from public.station_booking_policies where station_id = v_station.id;

  if v_station.status <> 'active' or v_business_status <> 'active' then
    perform private.raise_error(409, 'station_not_bookable', 'This station is not accepting reservations');
  end if;
  if not v_point.booking_enabled or v_point.operational_status not in ('available', 'in_use') then
    perform private.raise_error(409, 'point_not_bookable', 'This charging point is not accepting reservations');
  end if;

  if v_walk_in then
    if v_point.operational_status <> 'available' then
      perform private.raise_error(409, 'point_not_bookable', 'This charging point is in use right now');
    end if;
    if p_start < now() - interval '2 minutes' then
      perform private.raise_error(422, 'invalid_period', 'A walk-in charge starts now');
    end if;
  elsif p_start < now() + make_interval(mins => v_policy.min_advance_minutes) then
    perform private.raise_error(422, 'too_soon', format('Book at least %s minutes in advance', v_policy.min_advance_minutes));
  end if;
  if p_start > now() + make_interval(days => v_policy.max_advance_days) then
    perform private.raise_error(422, 'too_far_ahead', format('Book at most %s days ahead', v_policy.max_advance_days));
  end if;

  v_minutes := extract(epoch from (p_end - p_start)) / 60;
  v_max := least(v_policy.max_booking_minutes, coalesce(v_point.max_booking_minutes_override, v_policy.max_booking_minutes));
  if v_minutes < v_policy.min_booking_minutes or v_minutes > v_max then
    perform private.raise_error(422, 'invalid_duration',
      format('Duration must be between %s and %s minutes', v_policy.min_booking_minutes, v_max));
  end if;
  if v_minutes <> trunc(v_minutes) or v_minutes::int % v_policy.slot_duration_minutes <> 0 then
    perform private.raise_error(422, 'invalid_duration', format('Duration must be a multiple of %s minutes', v_policy.slot_duration_minutes));
  end if;

  -- Operating hours are evaluated in the station's local time, so DST
  -- transitions (where applicable) are handled by the tz database.
  v_local_start := p_start at time zone v_station.timezone;
  v_local_end := p_end at time zone v_station.timezone;
  v_dow := extract(isodow from v_local_start)::int;
  v_start_min := extract(hour from v_local_start)::int * 60 + extract(minute from v_local_start)::int;
  if not v_walk_in and (extract(second from v_local_start) <> 0 or v_start_min % v_policy.slot_duration_minutes <> 0) then
    perform private.raise_error(422, 'slot_misaligned', format('Start must align to %s-minute slots', v_policy.slot_duration_minutes));
  end if;
  if v_local_end::date = v_local_start::date then
    v_end_min := extract(hour from v_local_end)::int * 60 + extract(minute from v_local_end)::int;
  elsif v_local_end = (v_local_start::date + 1)::timestamp then
    v_end_min := 1440;
  elsif v_walk_in and v_local_end::date = v_local_start::date + 1 then
    -- A walk-in started late at night may run past midnight: the station
    -- (and point) must be open to midnight today and from midnight on to
    -- the end tomorrow.
    v_end_min := 1440;
    v_dow2 := extract(isodow from v_local_end)::int;
    v_end2_min := extract(hour from v_local_end)::int * 60 + extract(minute from v_local_end)::int;
    if not exists (
      select 1 from public.station_operating_hours h
       where h.station_id = v_station.id and h.charging_point_id is null and h.day_of_week = v_dow2
         and h.opens_minute = 0 and h.closes_minute >= v_end2_min) then
      perform private.raise_error(422, 'outside_operating_hours', 'The station is closed for part of this period');
    end if;
    if exists (select 1 from public.station_operating_hours h where h.charging_point_id = p_point)
       and not exists (
         select 1 from public.station_operating_hours h
          where h.charging_point_id = p_point and h.day_of_week = v_dow2
            and h.opens_minute = 0 and h.closes_minute >= v_end2_min) then
      perform private.raise_error(422, 'outside_operating_hours', 'This charging point is not bookable for part of this period');
    end if;
  else
    perform private.raise_error(422, 'outside_operating_hours', 'A booking cannot span midnight');
  end if;

  if not exists (
    select 1 from public.station_operating_hours h
     where h.station_id = v_station.id and h.charging_point_id is null and h.day_of_week = v_dow
       and h.opens_minute <= v_start_min and h.closes_minute >= v_end_min) then
    perform private.raise_error(422, 'outside_operating_hours', 'The station is closed for part of this period');
  end if;
  if exists (select 1 from public.station_operating_hours h where h.charging_point_id = p_point)
     and not exists (
       select 1 from public.station_operating_hours h
        where h.charging_point_id = p_point and h.day_of_week = v_dow
          and h.opens_minute <= v_start_min and h.closes_minute >= v_end_min) then
    perform private.raise_error(422, 'outside_operating_hours', 'This charging point is not bookable for part of this period');
  end if;

  if exists (
    select 1 from public.blocked_periods b
     where b.station_id = v_station.id and b.cancelled_at is null
       and (b.charging_point_id is null or b.charging_point_id = p_point)
       and b.period && tstzrange(p_start, p_end + make_interval(mins => v_policy.buffer_minutes), '[)')) then
    perform private.raise_error(409, 'blocked_period', 'The point is unavailable (maintenance or closure) during this period');
  end if;
  if v_station.closed_until is not null and p_start < v_station.closed_until then
    perform private.raise_error(409, 'station_not_bookable', 'The station is temporarily closed');
  end if;
end;
$$;


-------------------------------------------------------------------------------
-- Walk-in hold
-------------------------------------------------------------------------------

create or replace function public.create_walk_in_hold(
  p_station_id uuid,
  p_minutes int,
  p_idempotency_key text,
  p_connector_type public.connector_type default null,
  p_vehicle_label text default null,
  p_charge_type text default 'time',
  p_charge_value numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_start timestamptz := date_trunc('minute', now());
  v_result jsonb;
begin
  if p_minutes is null or p_minutes < 5 or p_minutes > 1440 then
    perform private.raise_error(422, 'invalid_duration', 'Choose how long to charge');
  end if;
  if p_charge_type is null or p_charge_type not in ('time', 'units', 'amount') then
    perform private.raise_error(422, 'invalid_charge_type', 'Charge type must be time, units or amount');
  end if;
  perform set_config('chargekaro.walk_in', 'on', true);
  begin
    v_result := public.create_station_booking_hold(
      p_station_id, v_start, v_start + make_interval(mins => p_minutes), p_idempotency_key, p_connector_type, p_vehicle_label);
  exception when others then
    perform set_config('chargekaro.walk_in', '', true);
    raise;
  end;
  perform set_config('chargekaro.walk_in', '', true);

  update public.bookings
     set booking_kind = 'walk_in',
         charge_plan = jsonb_build_object('type', p_charge_type, 'value', p_charge_value, 'minutes', p_minutes)
   where id = (v_result ->> 'id')::uuid
     and customer_id = (select auth.uid())
     and booking_kind = 'advance';
  return v_result || jsonb_build_object('booking_kind', 'walk_in');
end;
$$;

revoke execute on function public.create_walk_in_hold(uuid, int, text, public.connector_type, text, text, numeric) from public, anon;
grant execute on function public.create_walk_in_hold(uuid, int, text, public.connector_type, text, text, numeric) to authenticated;
