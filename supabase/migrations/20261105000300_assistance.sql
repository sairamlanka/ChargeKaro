-- Roadside assistance, part 3: customer requests, broadcast to nearby garages,
-- atomic acceptance, job status, cancellations, ratings and timeouts.
--
-- Flow
--   1. create_assistance_request: one open request per customer. Garages that
--      are verified, online, open, below capacity, offer the service and are
--      within 5 km each get an offer that expires after 60 seconds.
--   2. accept_assistance_offer locks the request row, so of several garages
--      accepting at once exactly one wins; the other offers are withdrawn and
--      those garages are told at once.
--   3. No acceptance in time -> no_response. The customer may approve 10 km,
--      then 15 km (new garages only), try again, or cancel.
--   4. The assigned garage moves the job through on_the_way ... completed.
--      Either side can cancel with a reason; after a garage cancels the
--      customer can search again without that garage.
--
-- Clients only SELECT (through RLS, for Realtime) and call the RPCs below.
-- Timeouts are enforced on the server: late accepts are refused, and every
-- read of a request and a per-minute job close rounds that have run out.

-------------------------------------------------------------------------------
-- Types and settings
-------------------------------------------------------------------------------

create type public.assistance_status as enum (
  'searching', 'no_response',
  'accepted', 'on_the_way', 'arrived', 'inspection_started', 'estimate_shared', 'service_in_progress',
  'completed',
  'garage_cancelled', 'cancelled_by_customer', 'cancelled_by_admin', 'expired'
);

create type public.assistance_offer_status as enum ('pending', 'accepted', 'rejected', 'expired', 'withdrawn', 'cancelled');

-- Statuses that hold the customer's one open request.
create or replace function private.assistance_open_statuses()
returns public.assistance_status[]
language sql
immutable
set search_path = ''
as $$
  select array['searching', 'no_response', 'accepted', 'on_the_way', 'arrived', 'inspection_started',
               'estimate_shared', 'service_in_progress', 'garage_cancelled']::public.assistance_status[];
$$;

-- Statuses in which a garage is working on the job (counts toward capacity).
create or replace function private.assistance_assigned_statuses()
returns public.assistance_status[]
language sql
immutable
set search_path = ''
as $$
  select array['accepted', 'on_the_way', 'arrived', 'inspection_started', 'estimate_shared',
               'service_in_progress']::public.assistance_status[];
$$;

insert into public.platform_settings (key, value, description, is_public) values
  ('assistance_offer_timeout_seconds', '60', 'Seconds each garage has to accept a roadside request in one round.', true),
  ('assistance_radii_km', '[5, 10, 15]', 'Roadside search radius steps in km. The first is used automatically; later ones need customer approval.', true),
  ('assistance_auto_pause_after_ignored', '3', 'A garage that lets this many requests in a row expire is switched offline.', false),
  ('assistance_idle_close_minutes', '30', 'Minutes a request waiting on the customer (no response / garage cancelled) stays open.', false)
on conflict (key) do nothing;

create or replace function private.assistance_setting_int(p_key text, p_default int, p_min int, p_max int)
returns int
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v int;
begin
  begin
    v := (select (value #>> '{}')::int from public.platform_settings where key = p_key);
  exception when others then
    v := null;
  end;
  return least(greatest(coalesce(v, p_default), p_min), p_max);
end;
$$;

create or replace function private.assistance_radii()
returns int[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v int[];
begin
  begin
    select array_agg(x::int order by x::int) into v
      from jsonb_array_elements_text((select value from public.platform_settings where key = 'assistance_radii_km')) x
     where x::int between 1 and 50;
  exception when others then
    v := null;
  end;
  return coalesce(v, array[5, 10, 15]);
end;
$$;

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

create table public.assistance_requests (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique default ('RA' || private.random_code(8)),
  customer_id uuid not null references public.profiles (id) on delete restrict,
  client_request_id text not null check (char_length(client_request_id) between 8 and 80),
  breakdown_type public.assistance_breakdown_type not null,
  description text check (description is null or char_length(description) <= 500),
  vehicle_type text check (vehicle_type is null or vehicle_type in ('two_wheeler', 'three_wheeler', 'four_wheeler', 'commercial')),
  vehicle_make_model text check (vehicle_make_model is null or char_length(vehicle_make_model) <= 80),
  vehicle_number text check (vehicle_number is null or char_length(vehicle_number) <= 20),
  latitude numeric(9, 6) not null check (latitude between -90 and 90),
  longitude numeric(9, 6) not null check (longitude between -180 and 180),
  location_accuracy_m int check (location_accuracy_m is null or location_accuracy_m between 0 and 100000),
  location_source text not null default 'gps' check (location_source in ('gps', 'last_known', 'manual')),
  address_text text check (address_text is null or char_length(address_text) <= 300),
  landmark text check (landmark is null or char_length(landmark) <= 200),
  contact_name text check (contact_name is null or char_length(contact_name) <= 120),
  contact_phone text not null check (contact_phone ~ '^\+[1-9][0-9]{7,14}$'),
  search_radius_km int not null default 5 check (search_radius_km between 1 and 50),
  round int not null default 1 check (round >= 1),
  round_started_at timestamptz,
  round_expires_at timestamptz,
  status public.assistance_status not null default 'searching',
  assigned_garage_id uuid references public.garages (id),
  accepted_at timestamptz,
  eta_minutes int check (eta_minutes is null or eta_minutes between 0 and 600),
  eta_updated_at timestamptz,
  estimate_amount_paise bigint check (estimate_amount_paise is null or estimate_amount_paise between 0 and 10000000),
  estimate_note text check (estimate_note is null or char_length(estimate_note) <= 500),
  estimate_status text check (estimate_status is null or estimate_status in ('pending', 'approved', 'declined')),
  estimate_shared_at timestamptz,
  final_amount_paise bigint check (final_amount_paise is null or final_amount_paise between 0 and 10000000),
  completed_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (customer_id, client_request_id),
  constraint assistance_assigned_consistent check (
    (status in ('accepted', 'on_the_way', 'arrived', 'inspection_started', 'estimate_shared', 'service_in_progress',
                'completed')) = (assigned_garage_id is not null))
);

-- One open request per customer.
create unique index assistance_requests_one_open on public.assistance_requests (customer_id)
  where status in ('searching', 'no_response', 'accepted', 'on_the_way', 'arrived', 'inspection_started',
                   'estimate_shared', 'service_in_progress', 'garage_cancelled');
create index assistance_requests_customer_idx on public.assistance_requests (customer_id, created_at desc);
create index assistance_requests_garage_idx on public.assistance_requests (assigned_garage_id, status);
create index assistance_requests_status_idx on public.assistance_requests (status, created_at desc);
create index assistance_requests_round_idx on public.assistance_requests (round_expires_at) where status = 'searching';

create trigger assistance_requests_updated_at before update on public.assistance_requests
  for each row execute function private.set_updated_at();

create table public.assistance_offers (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.assistance_requests (id) on delete cascade,
  garage_id uuid not null references public.garages (id) on delete cascade,
  round int not null,
  distance_km numeric(6, 2) not null,
  status public.assistance_offer_status not null default 'pending',
  sent_at timestamptz not null default now(),
  expires_at timestamptz not null,
  responded_at timestamptz,
  responded_by uuid references public.profiles (id),
  reject_reason text check (reject_reason is null or char_length(reject_reason) <= 200),
  unique (request_id, garage_id, round)
);

create index assistance_offers_garage_idx on public.assistance_offers (garage_id, status, sent_at desc);
create index assistance_offers_request_idx on public.assistance_offers (request_id, round);

create table public.assistance_events (
  id bigint generated always as identity primary key,
  request_id uuid not null references public.assistance_requests (id) on delete cascade,
  from_status public.assistance_status,
  to_status public.assistance_status not null,
  actor_id uuid references public.profiles (id),
  actor_kind text not null check (actor_kind in ('customer', 'garage', 'admin', 'system')),
  garage_id uuid references public.garages (id),
  note text check (note is null or char_length(note) <= 500),
  created_at timestamptz not null default now()
);

create index assistance_events_request_idx on public.assistance_events (request_id, id);
create trigger assistance_events_immutable before update or delete on public.assistance_events
  for each row execute function private.prevent_mutation();

create table public.assistance_cancellations (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.assistance_requests (id) on delete cascade,
  garage_id uuid references public.garages (id),
  cancelled_by text not null check (cancelled_by in ('customer', 'garage', 'admin', 'system')),
  actor_id uuid references public.profiles (id),
  reason_code text not null check (reason_code ~ '^[a-z_]{2,40}$'),
  note text check (note is null or char_length(note) <= 500),
  stage public.assistance_status not null,
  created_at timestamptz not null default now()
);

create index assistance_cancellations_request_idx on public.assistance_cancellations (request_id);
create index assistance_cancellations_garage_idx on public.assistance_cancellations (garage_id, created_at desc);

create table public.assistance_reviews (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique references public.assistance_requests (id) on delete cascade,
  garage_id uuid not null references public.garages (id) on delete cascade,
  customer_id uuid not null references public.profiles (id) on delete cascade,
  rating smallint not null check (rating between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 500),
  hidden_at timestamptz,
  created_at timestamptz not null default now()
);

create index assistance_reviews_garage_idx on public.assistance_reviews (garage_id, created_at desc);

create table public.garage_live_locations (
  request_id uuid primary key references public.assistance_requests (id) on delete cascade,
  garage_id uuid not null references public.garages (id) on delete cascade,
  latitude numeric(9, 6) not null check (latitude between -90 and 90),
  longitude numeric(9, 6) not null check (longitude between -180 and 180),
  updated_at timestamptz not null default now()
);

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

create or replace function private.log_assistance_event(
  p_request uuid, p_from public.assistance_status, p_to public.assistance_status,
  p_actor_kind text, p_garage uuid default null, p_note text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.assistance_events (request_id, from_status, to_status, actor_id, actor_kind, garage_id, note)
  values (p_request, p_from, p_to, (select auth.uid()), p_actor_kind, p_garage, left(p_note, 500));
$$;

-- Owner plus members who respond to requests at this garage.
create or replace function private.notify_garage(
  p_garage uuid, p_type text, p_title text, p_body text, p_data jsonb default '{}'::jsonb, p_dedupe_key text default null)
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
      from public.garages g
      join public.business_members m on m.business_id = g.business_id and m.status = 'active'
     where g.id = p_garage
       and (m.role = 'owner'
            or ('assist.respond' = any (m.permissions)
                and exists (select 1 from public.garage_assignments a where a.member_id = m.id and a.garage_id = g.id)))
  loop
    perform private.notify(r.user_id, 'assistance', p_type, p_title, p_body,
      coalesce(p_data, '{}'::jsonb) || jsonb_build_object('garage_id', p_garage), p_dedupe_key);
  end loop;
end;
$$;

create or replace function private.breakdown_label(p public.assistance_breakdown_type)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p
    when 'battery_issue' then 'Battery issue'
    when 'out_of_charge' then 'Out of charge'
    when 'tyre_puncture' then 'Tyre puncture'
    when 'mechanical_issue' then 'Mechanical issue'
    when 'towing' then 'Towing'
    else 'Other breakdown'
  end;
$$;

create or replace function private.garage_active_jobs(p_garage uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::int from public.assistance_requests r
   where r.assigned_garage_id = p_garage and r.status = any (private.assistance_assigned_statuses());
$$;

-- Garages that can take this request now, nearest first (at most 25).
create or replace function private.eligible_garages(
  p_lat numeric, p_lng numeric, p_radius_km numeric, p_breakdown public.assistance_breakdown_type,
  p_vehicle text, p_exclude uuid[])
returns table (garage_id uuid, distance_km numeric)
language sql
stable
security definer
set search_path = ''
as $$
  select g.id, d.km
    from public.garages g
    join public.businesses b on b.id = g.business_id
    cross join lateral (select private.distance_km(p_lat, p_lng, g.latitude, g.longitude) as km) d
   where g.status = 'active'
     and b.status = 'active'
     and b.archived_at is null
     and g.is_online
     and private.garage_open_now(g.opens_at, g.closes_at)
     and (p_breakdown = 'other' or p_breakdown = any (g.services))
     and (p_vehicle is null or p_vehicle = any (g.vehicle_types))
     and g.latitude between p_lat - p_radius_km / 110.0 and p_lat + p_radius_km / 110.0
     and g.longitude between p_lng - p_radius_km / (110.0 * greatest(cos(radians(p_lat::float8)), 0.1))::numeric
                         and p_lng + p_radius_km / (110.0 * greatest(cos(radians(p_lat::float8)), 0.1))::numeric
     and not (g.id = any (coalesce(p_exclude, '{}')))
     and private.garage_active_jobs(g.id) < g.max_active_jobs
     and d.km <= p_radius_km
   order by d.km, g.id
   limit 25;
$$;

-- Sends a new round of offers. Request row must already be locked by caller.
-- Returns the number of garages asked. Zero -> the request is no_response.
create or replace function private.start_assistance_round(p_request uuid, p_exclude uuid[], p_actor_kind text)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.assistance_requests;
  v_timeout int := private.assistance_setting_int('assistance_offer_timeout_seconds', 60, 20, 300);
  v_expires timestamptz := now() + make_interval(secs => v_timeout);
  v_count int := 0;
  r record;
  v_from public.assistance_status;
begin
  select * into v_req from public.assistance_requests where id = p_request;
  v_from := v_req.status;
  for r in select * from private.eligible_garages(v_req.latitude, v_req.longitude, v_req.search_radius_km,
                                                  v_req.breakdown_type, v_req.vehicle_type, p_exclude)
  loop
    insert into public.assistance_offers (request_id, garage_id, round, distance_km, expires_at)
    values (v_req.id, r.garage_id, v_req.round, r.distance_km, v_expires)
    on conflict (request_id, garage_id, round) do nothing;
    v_count := v_count + 1;
    perform private.notify_garage(r.garage_id, 'assistance.new_offer',
      'New roadside request ' || r.distance_km::text || ' km away',
      private.breakdown_label(v_req.breakdown_type)
        || coalesce(', ' || nullif(v_req.vehicle_make_model, ''), '')
        || '. Respond within ' || v_timeout::text || ' seconds.',
      jsonb_build_object('request_id', v_req.id, 'round', v_req.round, 'expires_at', v_expires, 'route', '/requests'),
      'assistance.offer:' || v_req.id::text || ':' || v_req.round::text);
  end loop;
  if v_count = 0 then
    update public.assistance_requests
       set status = 'no_response', round_started_at = now(), round_expires_at = now()
     where id = p_request;
    perform private.log_assistance_event(p_request, v_from, 'no_response', p_actor_kind, null,
      format('No available garage within %s km', v_req.search_radius_km));
  else
    update public.assistance_requests
       set status = 'searching', round_started_at = now(), round_expires_at = v_expires
     where id = p_request;
    perform private.log_assistance_event(p_request, v_from, 'searching', p_actor_kind, null,
      format('Sent to %s garage(s) within %s km', v_count, v_req.search_radius_km));
  end if;
  return v_count;
end;
$$;

-- Closes a searching round whose time is up (or whose garages all said no).
-- Pending offers expire; a garage that keeps ignoring is switched offline.
-- Caller must hold the request row lock. Returns true when it changed status.
create or replace function private.close_assistance_round(p_request uuid, p_force boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.assistance_requests;
  v_pause int := private.assistance_setting_int('assistance_auto_pause_after_ignored', 3, 1, 50);
  r record;
begin
  select * into v_req from public.assistance_requests where id = p_request;
  if v_req.status <> 'searching' or (not p_force and v_req.round_expires_at > now()) then
    return false;
  end if;
  for r in
    update public.assistance_offers o set status = 'expired'
     where o.request_id = p_request and o.status = 'pending'
    returning o.garage_id
  loop
    update public.garages g
       set consecutive_ignored = g.consecutive_ignored + 1
     where g.id = r.garage_id;
    update public.garages g
       set is_online = false, auto_paused_at = now(), online_changed_at = now()
     where g.id = r.garage_id and g.is_online and g.consecutive_ignored >= v_pause;
    if found then
      perform private.notify_garage(r.garage_id, 'assistance.auto_paused', 'Garage switched offline',
        format('You missed %s requests in a row, so we switched the garage offline. Switch it back on when someone can respond.', v_pause),
        jsonb_build_object('route', '/requests'));
    end if;
  end loop;
  update public.assistance_requests set status = 'no_response' where id = p_request;
  perform private.log_assistance_event(p_request, 'searching', 'no_response', 'system', null, 'No garage accepted in time');
  perform private.notify(v_req.customer_id, 'assistance', 'assistance.no_response', 'No garage accepted yet',
    case when v_req.search_radius_km < (select max(x) from unnest(private.assistance_radii()) x)
      then 'Open the app to search a wider area.' else 'Open the app to try again.' end,
    jsonb_build_object('request_id', p_request, 'route', '/assistance/' || p_request::text),
    'assistance.no_response:' || p_request::text || ':' || v_req.round::text);
  return true;
end;
$$;

-- Locks a request, closes its round if due, and returns the fresh row.
create or replace function private.lock_assistance_request(p_request uuid)
returns public.assistance_requests
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  select * into v from public.assistance_requests where id = p_request for update;
  if not found then
    perform private.raise_error(404, 'request_not_found');
  end if;
  if v.status = 'searching' and v.round_expires_at <= now() then
    perform private.close_assistance_round(p_request);
    select * into v from public.assistance_requests where id = p_request;
  end if;
  return v;
end;
$$;

create or replace function private.assistance_garage_public(p_garage uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', g.id, 'name', g.name, 'business_name', coalesce(b.display_name, b.legal_name),
    'contact_phone', g.contact_phone, 'address', concat_ws(', ', g.address_line1, g.address_line2, g.city),
    'latitude', g.latitude, 'longitude', g.longitude, 'avg_rating', g.avg_rating, 'rating_count', g.rating_count)
    from public.garages g join public.businesses b on b.id = g.business_id
   where g.id = p_garage;
$$;

-- What the customer sees.
create or replace function private.assistance_customer_json(r public.assistance_requests, p_detail boolean default true)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id,
    'reference', r.reference,
    'status', r.status,
    'breakdown_type', r.breakdown_type,
    'description', r.description,
    'vehicle_type', r.vehicle_type,
    'vehicle_make_model', r.vehicle_make_model,
    'vehicle_number', r.vehicle_number,
    'latitude', r.latitude,
    'longitude', r.longitude,
    'location_source', r.location_source,
    'address_text', r.address_text,
    'landmark', r.landmark,
    'contact_phone', r.contact_phone,
    'search_radius_km', r.search_radius_km,
    'next_radius_km', (select min(x) from unnest(private.assistance_radii()) x where x > r.search_radius_km),
    'round', r.round,
    'round_expires_at', r.round_expires_at,
    'seconds_left', case when r.status = 'searching'
                      then greatest(0, ceil(extract(epoch from r.round_expires_at - now())))::int else 0 end,
    'garages_notified', (select count(*) from public.assistance_offers o where o.request_id = r.id and o.round = r.round),
    'garages_pending', (select count(*) from public.assistance_offers o
                         where o.request_id = r.id and o.round = r.round and o.status = 'pending'),
    'garage', case when r.assigned_garage_id is not null then private.assistance_garage_public(r.assigned_garage_id) end,
    'garage_location', (select jsonb_build_object('latitude', l.latitude, 'longitude', l.longitude, 'updated_at', l.updated_at)
                          from public.garage_live_locations l
                         where l.request_id = r.id and r.status = any (private.assistance_assigned_statuses())),
    'accepted_at', r.accepted_at,
    'eta_minutes', r.eta_minutes,
    'eta_updated_at', r.eta_updated_at,
    'estimate_amount_paise', r.estimate_amount_paise,
    'estimate_note', r.estimate_note,
    'estimate_status', r.estimate_status,
    'final_amount_paise', r.final_amount_paise,
    'completed_at', r.completed_at,
    'closed_at', r.closed_at,
    'created_at', r.created_at,
    'updated_at', r.updated_at,
    'last_cancellation', (select jsonb_build_object('cancelled_by', c.cancelled_by, 'reason_code', c.reason_code,
                                                    'note', c.note, 'created_at', c.created_at,
                                                    'garage_name', (select g.name from public.garages g where g.id = c.garage_id))
                            from public.assistance_cancellations c where c.request_id = r.id
                           order by c.created_at desc limit 1),
    'review', (select jsonb_build_object('rating', v.rating, 'comment', v.comment, 'created_at', v.created_at)
                 from public.assistance_reviews v where v.request_id = r.id),
    'events', case when p_detail then
                (select coalesce(jsonb_agg(jsonb_build_object('to_status', e.to_status, 'note', e.note,
                                                              'actor_kind', e.actor_kind, 'created_at', e.created_at)
                                           order by e.id), '[]'::jsonb)
                   from public.assistance_events e where e.request_id = r.id) end
  );
$$;

-- What a garage sees. Before it is assigned: no name, phone or exact pin.
create or replace function private.assistance_garage_json(r public.assistance_requests, p_garage uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with o as (
    select * from public.assistance_offers
     where request_id = r.id and garage_id = p_garage
     order by round desc limit 1
  ), assigned as (
    select r.assigned_garage_id is not distinct from p_garage
           and (r.status = any (private.assistance_assigned_statuses()) or r.status = 'completed') as yes
  )
  select jsonb_build_object(
    'id', r.id,
    'reference', r.reference,
    'status', r.status,
    'garage_id', p_garage,
    'is_assigned', (select yes from assigned),
    'offer_id', (select id from o),
    'offer_status', (select status from o),
    'offer_expires_at', (select expires_at from o),
    'seconds_left', (select case when o.status = 'pending'
                              then greatest(0, ceil(extract(epoch from o.expires_at - now())))::int else 0 end from o),
    'distance_km', coalesce((select distance_km from o),
                            (select private.distance_km(r.latitude, r.longitude, g.latitude, g.longitude)
                               from public.garages g where g.id = p_garage)),
    'breakdown_type', r.breakdown_type,
    'description', r.description,
    'vehicle_type', r.vehicle_type,
    'vehicle_make_model', r.vehicle_make_model,
    'vehicle_number', case when (select yes from assigned) then r.vehicle_number end,
    'area', r.address_text,
    'latitude', case when (select yes from assigned) then r.latitude else round(r.latitude, 2) end,
    'longitude', case when (select yes from assigned) then r.longitude else round(r.longitude, 2) end,
    'location_exact', (select yes from assigned),
    'location_source', r.location_source,
    'location_accuracy_m', r.location_accuracy_m,
    'landmark', case when (select yes from assigned) then r.landmark end,
    'customer_name', case when (select yes from assigned)
                       then coalesce(r.contact_name, (select p.full_name from public.profiles p where p.id = r.customer_id)) end,
    'customer_phone', case when (select yes from assigned) then r.contact_phone end,
    'accepted_at', r.accepted_at,
    'eta_minutes', r.eta_minutes,
    'estimate_amount_paise', r.estimate_amount_paise,
    'estimate_note', r.estimate_note,
    'estimate_status', r.estimate_status,
    'final_amount_paise', r.final_amount_paise,
    'completed_at', r.completed_at,
    'created_at', r.created_at,
    'updated_at', r.updated_at,
    'review', case when (select yes from assigned) then
                (select jsonb_build_object('rating', v.rating, 'comment', v.comment)
                   from public.assistance_reviews v where v.request_id = r.id and v.hidden_at is null) end,
    'cancellation', (select jsonb_build_object('cancelled_by', c.cancelled_by, 'reason_code', c.reason_code, 'note', c.note,
                                               'created_at', c.created_at)
                       from public.assistance_cancellations c
                      where c.request_id = r.id and (c.garage_id = p_garage or c.cancelled_by <> 'garage')
                      order by c.created_at desc limit 1)
  );
$$;

create or replace function private.clean_phone(p text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := nullif(regexp_replace(coalesce(p, ''), '[\s()-]', '', 'g'), '');
begin
  if v ~ '^[6-9][0-9]{9}$' then
    v := '+91' || v;
  elsif v ~ '^91[6-9][0-9]{9}$' then
    v := '+' || v;
  end if;
  return case when v ~ '^\+[1-9][0-9]{7,14}$' then v end;
end;
$$;

-------------------------------------------------------------------------------
-- Customer RPCs
-------------------------------------------------------------------------------

-- Verified garages near a point (guests too). Offline / busy garages are
-- listed with available=false so the customer sees what exists nearby.
create or replace function public.find_nearby_garages(
  p_latitude numeric, p_longitude numeric, p_radius_km numeric default 5,
  p_breakdown_type public.assistance_breakdown_type default null, p_vehicle_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_radius numeric := least(greatest(coalesce(p_radius_km, 5), 1), 15);
begin
  if p_latitude is null or p_longitude is null or p_latitude not between -90 and 90 or p_longitude not between -180 and 180 then
    perform private.raise_error(422, 'invalid_location');
  end if;
  return coalesce((
    select jsonb_agg(x order by (x ->> 'available')::boolean desc, (x ->> 'distance_km')::numeric)
      from (
        select jsonb_build_object(
          'id', g.id,
          'name', g.name,
          'business_name', coalesce(b.display_name, b.legal_name),
          'address', concat_ws(', ', g.address_line1, g.city),
          'latitude', g.latitude,
          'longitude', g.longitude,
          'distance_km', d.km,
          'services', to_jsonb(g.services),
          'vehicle_types', to_jsonb(g.vehicle_types),
          'avg_rating', g.avg_rating,
          'rating_count', g.rating_count,
          'is_online', g.is_online,
          'open_now', private.garage_open_now(g.opens_at, g.closes_at),
          'opens_at', to_char(g.opens_at, 'HH24:MI'),
          'closes_at', to_char(g.closes_at, 'HH24:MI'),
          'available', g.is_online and private.garage_open_now(g.opens_at, g.closes_at)
                       and private.garage_active_jobs(g.id) < g.max_active_jobs,
          'supports_breakdown', p_breakdown_type is null or p_breakdown_type = 'other' or p_breakdown_type = any (g.services),
          'supports_vehicle', p_vehicle_type is null or p_vehicle_type = any (g.vehicle_types)
        ) as x
          from public.garages g
          join public.businesses b on b.id = g.business_id
          cross join lateral (select private.distance_km(p_latitude, p_longitude, g.latitude, g.longitude) as km) d
         where g.status = 'active' and b.status = 'active' and b.archived_at is null
           and g.latitude between p_latitude - v_radius / 110.0 and p_latitude + v_radius / 110.0
           and d.km <= v_radius
         order by d.km
         limit 50
      ) s), '[]'::jsonb);
end;
$$;

-- p_data: breakdown_type, description, vehicle_type, vehicle_make_model,
-- vehicle_number, latitude, longitude, location_accuracy_m, location_source,
-- address_text, landmark, contact_name, contact_phone.
-- Retrying with the same client_request_id returns the same request. While an
-- open request exists it is returned instead (with existing = true).
create or replace function public.create_assistance_request(p_client_request_id text, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_req public.assistance_requests;
  v_phone text;
  v_breakdown public.assistance_breakdown_type;
  v_vehicle text := nullif(trim(coalesce(p_data ->> 'vehicle_type', '')), '');
  v_lat numeric;
  v_lng numeric;
  v_source text := coalesce(nullif(p_data ->> 'location_source', ''), 'gps');
begin
  if v_user is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if p_client_request_id is null or char_length(p_client_request_id) not between 8 and 80 then
    perform private.raise_error(422, 'client_request_id_required');
  end if;
  if private.is_platform_staff() then
    perform private.raise_error(403, 'staff_cannot_request');
  end if;

  -- Retry of the same tap.
  select * into v_req from public.assistance_requests where customer_id = v_user and client_request_id = p_client_request_id;
  if found then
    v_req := private.lock_assistance_request(v_req.id);
    return private.assistance_customer_json(v_req) || jsonb_build_object('existing', true);
  end if;
  -- Another request is still open.
  select * into v_req from public.assistance_requests
   where customer_id = v_user and status = any (private.assistance_open_statuses());
  if found then
    v_req := private.lock_assistance_request(v_req.id);
    if v_req.status = any (private.assistance_open_statuses()) then
      return private.assistance_customer_json(v_req) || jsonb_build_object('existing', true);
    end if;
  end if;
  if (select count(*) from public.assistance_requests
       where customer_id = v_user and created_at > now() - interval '1 hour') >= 6 then
    perform private.raise_error(422, 'too_many_requests', 'Too many requests in the last hour. Please call support.');
  end if;

  begin
    v_breakdown := (p_data ->> 'breakdown_type')::public.assistance_breakdown_type;
    v_lat := (p_data ->> 'latitude')::numeric;
    v_lng := (p_data ->> 'longitude')::numeric;
  exception when others then
    perform private.raise_error(422, 'invalid_input', 'Breakdown type and location are required');
  end;
  if v_breakdown is null then
    perform private.raise_error(422, 'invalid_breakdown_type', 'Pick what went wrong');
  end if;
  if v_lat is null or v_lng is null or v_lat not between -90 and 90 or v_lng not between -180 and 180 then
    perform private.raise_error(422, 'invalid_location', 'We need your location to find a garage');
  end if;
  if v_vehicle is not null and not (v_vehicle = any (private.assistance_vehicle_types())) then
    perform private.raise_error(422, 'invalid_vehicle_type');
  end if;
  if v_source not in ('gps', 'last_known', 'manual') then
    v_source := 'gps';
  end if;
  v_phone := coalesce(private.clean_phone(p_data ->> 'contact_phone'),
                      private.clean_phone((select p.phone from public.profiles p where p.id = v_user)));
  if v_phone is null then
    perform private.raise_error(422, 'phone_required', 'Add a phone number so the garage can call you');
  end if;

  insert into public.assistance_requests (
    customer_id, client_request_id, breakdown_type, description, vehicle_type, vehicle_make_model, vehicle_number,
    latitude, longitude, location_accuracy_m, location_source, address_text, landmark, contact_name, contact_phone,
    search_radius_km, round, status)
  values (
    v_user, p_client_request_id, v_breakdown, nullif(left(trim(coalesce(p_data ->> 'description', '')), 500), ''),
    v_vehicle, nullif(left(trim(coalesce(p_data ->> 'vehicle_make_model', '')), 80), ''),
    nullif(upper(left(regexp_replace(coalesce(p_data ->> 'vehicle_number', ''), '\s', '', 'g'), 20)), ''),
    round(v_lat, 6), round(v_lng, 6),
    case when (p_data ->> 'location_accuracy_m') ~ '^[0-9]+(\.[0-9]+)?$'
         then least(round((p_data ->> 'location_accuracy_m')::numeric)::int, 100000) end,
    v_source, nullif(left(trim(coalesce(p_data ->> 'address_text', '')), 300), ''),
    nullif(left(trim(coalesce(p_data ->> 'landmark', '')), 200), ''),
    nullif(left(trim(coalesce(p_data ->> 'contact_name', '')), 120), ''), v_phone,
    (private.assistance_radii())[1], 1, 'searching')
  on conflict do nothing
  returning * into v_req;
  if v_req.id is null then
    -- Lost a race with a parallel tap: return whatever won.
    select * into v_req from public.assistance_requests
     where customer_id = v_user and (client_request_id = p_client_request_id or status = any (private.assistance_open_statuses()))
     order by created_at desc limit 1;
    return private.assistance_customer_json(v_req) || jsonb_build_object('existing', true);
  end if;
  perform private.log_assistance_event(v_req.id, null, 'searching', 'customer', null, 'Request created');
  perform private.start_assistance_round(v_req.id, '{}', 'customer');
  select * into v_req from public.assistance_requests where id = v_req.id;
  return private.assistance_customer_json(v_req) || jsonb_build_object('existing', false);
end;
$$;

create or replace function private.require_own_request(p_request uuid)
returns public.assistance_requests
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if not exists (select 1 from public.assistance_requests where id = p_request and customer_id = (select auth.uid())) then
    perform private.raise_error(404, 'request_not_found');
  end if;
  v := private.lock_assistance_request(p_request);
  return v;
end;
$$;

-- Current state of one request (closes an expired round first). Null id =
-- the caller's open request, or null when there is none.
create or replace function public.get_my_assistance_request(p_request_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_id uuid := p_request_id;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if v_id is null then
    select id into v_id from public.assistance_requests
     where customer_id = (select auth.uid()) and status = any (private.assistance_open_statuses());
    if v_id is null then
      return null;
    end if;
  end if;
  v := private.require_own_request(v_id);
  return private.assistance_customer_json(v);
end;
$$;

create or replace function public.list_my_assistance_requests(p_limit int default 50)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.assistance_customer_json(r, false) order by r.created_at desc), '[]'::jsonb)
    from (select * from public.assistance_requests
           where customer_id = (select auth.uid())
           order by created_at desc
           limit least(greatest(coalesce(p_limit, 50), 1), 200)) r;
$$;

-- Customer approved a wider radius after no garage accepted.
create or replace function public.expand_assistance_search(p_request_id uuid, p_radius_km int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_asked uuid[];
begin
  v := private.require_own_request(p_request_id);
  if v.status <> 'no_response' then
    perform private.raise_error(409, 'invalid_status', 'You can widen the search only when no garage has accepted');
  end if;
  if not (p_radius_km = any (private.assistance_radii())) or p_radius_km <= v.search_radius_km then
    perform private.raise_error(422, 'invalid_radius', 'Pick a larger search distance');
  end if;
  select coalesce(array_agg(distinct garage_id), '{}') into v_asked from public.assistance_offers where request_id = v.id;
  update public.assistance_requests set search_radius_km = p_radius_km, round = round + 1 where id = v.id;
  perform private.start_assistance_round(v.id, v_asked, 'customer');
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_customer_json(v);
end;
$$;

-- Ask again at the current radius: after no response, or after the assigned
-- garage cancelled. Garages that rejected or cancelled this request are left out.
create or replace function public.retry_assistance_search(p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_skip uuid[];
begin
  v := private.require_own_request(p_request_id);
  if v.status not in ('no_response', 'garage_cancelled') then
    perform private.raise_error(409, 'invalid_status', 'This request is not waiting for a new search');
  end if;
  select coalesce(array_agg(distinct garage_id), '{}') into v_skip from (
    select garage_id from public.assistance_offers where request_id = v.id and status in ('rejected', 'cancelled')
    union
    select garage_id from public.assistance_cancellations where request_id = v.id and garage_id is not null
  ) s;
  update public.assistance_requests set round = round + 1 where id = v.id;
  perform private.start_assistance_round(v.id, v_skip, 'customer');
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_customer_json(v);
end;
$$;

create or replace function public.cancel_assistance_request(p_request_id uuid, p_reason_code text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_code text := coalesce(nullif(trim(p_reason_code), ''), 'other');
  r record;
begin
  v := private.require_own_request(p_request_id);
  if not (v.status = any (private.assistance_open_statuses())) then
    perform private.raise_error(409, 'invalid_status', 'This request is already closed');
  end if;
  if v.status = 'service_in_progress' then
    perform private.raise_error(409, 'service_in_progress', 'The garage has started the repair. Please talk to them.');
  end if;
  if v_code !~ '^[a-z_]{2,40}$' then
    perform private.raise_error(422, 'invalid_reason');
  end if;
  insert into public.assistance_cancellations (request_id, garage_id, cancelled_by, actor_id, reason_code, note, stage)
  values (v.id, v.assigned_garage_id, 'customer', (select auth.uid()), v_code, nullif(left(trim(coalesce(p_note, '')), 500), ''), v.status);
  for r in
    update public.assistance_offers set status = 'withdrawn'
     where request_id = v.id and status = 'pending' returning garage_id
  loop
    perform private.notify_garage(r.garage_id, 'assistance.offer_withdrawn', 'Request cancelled',
      'The customer cancelled this roadside request.', jsonb_build_object('request_id', v.id, 'route', '/requests'));
  end loop;
  if v.assigned_garage_id is not null then
    perform private.notify_garage(v.assigned_garage_id, 'assistance.cancelled', 'Customer cancelled the job',
      'Job ' || v.reference || ' was cancelled by the customer.', jsonb_build_object('request_id', v.id, 'route', '/requests'));
  end if;
  update public.assistance_requests
     set status = 'cancelled_by_customer', closed_at = now(), assigned_garage_id = null
   where id = v.id;
  delete from public.garage_live_locations where request_id = v.id;
  perform private.log_assistance_event(v.id, v.status, 'cancelled_by_customer', 'customer', v.assigned_garage_id, v_code);
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_customer_json(v);
end;
$$;

create or replace function public.respond_to_estimate(p_request_id uuid, p_approve boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  v := private.require_own_request(p_request_id);
  if v.status <> 'estimate_shared' or v.estimate_status is distinct from 'pending' then
    perform private.raise_error(409, 'no_pending_estimate');
  end if;
  update public.assistance_requests
     set estimate_status = case when p_approve then 'approved' else 'declined' end
   where id = v.id;
  perform private.log_assistance_event(v.id, v.status, v.status, 'customer', v.assigned_garage_id,
    case when p_approve then 'Estimate approved' else 'Estimate declined' end);
  perform private.notify_garage(v.assigned_garage_id, 'assistance.estimate_' || case when p_approve then 'approved' else 'declined' end,
    case when p_approve then 'Estimate approved' else 'Estimate declined' end,
    'Job ' || v.reference || ': the customer ' || case when p_approve then 'approved' else 'declined' end || ' your estimate.',
    jsonb_build_object('request_id', v.id, 'route', '/requests/' || v.id::text));
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_customer_json(v);
end;
$$;

create or replace function public.submit_assistance_review(p_request_id uuid, p_rating int, p_comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  v := private.require_own_request(p_request_id);
  if v.status <> 'completed' then
    perform private.raise_error(409, 'not_completed', 'You can rate the garage after the job is completed');
  end if;
  if p_rating is null or p_rating not between 1 and 5 then
    perform private.raise_error(422, 'invalid_rating');
  end if;
  if exists (select 1 from public.assistance_reviews where request_id = v.id) then
    perform private.raise_error(409, 'already_reviewed');
  end if;
  insert into public.assistance_reviews (request_id, garage_id, customer_id, rating, comment)
  values (v.id, v.assigned_garage_id, v.customer_id, p_rating, nullif(left(trim(coalesce(p_comment, '')), 500), ''));
  update public.garages g
     set avg_rating = s.avg, rating_count = s.n
    from (select round(avg(rating)::numeric, 2) as avg, count(*)::int as n
            from public.assistance_reviews where garage_id = v.assigned_garage_id and hidden_at is null) s
   where g.id = v.assigned_garage_id;
  perform private.notify_garage(v.assigned_garage_id, 'assistance.reviewed', 'New rating: ' || p_rating || ' stars',
    'For job ' || v.reference || '.', jsonb_build_object('request_id', v.id, 'route', '/requests/' || v.id::text));
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_customer_json(v);
end;
$$;

-------------------------------------------------------------------------------
-- Garage RPCs
-------------------------------------------------------------------------------

create or replace function public.set_garage_online(p_garage_id uuid, p_online boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  perform private.require_garage_permission(p_garage_id, 'assist.respond');
  select * into v_garage from public.garages where id = p_garage_id for update;
  if p_online and v_garage.status <> 'active' then
    perform private.raise_error(409, 'garage_not_verified', 'The garage can go online after it is verified');
  end if;
  update public.garages
     set is_online = coalesce(p_online, false),
         online_changed_at = case when is_online is distinct from coalesce(p_online, false) then now() else online_changed_at end,
         last_seen_at = now(),
         consecutive_ignored = case when p_online then 0 else consecutive_ignored end,
         auto_paused_at = case when p_online then null else auto_paused_at end
   where id = p_garage_id
  returning * into v_garage;
  return private.garage_json(v_garage);
end;
$$;

-- Pending offers and jobs for the garages the caller works at (all when p_garage_id is null).
create or replace function public.list_garage_requests(p_garage_id uuid default null, p_scope text default 'live')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garages uuid[];
  r record;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select coalesce(array_agg(g.id), '{}') into v_garages
    from public.garages g
   where (p_garage_id is null or g.id = p_garage_id) and private.has_garage_permission(g.id, 'assist.respond');
  if p_garage_id is not null and cardinality(v_garages) = 0 then
    perform private.raise_error(403, 'forbidden');
  end if;
  -- Close rounds that ran out so expired cards disappear without waiting for the job.
  for r in
    select distinct q.id from public.assistance_requests q
      join public.assistance_offers o on o.request_id = q.id and o.round = q.round
     where o.garage_id = any (v_garages) and q.status = 'searching' and q.round_expires_at <= now()
  loop
    perform private.lock_assistance_request(r.id);
  end loop;
  update public.garages set last_seen_at = now() where id = any (v_garages) and is_online;

  if p_scope = 'history' then
    return coalesce((
      select jsonb_agg(private.assistance_garage_json(q, x.garage_id) order by q.updated_at desc)
        from (select distinct on (o.request_id) o.request_id, o.garage_id
                from public.assistance_offers o
               where o.garage_id = any (v_garages)
                 and (o.status in ('rejected', 'expired', 'withdrawn', 'cancelled')
                      or exists (select 1 from public.assistance_requests q2
                                  where q2.id = o.request_id and q2.assigned_garage_id = o.garage_id
                                    and q2.status = 'completed')
                      or exists (select 1 from public.assistance_requests q3
                                  where q3.id = o.request_id and o.status = 'accepted'
                                    and q3.status in ('cancelled_by_customer', 'cancelled_by_admin', 'expired')))
               order by o.request_id, o.sent_at desc
               limit 200) x
        join public.assistance_requests q on q.id = x.request_id), '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'offers', coalesce((
      select jsonb_agg(private.assistance_garage_json(q, o.garage_id) order by o.sent_at desc)
        from public.assistance_offers o
        join public.assistance_requests q on q.id = o.request_id and q.round = o.round
       where o.garage_id = any (v_garages) and o.status = 'pending' and q.status = 'searching' and o.expires_at > now()),
      '[]'::jsonb),
    'jobs', coalesce((
      select jsonb_agg(private.assistance_garage_json(q, q.assigned_garage_id) order by q.accepted_at desc)
        from public.assistance_requests q
       where q.assigned_garage_id = any (v_garages) and q.status = any (private.assistance_assigned_statuses())),
      '[]'::jsonb),
    'server_time', now()
  );
end;
$$;

-- One request as seen by a garage that was offered it or is assigned to it.
create or replace function public.get_garage_request(p_request_id uuid, p_garage_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  perform private.require_garage_permission(p_garage_id, 'assist.respond');
  if not exists (select 1 from public.assistance_offers where request_id = p_request_id and garage_id = p_garage_id)
     and not exists (select 1 from public.assistance_requests where id = p_request_id and assigned_garage_id = p_garage_id) then
    perform private.raise_error(404, 'request_not_found');
  end if;
  v := private.lock_assistance_request(p_request_id);
  return private.assistance_garage_json(v, p_garage_id);
end;
$$;

-- The first garage to accept wins. The request row lock serializes accepts;
-- every check is repeated after the lock is held.
create or replace function public.accept_assistance_offer(p_offer_id uuid, p_eta_minutes int default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.assistance_offers;
  v public.assistance_requests;
  v_garage public.garages;
  r record;
begin
  select * into v_offer from public.assistance_offers where id = p_offer_id;
  if not found then
    perform private.raise_error(404, 'offer_not_found');
  end if;
  perform private.require_garage_permission(v_offer.garage_id, 'assist.respond');
  if p_eta_minutes is not null and p_eta_minutes not between 1 and 600 then
    perform private.raise_error(422, 'invalid_eta');
  end if;

  v := private.lock_assistance_request(v_offer.request_id);
  select * into v_offer from public.assistance_offers where id = p_offer_id for update;

  if v.status <> 'searching' or v.round <> v_offer.round then
    if v.assigned_garage_id is not null and v.assigned_garage_id <> v_offer.garage_id then
      perform private.raise_error(409, 'already_taken', 'Another garage accepted this request first');
    end if;
    perform private.raise_error(409, 'request_closed', 'This request is no longer open');
  end if;
  if v_offer.status <> 'pending' then
    perform private.raise_error(409, 'offer_' || v_offer.status::text, 'This request is no longer open for you');
  end if;
  if v_offer.expires_at <= now() then
    perform private.raise_error(409, 'offer_expired', 'Time to accept has run out');
  end if;

  select * into v_garage from public.garages where id = v_offer.garage_id for update;
  if v_garage.status <> 'active' then
    perform private.raise_error(409, 'garage_not_active');
  end if;
  if private.garage_active_jobs(v_garage.id) >= v_garage.max_active_jobs then
    perform private.raise_error(409, 'garage_at_capacity', 'Finish a current job first, or raise the job limit');
  end if;

  update public.assistance_offers
     set status = 'accepted', responded_at = now(), responded_by = (select auth.uid())
   where id = v_offer.id;
  update public.assistance_requests
     set status = 'accepted', assigned_garage_id = v_offer.garage_id, accepted_at = now(),
         eta_minutes = coalesce(p_eta_minutes, greatest(5, ceil(v_offer.distance_km * 1.4 / 25.0 * 60)::int)),
         eta_updated_at = now()
   where id = v.id;
  update public.garages set consecutive_ignored = 0, last_seen_at = now() where id = v_garage.id;
  for r in
    update public.assistance_offers set status = 'withdrawn'
     where request_id = v.id and status = 'pending' and id <> v_offer.id
    returning garage_id
  loop
    perform private.notify_garage(r.garage_id, 'assistance.offer_withdrawn', 'Taken by another garage',
      'Another garage accepted this roadside request first.', jsonb_build_object('request_id', v.id, 'route', '/requests'));
  end loop;
  perform private.log_assistance_event(v.id, 'searching', 'accepted', 'garage', v_garage.id, v_garage.name || ' accepted');
  select * into v from public.assistance_requests where id = v.id;
  perform private.notify(v.customer_id, 'assistance', 'assistance.accepted', v_garage.name || ' is coming to help',
    'Expected in about ' || v.eta_minutes || ' minutes. Contact: ' || v_garage.contact_phone,
    jsonb_build_object('request_id', v.id, 'route', '/assistance/' || v.id::text));
  return private.assistance_garage_json(v, v_garage.id);
end;
$$;

create or replace function public.reject_assistance_offer(p_offer_id uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.assistance_offers;
  v public.assistance_requests;
begin
  select * into v_offer from public.assistance_offers where id = p_offer_id;
  if not found then
    perform private.raise_error(404, 'offer_not_found');
  end if;
  perform private.require_garage_permission(v_offer.garage_id, 'assist.respond');
  v := private.lock_assistance_request(v_offer.request_id);
  select * into v_offer from public.assistance_offers where id = p_offer_id for update;
  if v_offer.status <> 'pending' then
    return private.assistance_garage_json(v, v_offer.garage_id);
  end if;
  update public.assistance_offers
     set status = 'rejected', responded_at = now(), responded_by = (select auth.uid()),
         reject_reason = nullif(left(trim(coalesce(p_reason, '')), 200), '')
   where id = v_offer.id;
  update public.garages set consecutive_ignored = 0, last_seen_at = now() where id = v_offer.garage_id;
  -- Everyone said no: tell the customer now instead of waiting out the timer.
  if v.status = 'searching'
     and not exists (select 1 from public.assistance_offers
                      where request_id = v.id and round = v.round and status = 'pending') then
    perform private.close_assistance_round(v.id, true);
  end if;
  select * into v from public.assistance_requests where id = v.id;
  return private.assistance_garage_json(v, v_offer.garage_id);
end;
$$;

create or replace function private.require_assigned_garage(p_request uuid)
returns public.assistance_requests
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v from public.assistance_requests where id = p_request for update;
  if not found or v.assigned_garage_id is null
     or not private.has_garage_permission(v.assigned_garage_id, 'assist.respond') then
    perform private.raise_error(404, 'request_not_found');
  end if;
  return v;
end;
$$;

create or replace function private.is_valid_assistance_step(p_from public.assistance_status, p_to public.assistance_status)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case p_from
    when 'accepted' then p_to in ('on_the_way', 'arrived')
    when 'on_the_way' then p_to in ('arrived')
    when 'arrived' then p_to in ('inspection_started')
    when 'inspection_started' then p_to in ('estimate_shared', 'service_in_progress')
    when 'estimate_shared' then p_to in ('estimate_shared', 'service_in_progress')
    when 'service_in_progress' then p_to in ('completed')
    else false
  end;
$$;

create or replace function public.update_assistance_status(
  p_request_id uuid, p_status public.assistance_status, p_note text default null,
  p_estimate_paise bigint default null, p_final_paise bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_garage public.garages;
  v_title text;
  v_body text;
begin
  v := private.require_assigned_garage(p_request_id);
  if not private.is_valid_assistance_step(v.status, p_status) then
    perform private.raise_error(409, 'invalid_transition',
      format('Cannot move from %s to %s', replace(v.status::text, '_', ' '), replace(p_status::text, '_', ' ')));
  end if;
  select * into v_garage from public.garages where id = v.assigned_garage_id;
  if p_status = 'estimate_shared' then
    if p_estimate_paise is null or p_estimate_paise < 0 or p_estimate_paise > 10000000 then
      perform private.raise_error(422, 'estimate_required', 'Enter the estimated amount');
    end if;
    update public.assistance_requests
       set status = 'estimate_shared', estimate_amount_paise = p_estimate_paise,
           estimate_note = nullif(left(trim(coalesce(p_note, '')), 500), ''), estimate_status = 'pending',
           estimate_shared_at = now()
     where id = v.id;
  elsif p_status = 'service_in_progress' then
    if v.status = 'estimate_shared' and v.estimate_status is distinct from 'approved' then
      perform private.raise_error(409, 'estimate_not_approved', 'Wait for the customer to approve the estimate');
    end if;
    update public.assistance_requests set status = p_status where id = v.id;
  elsif p_status = 'completed' then
    if p_final_paise is not null and (p_final_paise < 0 or p_final_paise > 10000000) then
      perform private.raise_error(422, 'invalid_amount');
    end if;
    update public.assistance_requests
       set status = 'completed', completed_at = now(), closed_at = now(),
           final_amount_paise = coalesce(p_final_paise,
             case when estimate_status = 'approved' then estimate_amount_paise end)
     where id = v.id;
    delete from public.garage_live_locations where request_id = v.id;
  else
    update public.assistance_requests set status = p_status where id = v.id;
  end if;
  perform private.log_assistance_event(v.id, v.status, p_status, 'garage', v.assigned_garage_id, p_note);
  select * into v from public.assistance_requests where id = v.id;
  v_title := case p_status
    when 'on_the_way' then v_garage.name || ' is on the way'
    when 'arrived' then v_garage.name || ' has arrived'
    when 'inspection_started' then 'Inspection started'
    when 'estimate_shared' then 'Estimate: Rs ' || to_char(v.estimate_amount_paise / 100.0, 'FM999999990.00')
    when 'service_in_progress' then 'Repair in progress'
    when 'completed' then 'Service completed'
  end;
  v_body := case p_status
    when 'on_the_way' then 'Expected in about ' || coalesce(v.eta_minutes, 0) || ' minutes.'
    when 'estimate_shared' then 'Open the app to approve or decline the estimate.'
    when 'completed' then 'Please rate ' || v_garage.name || '.'
    else 'Job ' || v.reference || '.'
  end;
  perform private.notify(v.customer_id, 'assistance', 'assistance.' || p_status::text, v_title, v_body,
    jsonb_build_object('request_id', v.id, 'route', '/assistance/' || v.id::text),
    'assistance.' || p_status::text || ':' || v.id::text || ':' || extract(epoch from now())::bigint::text);
  return private.assistance_garage_json(v, v.assigned_garage_id);
end;
$$;

-- The assigned garage drops the job. The customer can search again.
create or replace function public.garage_cancel_assistance(p_request_id uuid, p_reason_code text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_garage uuid;
  v_name text;
  v_code text := coalesce(nullif(trim(p_reason_code), ''), 'other');
begin
  v := private.require_assigned_garage(p_request_id);
  if not (v.status = any (private.assistance_assigned_statuses())) then
    perform private.raise_error(409, 'invalid_status', 'This job is already closed');
  end if;
  if v_code !~ '^[a-z_]{2,40}$' then
    perform private.raise_error(422, 'invalid_reason');
  end if;
  if v_code = 'other' and nullif(trim(coalesce(p_note, '')), '') is null then
    perform private.raise_error(422, 'reason_required', 'Tell the customer why you are cancelling');
  end if;
  v_garage := v.assigned_garage_id;
  select name into v_name from public.garages where id = v_garage;
  insert into public.assistance_cancellations (request_id, garage_id, cancelled_by, actor_id, reason_code, note, stage)
  values (v.id, v_garage, 'garage', (select auth.uid()), v_code, nullif(left(trim(coalesce(p_note, '')), 500), ''), v.status);
  update public.assistance_offers set status = 'cancelled'
   where request_id = v.id and garage_id = v_garage and status = 'accepted';
  update public.assistance_requests
     set status = 'garage_cancelled', assigned_garage_id = null, accepted_at = null, eta_minutes = null,
         eta_updated_at = null, estimate_amount_paise = null, estimate_note = null, estimate_status = null,
         estimate_shared_at = null
   where id = v.id;
  delete from public.garage_live_locations where request_id = v.id;
  perform private.log_assistance_event(v.id, v.status, 'garage_cancelled', 'garage', v_garage, v_code);
  perform private.notify(v.customer_id, 'assistance', 'assistance.garage_cancelled', v_name || ' cancelled',
    'Tap to find another garage near you.', jsonb_build_object('request_id', v.id, 'route', '/assistance/' || v.id::text));
  select * into v from public.assistance_requests where id = v.id;
  return private.assistance_garage_json(v, v_garage);
end;
$$;

-- Live position while on the job. ETA comes from the app (route-plan) when
-- available, otherwise a straight-line estimate at 25 km/h.
create or replace function public.update_garage_location(
  p_request_id uuid, p_latitude numeric, p_longitude numeric, p_eta_minutes int default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  v_eta int;
begin
  v := private.require_assigned_garage(p_request_id);
  if not (v.status = any (private.assistance_assigned_statuses())) then
    perform private.raise_error(409, 'invalid_status');
  end if;
  if p_latitude is null or p_longitude is null or p_latitude not between -90 and 90 or p_longitude not between -180 and 180 then
    perform private.raise_error(422, 'invalid_location');
  end if;
  insert into public.garage_live_locations (request_id, garage_id, latitude, longitude, updated_at)
  values (v.id, v.assigned_garage_id, round(p_latitude, 6), round(p_longitude, 6), now())
  on conflict (request_id) do update
    set latitude = excluded.latitude, longitude = excluded.longitude, garage_id = excluded.garage_id, updated_at = now();
  if v.status in ('accepted', 'on_the_way') then
    v_eta := case when p_eta_minutes between 0 and 600 then p_eta_minutes
                  else ceil(private.distance_km(p_latitude, p_longitude, v.latitude, v.longitude) * 1.4 / 25.0 * 60)::int end;
    update public.assistance_requests set eta_minutes = least(v_eta, 600), eta_updated_at = now() where id = v.id;
  end if;
  update public.garages set last_seen_at = now() where id = v.assigned_garage_id;
  return jsonb_build_object('eta_minutes', v_eta);
end;
$$;

-------------------------------------------------------------------------------
-- Scheduled job (every minute): close rounds that ran out and requests left
-- waiting on the customer.
-------------------------------------------------------------------------------

create or replace function public.run_assistance_jobs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_rounds int := 0;
  v_closed int := 0;
  v_idle int := private.assistance_setting_int('assistance_idle_close_minutes', 30, 5, 1440);
begin
  for r in select id from public.assistance_requests where status = 'searching' and round_expires_at <= now() loop
    perform private.lock_assistance_request(r.id);
    v_rounds := v_rounds + 1;
  end loop;
  for r in
    select id, status, customer_id from public.assistance_requests
     where status in ('no_response', 'garage_cancelled') and updated_at < now() - make_interval(mins => v_idle)
     for update skip locked
  loop
    update public.assistance_requests set status = 'expired', closed_at = now() where id = r.id;
    insert into public.assistance_cancellations (request_id, cancelled_by, reason_code, note, stage)
    values (r.id, 'system', 'timed_out', 'No garage was found in time', r.status);
    perform private.log_assistance_event(r.id, r.status, 'expired', 'system', null, 'Closed after waiting');
    perform private.notify(r.customer_id, 'assistance', 'assistance.expired', 'Roadside request closed',
      'We could not find a garage in time. You can ask again any time.',
      jsonb_build_object('request_id', r.id, 'route', '/assistance/' || r.id::text));
    v_closed := v_closed + 1;
  end loop;
  return jsonb_build_object('rounds_closed', v_rounds, 'requests_expired', v_closed);
end;
$$;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('chargekaro-assistance-jobs', '* * * * *', 'select public.run_assistance_jobs()');
  end if;
end;
$$;

-------------------------------------------------------------------------------
-- Instant push for roadside notifications. dispatch-notifications normally
-- runs once a minute; offers last 60 seconds, so new 'assistance'
-- notifications call it straight away through pg_net. Needs two Vault
-- secrets (see docs/assistance.md): functions_base_url and cron_secret.
-- Without them (or without pg_net) this does nothing and the cron still runs.
-------------------------------------------------------------------------------

create or replace function private.kick_push_dispatch()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_url text;
  v_secret text;
begin
  if not exists (select 1 from new_rows where category = 'assistance') then
    return null;
  end if;
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_net')
     or not exists (select 1 from pg_catalog.pg_namespace where nspname = 'vault') then
    return null;
  end if;
  begin
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1' into v_url using 'functions_base_url';
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1' into v_secret using 'cron_secret';
    if v_url is null or v_secret is null then
      return null;
    end if;
    execute 'select net.http_post(url := $1, headers := $2, body := $3)'
      using rtrim(v_url, '/') || '/dispatch-notifications',
            jsonb_build_object('x-cron-secret', v_secret, 'Content-Type', 'application/json'),
            '{}'::jsonb;
  exception when others then
    -- Never block the workflow on push; the per-minute dispatch still runs.
    null;
  end;
  return null;
end;
$$;

create trigger notifications_kick_assistance_push
  after insert on public.notifications
  referencing new table as new_rows
  for each statement execute function private.kick_push_dispatch();

-------------------------------------------------------------------------------
-- RLS, Realtime and privileges
-------------------------------------------------------------------------------

alter table public.assistance_requests enable row level security;
alter table public.assistance_offers enable row level security;
alter table public.assistance_events enable row level security;
alter table public.assistance_cancellations enable row level security;
alter table public.assistance_reviews enable row level security;
alter table public.garage_live_locations enable row level security;

revoke all on public.assistance_requests, public.assistance_offers, public.assistance_events,
  public.assistance_cancellations, public.assistance_reviews, public.garage_live_locations
  from anon, authenticated;
grant select on public.assistance_requests, public.assistance_offers, public.garage_live_locations to authenticated;
grant all on public.assistance_requests, public.assistance_offers, public.assistance_events,
  public.assistance_cancellations, public.assistance_reviews, public.garage_live_locations to service_role;

-- Customers: their own requests. Garages: only once assigned (the row holds
-- the phone number and exact location). Admin: with assistance.read_all.
create policy assistance_requests_select on public.assistance_requests for select to authenticated using (
  customer_id = (select auth.uid())
  or (assigned_garage_id is not null and private.has_garage_permission(assigned_garage_id, 'assist.respond'))
  or private.has_platform_permission('assistance.read_all'));

-- Offer rows carry no customer details; garages subscribe to them for new cards.
create policy assistance_offers_select on public.assistance_offers for select to authenticated using (
  private.has_garage_permission(garage_id, 'assist.respond')
  or private.has_platform_permission('assistance.read_all'));

create policy garage_live_locations_select on public.garage_live_locations for select to authenticated using (
  exists (select 1 from public.assistance_requests r where r.id = request_id and r.customer_id = (select auth.uid()))
  or private.has_garage_permission(garage_id, 'assist.respond')
  or private.has_platform_permission('assistance.read_all'));

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table
      public.assistance_requests, public.assistance_offers, public.garage_live_locations;
  end if;
end;
$$;

revoke execute on function
  private.assistance_open_statuses(),
  private.assistance_assigned_statuses(),
  private.assistance_setting_int(text, int, int, int),
  private.assistance_radii(),
  private.log_assistance_event(uuid, public.assistance_status, public.assistance_status, text, uuid, text),
  private.notify_garage(uuid, text, text, text, jsonb, text),
  private.breakdown_label(public.assistance_breakdown_type),
  private.garage_active_jobs(uuid),
  private.eligible_garages(numeric, numeric, numeric, public.assistance_breakdown_type, text, uuid[]),
  private.start_assistance_round(uuid, uuid[], text),
  private.close_assistance_round(uuid, boolean),
  private.lock_assistance_request(uuid),
  private.assistance_garage_public(uuid),
  private.assistance_customer_json(public.assistance_requests, boolean),
  private.assistance_garage_json(public.assistance_requests, uuid),
  private.clean_phone(text),
  private.require_own_request(uuid),
  private.require_assigned_garage(uuid),
  private.is_valid_assistance_step(public.assistance_status, public.assistance_status),
  private.kick_push_dispatch()
from public, anon, authenticated;

revoke execute on function
  public.find_nearby_garages(numeric, numeric, numeric, public.assistance_breakdown_type, text),
  public.create_assistance_request(text, jsonb),
  public.get_my_assistance_request(uuid),
  public.list_my_assistance_requests(int),
  public.expand_assistance_search(uuid, int),
  public.retry_assistance_search(uuid),
  public.cancel_assistance_request(uuid, text, text),
  public.respond_to_estimate(uuid, boolean),
  public.submit_assistance_review(uuid, int, text),
  public.set_garage_online(uuid, boolean),
  public.list_garage_requests(uuid, text),
  public.get_garage_request(uuid, uuid),
  public.accept_assistance_offer(uuid, int),
  public.reject_assistance_offer(uuid, text),
  public.update_assistance_status(uuid, public.assistance_status, text, bigint, bigint),
  public.garage_cancel_assistance(uuid, text, text),
  public.update_garage_location(uuid, numeric, numeric, int),
  public.run_assistance_jobs()
from public, anon, authenticated;

grant execute on function
  public.find_nearby_garages(numeric, numeric, numeric, public.assistance_breakdown_type, text)
to anon, authenticated;

grant execute on function
  public.create_assistance_request(text, jsonb),
  public.get_my_assistance_request(uuid),
  public.list_my_assistance_requests(int),
  public.expand_assistance_search(uuid, int),
  public.retry_assistance_search(uuid),
  public.cancel_assistance_request(uuid, text, text),
  public.respond_to_estimate(uuid, boolean),
  public.submit_assistance_review(uuid, int, text),
  public.set_garage_online(uuid, boolean),
  public.list_garage_requests(uuid, text),
  public.get_garage_request(uuid, uuid),
  public.accept_assistance_offer(uuid, int),
  public.reject_assistance_offer(uuid, text),
  public.update_assistance_status(uuid, public.assistance_status, text, bigint, bigint),
  public.garage_cancel_assistance(uuid, text, text),
  public.update_garage_location(uuid, numeric, numeric, int)
to authenticated;

grant execute on function public.run_assistance_jobs() to service_role;
