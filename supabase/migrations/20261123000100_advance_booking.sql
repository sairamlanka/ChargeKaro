-- Advance booking per connector. Every station takes walk-ins; booking
-- ahead (picking a slot) is only for the connectors the business owner
-- opens for it in the Business app (Charging points > Edit > "Advance
-- booking" next to each connector). Off by default, so a station is
-- walk-in only until its owner opens a connector.
--
-- Enforced on the server: advance holds (create_station_booking_hold,
-- create_booking_hold, availability checks, reschedule) only use points
-- with an advance connector of the asked type. Walk-in holds
-- (create_walk_in_hold sets chargekaro.walk_in) use any connector.

alter table public.charging_connectors
  add column if not exists advance_booking boolean not null default true;

-- Every station that exists today becomes walk-in only; owners open the
-- connectors they want booked ahead. (Connectors saved from the Business
-- app start off; the column default only covers direct inserts such as
-- seed data and tests.)
update public.charging_connectors set advance_booking = false where advance_booking;

comment on column public.charging_connectors.advance_booking is
  'Owner opened this connector for advance booking (slots ahead). Off = walk-in only.';

-- Same as 20261021001000_client_batch_writes.sql, plus advance_booking per
-- connector (missing = off).
create or replace function public.set_charging_point_connectors(
  p_charging_point_id uuid,
  p_connectors jsonb
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count integer;
begin
  if p_connectors is null or jsonb_typeof(p_connectors) <> 'array' or jsonb_array_length(p_connectors) = 0 then
    raise exception using errcode = 'PT422', message = 'invalid_range', detail = 'At least one connector is required';
  end if;
  if jsonb_array_length(p_connectors) > 8 then
    raise exception using errcode = 'PT422', message = 'invalid_range', detail = 'At most 8 connectors per charging point';
  end if;

  delete from public.charging_connectors c where c.charging_point_id = p_charging_point_id;

  insert into public.charging_connectors (charging_point_id, connector_number, connector_type, max_power_kw, advance_booking)
  select p_charging_point_id, ord::int, (e->>'connector_type')::public.connector_type, nullif(e->>'max_power_kw', '')::numeric,
         coalesce((e->>'advance_booking')::boolean, false)
  from jsonb_array_elements(p_connectors) with ordinality as t(e, ord);
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Same as 20261104000100_customer_improvements.sql, plus advance_booking
-- per connector, so the app can show which connectors take bookings ahead.
create or replace function private.public_point_json(p_point public.charging_points)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_point.id,
    'code', p_point.code,
    'name', p_point.name,
    'current_type', p_point.current_type,
    'max_power_kw', p_point.max_power_kw,
    'vehicle_compatibility', to_jsonb(p_point.vehicle_compatibility),
    'operational_status', p_point.operational_status,
    'status_source', p_point.status_source,
    'status_updated_at', p_point.status_updated_at,
    'bookable', private.point_unavailable_reason(p_point) is null,
    'unavailable_reason', private.point_unavailable_reason(p_point),
    'restrictions_note', p_point.restrictions_note,
    'max_booking_minutes', least(pol.max_booking_minutes, coalesce(p_point.max_booking_minutes_override, pol.max_booking_minutes)),
    'price_per_kwh_paise', p_point.price_per_kwh_paise,
    'connectors', coalesce((select jsonb_agg(jsonb_build_object('number', c.connector_number, 'type', c.connector_type,
                                                                 'max_power_kw', coalesce(c.max_power_kw, p_point.max_power_kw),
                                                                 'advance_booking', c.advance_booking)
                                             order by c.connector_number)
                              from public.charging_connectors c where c.charging_point_id = p_point.id), '[]'::jsonb)
  )
  from public.station_booking_policies pol where pol.station_id = p_point.station_id;
$$;

-- Same as 20261022000200_station_capacity.sql, plus the advance filter.
create or replace function private.station_candidate_points(
  p_station uuid,
  p_start timestamptz,
  p_end timestamptz,
  p_connector public.connector_type default null,
  p_exclude_point uuid default null
)
returns table (charging_point_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id
    from public.charging_points p
    join public.station_booking_policies pol on pol.station_id = p.station_id
   where p.station_id = p_station
     and p.archived_at is null
     and p.booking_enabled
     and p.operational_status in ('available', 'in_use')
     and (p_exclude_point is null or p.id <> p_exclude_point)
     and (p_connector is null or exists (
           select 1 from public.charging_connectors c where c.charging_point_id = p.id and c.connector_type = p_connector))
     -- Booking ahead: only connectors the owner opened for it. A walk-in
     -- (create_walk_in_hold) may use any connector.
     and (coalesce(current_setting('chargekaro.walk_in', true), '') = 'on'
          or not exists (select 1 from public.charging_connectors c where c.charging_point_id = p.id)
          or exists (
           select 1 from public.charging_connectors c
            where c.charging_point_id = p.id and c.advance_booking
              and (p_connector is null or c.connector_type = p_connector)))
     and not exists (
           select 1 from public.bookings b
            where b.charging_point_id = p.id
              and (b.status in ('confirmed', 'arrived', 'in_progress')
                   or (b.status = 'payment_pending' and b.hold_expires_at > now()))
              and b.occupancy && tstzrange(p_start, p_end + make_interval(mins => pol.buffer_minutes), '[)'))
     and not exists (
           select 1 from public.blocked_periods bp
            where bp.station_id = p_station and bp.cancelled_at is null
              and (bp.charging_point_id is null or bp.charging_point_id = p.id)
              and bp.period && tstzrange(p_start, p_end + make_interval(mins => pol.buffer_minutes), '[)'))
   order by (select p_start - max(upper(b.occupancy))
               from public.bookings b
              where b.charging_point_id = p.id
                and b.status in ('payment_pending', 'confirmed', 'arrived', 'in_progress')
                and upper(b.occupancy) <= p_start
                and upper(b.occupancy) > p_start - interval '1 day') asc nulls last,
            p.code;
$$;

-- Same as 20261122000200_walk_in.sql, plus: booking ahead needs a
-- connector open for it.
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

  -- Booking ahead only on connectors the owner opened for it; the rest
  -- take walk-ins only.
  -- (A point with no connector rows at all is an older record: left as is.)
  if not v_walk_in
     and exists (select 1 from public.charging_connectors c where c.charging_point_id = p_point)
     and not exists (
       select 1 from public.charging_connectors c where c.charging_point_id = p_point and c.advance_booking) then
    perform private.raise_error(409, 'point_not_bookable', 'This charging point takes walk-ins only');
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
