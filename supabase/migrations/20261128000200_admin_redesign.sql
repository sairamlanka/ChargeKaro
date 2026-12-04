-- Admin panel redesign (thread "Simplify admin panel screens and menu").
--
-- 1. Roadside requests can be listed for one garage (its page has a
--    Requests tab) or as "still looking for a garage".
-- 2. One call for the Attention page counts.
-- 3. Finance overview: ChargeKaro revenue by source (bookings, restaurants,
--    garages) with a time series and a city filter. Restaurant figures start
--    once public.food_orders exists (food pre-order work, migration
--    20261128000100_restaurants.sql); until then they are zero.

-------------------------------------------------------------------------------
-- 1. Roadside requests per garage
-------------------------------------------------------------------------------

drop function if exists public.admin_list_assistance_requests(text, timestamptz, timestamptz, text, int);

create or replace function public.admin_list_assistance_requests(
  p_status text default null, p_from timestamptz default null, p_to timestamptz default null,
  p_search text default null, p_limit int default 200,
  p_garage_id uuid default null, p_unassigned boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(lower(trim(coalesce(p_search, ''))), '');
begin
  perform private.require_platform_permission('assistance.read_all');
  return coalesce((
    select jsonb_agg(private.assistance_admin_row(r) order by r.created_at desc)
      from (select q.* from public.assistance_requests q
             where (p_status is null or p_status = ''
                    or (p_status = 'open' and q.status in ('searching', 'no_response', 'accepted', 'on_the_way', 'arrived',
                                                           'inspection_started', 'estimate_shared', 'service_in_progress',
                                                           'garage_cancelled'))
                    or (p_status = 'cancelled' and q.status in ('cancelled_by_customer', 'cancelled_by_admin', 'garage_cancelled', 'expired'))
                    or q.status::text = p_status)
               and (p_from is null or q.created_at >= p_from)
               and (p_to is null or q.created_at < p_to)
               -- A garage's requests: the ones it took, and the ones it was offered.
               and (p_garage_id is null
                    or q.assigned_garage_id = p_garage_id
                    or exists (select 1 from public.assistance_offers o where o.request_id = q.id and o.garage_id = p_garage_id))
               and (not coalesce(p_unassigned, false)
                    or (q.assigned_garage_id is null and q.status in ('searching', 'no_response')))
               and (v_search is null
                    or lower(q.reference) like '%' || v_search || '%'
                    or q.contact_phone like '%' || v_search || '%'
                    or lower(coalesce(q.address_text, '')) like '%' || v_search || '%'
                    or exists (select 1 from public.garages g where g.id = q.assigned_garage_id
                                and lower(g.name) like '%' || v_search || '%'))
             order by q.created_at desc
             limit least(greatest(coalesce(p_limit, 200), 1), 1000)) r), '[]'::jsonb);
end;
$$;

revoke execute on function public.admin_list_assistance_requests(text, timestamptz, timestamptz, text, int, uuid, boolean) from public, anon;
grant execute on function public.admin_list_assistance_requests(text, timestamptz, timestamptz, text, int, uuid, boolean) to authenticated;

-------------------------------------------------------------------------------
-- 2. Attention counts
-------------------------------------------------------------------------------

-- What is waiting for an admin. A count the caller may not see is null, so
-- the page hides that tab. Restaurants come from the food pre-order work
-- (public.admin_count_restaurants_pending) once it exists.
create or replace function public.admin_attention_counts()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v jsonb := '{}'::jsonb;
  n int;
begin
  if not private.is_platform_staff() then
    perform private.raise_error(403, 'forbidden');
  end if;

  if private.has_platform_permission('connectors.manage') then
    select count(*) into n from public.connector_requests where status = 'pending';
    v := v || jsonb_build_object('connectors', n);
  end if;
  if private.has_platform_permission('locations.manage') then
    select count(*) into n from public.location_requests where status = 'pending';
    v := v || jsonb_build_object('locations', n);
  end if;
  if private.has_platform_permission('applications.review') then
    select count(*) into n from public.station_applications where status in ('submitted', 'under_review');
    v := v || jsonb_build_object('applications', n);
    select count(*) into n from public.partner_requests where status = 'new';
    v := v || jsonb_build_object('partners', n);
  end if;
  if private.has_platform_permission('garages.manage') then
    select count(*) into n from public.garages where status = 'pending_verification';
    v := v || jsonb_build_object('garages', n);
  end if;
  if private.has_platform_permission('stations.manage') then
    select count(*) into n from public.customer_reports where status = 'open';
    v := v || jsonb_build_object('reports', n);
  end if;
  if private.has_platform_permission('assistance.read_all') then
    select count(*) into n from public.assistance_requests
     where assigned_garage_id is null and status in ('searching', 'no_response');
    v := v || jsonb_build_object('roadside_unassigned', n);
  end if;
  if private.has_platform_permission('restaurants.manage')
     and to_regprocedure('public.admin_count_restaurants_pending()') is not null then
    execute 'select public.admin_count_restaurants_pending()' into n;
    v := v || jsonb_build_object('restaurants', coalesce(n, 0));
  end if;
  return v;
end;
$$;

revoke execute on function public.admin_attention_counts() from public, anon;
grant execute on function public.admin_attention_counts() to authenticated;

-------------------------------------------------------------------------------
-- 3. Revenue by source
-------------------------------------------------------------------------------

-- ChargeKaro's own revenue for [p_from, p_to] (IST calendar days):
--   bookings    = booking fees collected - refunds - gateway fees (same as
--                 get_booking_revenue's net)
--   restaurants = platform fee of food orders picked up or no-show
--   garages     = 0 today (customers pay the garage directly); jobs counted
-- Buckets: day up to 31 days, week up to 186 days, month beyond.
create or replace function public.admin_revenue_by_source(p_from date, p_to date, p_city text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_city text := nullif(trim(coalesce(p_city, '')), '');
  v_bucket text;
  v_start timestamptz;
  v_end timestamptz;
  v_bookings jsonb;
  v_garages jsonb;
  v_rest jsonb := jsonb_build_object('available', false, 'orders', 0, 'revenue_paise', 0, 'rows', '[]'::jsonb);
  v_rest_series jsonb := '[]'::jsonb;
  v_series jsonb;
  v_cities jsonb;
  v_has_food boolean := to_regclass('public.food_orders') is not null and to_regclass('public.restaurants') is not null;
begin
  perform private.require_platform_permission('finance.read');
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  v_bucket := case when p_to - p_from <= 31 then 'day' when p_to - p_from <= 186 then 'week' else 'month' end;
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';

  -- Bookings
  with m as (
    select bl.*
      from private.booking_ledger(p_from, p_to) bl
      join public.bookings b on b.id = bl.booking_id
      join public.stations s on s.id = b.station_id
     where v_city is null or lower(s.city) = lower(v_city)
  )
  select jsonb_build_object(
           'paid_bookings', count(*) filter (where gross_paise > 0),
           'gross_paise', coalesce(sum(gross_paise), 0),
           'refunds_paise', coalesce(sum(refunds_paise), 0),
           'fees_paise', coalesce(sum(fees_paise), 0),
           'revenue_paise', coalesce(sum(gross_paise - refunds_paise - fees_paise), 0))
    into v_bookings from m;

  -- Garages (no ChargeKaro fee yet)
  select jsonb_build_object(
           'jobs', count(*),
           'completed', count(*) filter (where q.status = 'completed'),
           'revenue_paise', 0,
           'rows', coalesce((
             select jsonb_agg(jsonb_build_object('garage_id', x.id, 'name', x.name, 'city', x.city,
                                                 'jobs', x.jobs, 'completed', x.completed, 'revenue_paise', 0)
                              order by x.jobs desc, x.name)
               from (select g.id, g.name, g.city, count(*) as jobs, count(*) filter (where r.status = 'completed') as completed
                       from public.assistance_requests r
                       join public.garages g on g.id = r.assigned_garage_id
                      where r.created_at >= v_start and r.created_at < v_end
                        and (v_city is null or lower(g.city) = lower(v_city))
                      group by g.id, g.name, g.city) x), '[]'::jsonb))
    into v_garages
    from public.assistance_requests q
    left join public.garages g on g.id = q.assigned_garage_id
   where q.created_at >= v_start and q.created_at < v_end
     and (v_city is null or lower(g.city) = lower(v_city));

  -- Restaurants (only once the food tables exist)
  if v_has_food then
    execute $q$
      with o as (
        select f.restaurant_id, r.name, r.city, f.platform_fee_paise, f.created_at
          from public.food_orders f
          join public.restaurants r on r.id = f.restaurant_id
         where f.status::text in ('picked_up', 'no_show')
           and f.created_at >= $1 and f.created_at < $2
           and ($3::text is null or lower(r.city) = lower($3))
      )
      select jsonb_build_object(
               'available', true,
               'orders', (select count(*) from o),
               'revenue_paise', (select coalesce(sum(platform_fee_paise), 0) from o),
               'rows', coalesce((select jsonb_agg(jsonb_build_object('restaurant_id', restaurant_id, 'name', name, 'city', city,
                                                                     'orders', n, 'revenue_paise', fees) order by fees desc, name)
                                   from (select restaurant_id, name, city, count(*) as n, sum(platform_fee_paise) as fees
                                           from o group by restaurant_id, name, city) x), '[]'::jsonb)),
             coalesce((select jsonb_agg(jsonb_build_object('day', d, 'paise', p))
                         from (select (created_at at time zone 'Asia/Kolkata')::date as d, sum(platform_fee_paise) as p
                                 from o group by 1) y), '[]'::jsonb)
    $q$ into v_rest, v_rest_series using v_start, v_end, v_city;
  end if;

  -- Series: one row per bucket, zero-filled.
  with days as (
    select d::date as day from generate_series(p_from, p_to, interval '1 day') d
  ), b as (
    select (le.occurred_at at time zone 'Asia/Kolkata')::date as day,
           sum(case when le.entry_type = 'booking_fee_collected' then le.amount_paise
                    when le.entry_type in ('booking_fee_refunded', 'gateway_fee', 'gateway_fee_tax') then le.amount_paise
                    else 0 end) as paise
      from public.ledger_entries le
      join public.bookings bk on bk.id = le.booking_id
      join public.stations s on s.id = bk.station_id
     where le.booking_id is not null
       and le.entry_type in ('booking_fee_collected', 'booking_fee_refunded', 'gateway_fee', 'gateway_fee_tax')
       and le.occurred_at >= v_start and le.occurred_at < v_end
       and (v_city is null or lower(s.city) = lower(v_city))
     group by 1
  ), r as (
    select (e ->> 'day')::date as day, (e ->> 'paise')::bigint as paise from jsonb_array_elements(v_rest_series) e
  ), joined as (
    select case v_bucket when 'day' then days.day
                         when 'week' then date_trunc('week', days.day)::date
                         else date_trunc('month', days.day)::date end as bucket,
           coalesce(b.paise, 0) as bookings_paise,
           coalesce(r.paise, 0) as restaurants_paise
      from days left join b on b.day = days.day left join r on r.day = days.day
  )
  select coalesce(jsonb_agg(jsonb_build_object('start', bucket, 'bookings_paise', bp, 'restaurants_paise', rp, 'garages_paise', 0)
                            order by bucket), '[]'::jsonb)
    into v_series
    from (select bucket, sum(bookings_paise) as bp, sum(restaurants_paise) as rp from joined group by bucket) s;

  -- Cities to filter by: every city that has a station or a garage.
  select coalesce(jsonb_agg(c order by c), '[]'::jsonb) into v_cities
    from (select distinct initcap(trim(city)) as c from public.stations where city is not null and trim(city) <> ''
          union
          select distinct initcap(trim(city)) from public.garages where city is not null and trim(city) <> '') x;

  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'city', v_city, 'bucket', v_bucket, 'currency', 'INR',
    'total_paise', (v_bookings ->> 'revenue_paise')::bigint + (v_rest ->> 'revenue_paise')::bigint,
    'bookings', v_bookings,
    'restaurants', v_rest,
    'garages', v_garages,
    'series', v_series,
    'cities', v_cities);
end;
$$;

revoke execute on function public.admin_revenue_by_source(date, date, text) from public, anon;
grant execute on function public.admin_revenue_by_source(date, date, text) to authenticated;
