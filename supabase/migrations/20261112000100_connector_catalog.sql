-- Connector list managed by ChargeKaro staff.
--
-- Owners pick a charging point's connector from this list. When their
-- connector is missing they request a new one ("Other – request a new
-- connector") with a photo of the plug; platform staff approve or reject it.
-- New owners' requests are decided while reviewing the station application,
-- existing owners' requests on the Connector requests page.
--
-- charging_connectors.connector_type stays the public.connector_type enum (many
-- functions take it as a parameter). Approving a new connector adds its code
-- to the enum. Postgres only lets a new enum value be used once the
-- transaction that added it has committed, so a pending point keeps the
-- placeholder 'other' and is switched to the new code by
-- apply_connector_requests(), which the admin app calls right after an
-- approval (and pg_cron runs every minute as a safety net).
--
-- While a point's connector is pending or rejected it cannot take bookings.
-- Customers are offered only connectors that a live station actually has.

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

create table public.connector_catalog (
  code text primary key check (code ~ '^[a-z0-9][a-z0-9_]{1,39}$' and code <> 'other'),
  label text not null check (char_length(trim(label)) between 2 and 40),
  current_type public.current_type not null,
  hint text check (hint is null or char_length(hint) <= 120),
  sort_order int not null default 100,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index connector_catalog_label_key on public.connector_catalog (lower(label));

comment on table public.connector_catalog is
  'Connector types owners pick from and customers filter by. Codes are values of public.connector_type.';

insert into public.connector_catalog (code, label, current_type, hint, sort_order) values
  ('ccs2', 'CCS2', 'dc', 'Fast DC · Nexon EV, MG ZS EV, Creta EV and most new cars', 10),
  ('type2_ac', 'Type 2 AC', 'ac', 'AC charging for most cars', 20),
  ('bharat_dc001', 'Bharat DC-001', 'dc', 'Older Tata and Mahindra DC chargers', 30),
  ('bharat_ac001', 'Bharat AC-001', 'ac', 'Older AC chargers', 40),
  ('chademo', 'CHAdeMO', 'dc', 'Nissan Leaf and older imported cars', 50),
  ('gb_t', 'GB/T', 'dc', 'Some imported cars and buses', 60),
  ('type1_ac', 'Type 1 AC', 'ac', 'Older imported cars', 70),
  ('type6_lev', 'LEV (2W / 3W)', 'dc', 'Electric scooters and autos', 80),
  ('three_pin_socket', '3-pin socket', 'ac', 'Scooters, autos and portable chargers', 90)
on conflict (code) do nothing;

create type public.connector_request_status as enum ('pending', 'approved', 'rejected');

create table public.connector_requests (
  id uuid primary key default gen_random_uuid(),
  label text not null check (char_length(trim(label)) between 2 and 40),
  current_type public.current_type not null,
  max_power_kw numeric(6, 2) check (max_power_kw is null or (max_power_kw > 0 and max_power_kw <= 1000)),
  cars text check (cars is null or char_length(cars) <= 120),
  -- station-media/{business}/{station}/{random}.{ext}
  photo_path text not null check (char_length(photo_path) between 5 and 300),
  business_id uuid not null references public.businesses (id) on delete cascade,
  station_id uuid not null references public.stations (id) on delete cascade,
  charging_point_id uuid references public.charging_points (id) on delete set null,
  status public.connector_request_status not null default 'pending',
  -- The catalog code the point gets: set on approval (new or existing).
  code text references public.connector_catalog (code),
  -- Whether the point took bookings before the request turned them off.
  point_was_bookable boolean not null default true,
  requested_by uuid references public.profiles (id) on delete set null,
  decided_by uuid references public.profiles (id) on delete set null,
  decided_at timestamptz,
  decision_note text check (decision_note is null or char_length(decision_note) <= 500),
  applied_at timestamptz,
  created_at timestamptz not null default now(),
  check (status <> 'approved' or code is not null),
  check (status <> 'rejected' or decision_note is not null)
);
create unique index connector_requests_point_pending_key on public.connector_requests (charging_point_id)
  where status = 'pending';
create index connector_requests_status_idx on public.connector_requests (status, created_at desc);
create index connector_requests_station_idx on public.connector_requests (station_id, created_at desc);

alter table public.connector_catalog enable row level security;
alter table public.connector_requests enable row level security;

-- The list is public: the customer app shows it before sign-in.
create policy connector_catalog_select on public.connector_catalog for select to anon, authenticated using (true);
create policy connector_requests_select on public.connector_requests for select to authenticated
  using (requested_by = (select auth.uid())
         or private.has_station_permission(station_id, 'points.manage')
         or private.has_platform_permission('connectors.manage')
         or private.has_platform_permission('applications.review'));

grant select on public.connector_catalog to anon, authenticated;
grant select on public.connector_requests to authenticated;

insert into public.platform_permissions (code, description) values
  ('connectors.manage', 'Approve or reject new connector types and edit the connector list')
on conflict do nothing;
insert into public.platform_role_permissions (role, permission) values ('admin', 'connectors.manage')
on conflict do nothing;

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- "NACS (Tesla)" -> 'nacs_tesla'
create or replace function private.connector_code_for(p_label text)
returns text
language sql
immutable
set search_path = ''
as $$
  select left(trim(both '_' from regexp_replace(lower(coalesce(p_label, '')), '[^a-z0-9]+', '_', 'g')), 40);
$$;

-- True while the point's connector waits for approval or was rejected and
-- not changed since: such a point must not take bookings.
create or replace function private.point_connector_blocked(p_point uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.charging_connectors c where c.charging_point_id = p_point and c.connector_type = 'other')
     and exists (select 1 from public.connector_requests r
                  where r.charging_point_id = p_point and r.applied_at is null
                    and r.status in ('pending', 'rejected')
                    and r.created_at = (select max(r2.created_at) from public.connector_requests r2
                                         where r2.charging_point_id = p_point));
$$;

create or replace function private.guard_point_connector_booking()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.booking_enabled and not old.booking_enabled and private.point_connector_blocked(new.id) then
    perform private.raise_error(422, 'connector_not_approved',
      'This point can take bookings once ChargeKaro approves its connector');
  end if;
  return new;
end;
$$;

create trigger charging_points_connector_guard before update of booking_enabled on public.charging_points
  for each row execute function private.guard_point_connector_booking();

-------------------------------------------------------------------------------
-- Reading the list
-------------------------------------------------------------------------------

-- Active connectors, in display order. in_use: a live, bookable point at an
-- active station has it (the customer app offers only those).
create or replace function public.list_connector_types(p_include_inactive boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', k.code, 'label', k.label, 'current_type', k.current_type, 'hint', k.hint,
           'sort_order', k.sort_order, 'is_active', k.is_active,
           'in_use', exists (
             select 1 from public.charging_connectors c
               join public.charging_points p on p.id = c.charging_point_id
               join public.stations s on s.id = p.station_id
              where c.connector_type::text = k.code and p.archived_at is null and p.booking_enabled
                and s.status = 'active'))
         order by k.sort_order, k.label), '[]'::jsonb)
  from public.connector_catalog k
  where k.is_active or (p_include_inactive and private.has_platform_permission('connectors.manage'));
$$;

-------------------------------------------------------------------------------
-- Requests
-------------------------------------------------------------------------------

-- Owner (or a member who manages points) asks for a connector that is not in
-- the list, for a point that already exists. The point's connector should be
-- 'other' (set by the app); the point stops taking bookings until approved.
-- If the name matches a connector already in the list, nothing is created and
-- {status: 'exists', code} is returned so the app can use it instead.
create or replace function public.request_connector(
  p_charging_point_id uuid,
  p_label text,
  p_current_type public.current_type,
  p_max_power_kw numeric default null,
  p_cars text default null,
  p_photo_path text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_label text := nullif(regexp_replace(trim(coalesce(p_label, '')), '\s+', ' ', 'g'), '');
  v_point public.charging_points;
  v_station public.stations;
  v_code text;
  v_id uuid;
  v_existing public.connector_requests;
begin
  if v_user is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v_point from public.charging_points where id = p_charging_point_id and archived_at is null;
  if not found then
    perform private.raise_error(404, 'charging_point_not_found');
  end if;
  if not private.has_station_permission(v_point.station_id, 'points.manage') then
    perform private.raise_error(403, 'forbidden');
  end if;
  if v_label is null or char_length(v_label) not between 2 and 40 then
    perform private.raise_error(422, 'connector_name_invalid', 'Connector names must be 2 to 40 characters');
  end if;
  if nullif(trim(coalesce(p_photo_path, '')), '') is null then
    perform private.raise_error(422, 'connector_photo_required', 'Add a photo of the plug');
  end if;
  if (select count(*) from public.connector_requests
       where requested_by = v_user and created_at > now() - interval '1 day') >= 20 then
    perform private.raise_error(422, 'too_many_requests', 'Too many connector requests today');
  end if;

  v_code := private.connector_code_for(v_label);
  select code into v_code from public.connector_catalog
   where is_active and (lower(label) = lower(v_label) or code = v_code);
  if v_code is not null then
    return jsonb_build_object('status', 'exists', 'code', v_code);
  end if;

  select * into v_station from public.stations where id = v_point.station_id;

  -- One open request per point: a new one replaces the details.
  select * into v_existing from public.connector_requests
   where charging_point_id = v_point.id and status = 'pending' for update;
  if found then
    update public.connector_requests
       set label = v_label, current_type = p_current_type, max_power_kw = p_max_power_kw,
           cars = left(nullif(trim(p_cars), ''), 120), photo_path = trim(p_photo_path), requested_by = v_user,
           created_at = now()
     where id = v_existing.id
    returning id into v_id;
  else
    insert into public.connector_requests (label, current_type, max_power_kw, cars, photo_path, business_id,
                                           station_id, charging_point_id, point_was_bookable, requested_by)
    values (v_label, p_current_type, p_max_power_kw, left(nullif(trim(p_cars), ''), 120), trim(p_photo_path),
            v_station.business_id, v_station.id, v_point.id, v_point.booking_enabled, v_user)
    returning id into v_id;
  end if;

  update public.charging_points set booking_enabled = false where id = v_point.id and booking_enabled;

  perform private.notify_platform_staff('connectors.manage', 'system', 'connector.requested',
    'New connector requested', '"' || v_label || '" at ' || v_station.name || ' needs review.',
    jsonb_build_object('connector_request_id', v_id, 'station_id', v_station.id), 'connector.requested:' || v_id);
  return jsonb_build_object('status', 'pending', 'request_id', v_id);
end;
$$;

-- Requests with what a reviewer needs to decide. Staff with
-- connectors.manage see all; application reviewers see one station's.
-- Members who manage points see their own station's.
create or replace function public.list_connector_requests(
  p_status public.connector_request_status default null,
  p_station_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (private.has_platform_permission('connectors.manage')
          or (p_station_id is not null and (private.has_platform_permission('applications.review')
                                            or private.has_station_permission(p_station_id, 'points.manage')))) then
    perform private.raise_error(403, 'forbidden');
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', r.id, 'label', r.label, 'current_type', r.current_type, 'max_power_kw', r.max_power_kw,
             'cars', r.cars, 'photo_path', r.photo_path, 'status', r.status, 'code', r.code,
             'decision_note', r.decision_note, 'decided_at', r.decided_at, 'applied_at', r.applied_at,
             'created_at', r.created_at,
             'business_id', r.business_id, 'business_name', coalesce(b.display_name, b.legal_name),
             'station_id', r.station_id, 'station_name', s.name, 'station_status', s.status,
             'charging_point_id', r.charging_point_id, 'point_code', p.code,
             'requested_by_name', pr.full_name,
             -- A new owner's request is decided with the station application.
             'new_owner', s.status = 'draft',
             'similar', (select jsonb_agg(k.label) from public.connector_catalog k
                          where k.is_active and k.current_type = r.current_type
                            and (k.label ilike '%' || split_part(r.label, ' ', 1) || '%'
                                 or r.label ilike '%' || k.label || '%')))
           order by r.created_at desc), '[]'::jsonb)
    from public.connector_requests r
    join public.businesses b on b.id = r.business_id
    join public.stations s on s.id = r.station_id
    left join public.charging_points p on p.id = r.charging_point_id
    left join public.profiles pr on pr.id = r.requested_by
    where (p_status is null or r.status = p_status)
      and (p_station_id is null or r.station_id = p_station_id)
  );
end;
$$;

-- Approve or reject. Approving adds the connector to the list (the reviewer
-- may correct the name), or maps the request onto a connector already in the
-- list (p_code). The point is switched over by apply_connector_requests(),
-- which must run in a later transaction.
create or replace function public.decide_connector_request(
  p_request_id uuid,
  p_approve boolean,
  p_note text default null,
  p_label text default null,
  p_code text default null,
  p_hint text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.connector_requests;
  v_label text;
  v_code text;
  v_station public.stations;
begin
  select * into r from public.connector_requests where id = p_request_id for update;
  if not found then
    perform private.raise_error(404, 'connector_request_not_found');
  end if;
  select * into v_station from public.stations where id = r.station_id;
  if not (private.has_platform_permission('connectors.manage')
          or (v_station.status = 'draft' and private.has_platform_permission('applications.review'))) then
    perform private.raise_error(403, 'forbidden');
  end if;
  if r.status <> 'pending' then
    perform private.raise_error(409, 'connector_request_decided', 'This request was already decided');
  end if;
  if not p_approve and nullif(trim(p_note), '') is null then
    perform private.raise_error(422, 'reason_required', 'Give a reason for rejecting');
  end if;

  if p_approve then
    if nullif(trim(p_code), '') is not null then
      select code into v_code from public.connector_catalog where code = trim(p_code);
      if v_code is null then
        perform private.raise_error(404, 'connector_not_found');
      end if;
    else
      v_label := coalesce(nullif(regexp_replace(trim(coalesce(p_label, '')), '\s+', ' ', 'g'), ''), r.label);
      if char_length(v_label) not between 2 and 40 then
        perform private.raise_error(422, 'connector_name_invalid', 'Connector names must be 2 to 40 characters');
      end if;
      v_code := private.connector_code_for(v_label);
      if v_code !~ '^[a-z0-9][a-z0-9_]{1,39}$' or v_code = 'other' then
        perform private.raise_error(422, 'connector_name_invalid', 'Use letters or digits in the connector name');
      end if;
      if exists (select 1 from public.connector_catalog where code = v_code or lower(label) = lower(v_label)) then
        select code into v_code from public.connector_catalog where code = v_code or lower(label) = lower(v_label) limit 1;
        update public.connector_catalog set is_active = true, updated_at = now() where code = v_code;
      else
        execute format('alter type public.connector_type add value if not exists %L', v_code);
        insert into public.connector_catalog (code, label, current_type, hint)
        values (v_code, v_label, r.current_type,
                left(coalesce(nullif(trim(p_hint), ''), r.cars), 120));
      end if;
    end if;
  end if;

  update public.connector_requests
     set status = case when p_approve then 'approved'::public.connector_request_status else 'rejected' end,
         code = v_code, decided_by = (select auth.uid()), decided_at = now(),
         decision_note = nullif(trim(p_note), '')
   where id = r.id;

  perform private.write_audit('connector_request.' || case when p_approve then 'approve' else 'reject' end,
    'connector_requests', r.id::text, to_jsonb(r), jsonb_build_object('code', v_code), p_note);

  if r.requested_by is not null then
    perform private.notify(r.requested_by, 'system',
      case when p_approve then 'connector.approved' else 'connector.rejected' end,
      case when p_approve then 'Connector approved' else 'Connector not approved' end,
      case when p_approve
        then '"' || r.label || '" is approved. Point ' || coalesce((select code from public.charging_points where id = r.charging_point_id), '') || ' can take bookings again.'
        else '"' || r.label || '" was not approved: ' || trim(p_note) || ' Please choose another connector for the point.' end,
      jsonb_build_object('connector_request_id', r.id, 'station_id', r.station_id));
  end if;
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end, 'code', v_code);
end;
$$;

-- Switches points of approved requests from 'other' to their new connector
-- and turns bookings back on where the request turned them off. Safe to call
-- any time; returns how many requests it finished.
create or replace function private.apply_connector_requests()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.connector_requests;
  v_done int := 0;
  v_rows int;
begin
  for r in select * from public.connector_requests
            where status = 'approved' and applied_at is null for update skip locked loop
    -- The enum value must be committed before it can be stored.
    if not exists (select 1 from pg_catalog.pg_enum e
                    where e.enumtypid = 'public.connector_type'::regtype and e.enumlabel = r.code) then
      continue;
    end if;
    begin
      if r.charging_point_id is not null then
        execute 'update public.charging_connectors set connector_type = $1::public.connector_type
                  where charging_point_id = $2 and connector_type = ''other'''
          using r.code, r.charging_point_id;
        get diagnostics v_rows = row_count;
        -- Only when the point still waited for this connector: an owner who
        -- picked another one meanwhile keeps their own booking setting.
        if v_rows > 0 and r.point_was_bookable then
          update public.charging_points set booking_enabled = true
           where id = r.charging_point_id and archived_at is null and not booking_enabled;
        end if;
      end if;
      update public.connector_requests set applied_at = now() where id = r.id;
      v_done := v_done + 1;
    exception when unsafe_new_enum_value_usage then
      -- Added in this same transaction: the next call will finish it.
      null;
    end;
  end loop;
  return v_done;
end;
$$;

create or replace function public.apply_connector_requests()
returns int
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (private.has_platform_permission('connectors.manage') or private.has_platform_permission('applications.review')) then
    perform private.raise_error(403, 'forbidden');
  end if;
  return private.apply_connector_requests();
end;
$$;

-- Staff edit how a connector is shown, or switch it off (it is then not
-- offered to owners or customers; existing points keep it).
create or replace function public.update_connector_type(
  p_code text,
  p_label text,
  p_hint text default null,
  p_is_active boolean default true,
  p_sort_order int default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before public.connector_catalog;
  v_label text := nullif(regexp_replace(trim(coalesce(p_label, '')), '\s+', ' ', 'g'), '');
begin
  perform private.require_platform_permission('connectors.manage');
  select * into v_before from public.connector_catalog where code = p_code for update;
  if not found then
    perform private.raise_error(404, 'connector_not_found');
  end if;
  if v_label is null or char_length(v_label) not between 2 and 40 then
    perform private.raise_error(422, 'connector_name_invalid', 'Connector names must be 2 to 40 characters');
  end if;
  if exists (select 1 from public.connector_catalog where lower(label) = lower(v_label) and code <> p_code) then
    perform private.raise_error(409, 'connector_name_taken', 'Another connector already has this name');
  end if;
  update public.connector_catalog
     set label = v_label, hint = left(nullif(trim(p_hint), ''), 120), is_active = coalesce(p_is_active, true),
         sort_order = coalesce(p_sort_order, sort_order), updated_at = now()
   where code = p_code;
  perform private.write_audit('connector_type.update', 'connector_catalog', p_code, to_jsonb(v_before),
    jsonb_build_object('label', v_label, 'hint', p_hint, 'is_active', p_is_active), null);
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function private.connector_code_for(text) from public, anon, authenticated;
revoke execute on function private.point_connector_blocked(uuid) from public, anon, authenticated;
revoke execute on function private.apply_connector_requests() from public, anon, authenticated;
revoke execute on function private.guard_point_connector_booking() from public, anon, authenticated;

revoke execute on function public.list_connector_types(boolean) from public;
grant execute on function public.list_connector_types(boolean) to anon, authenticated;

revoke execute on function
  public.request_connector(uuid, text, public.current_type, numeric, text, text),
  public.list_connector_requests(public.connector_request_status, uuid),
  public.decide_connector_request(uuid, boolean, text, text, text, text),
  public.apply_connector_requests(),
  public.update_connector_type(text, text, text, boolean, int)
from public, anon;
grant execute on function
  public.request_connector(uuid, text, public.current_type, numeric, text, text),
  public.list_connector_requests(public.connector_request_status, uuid),
  public.decide_connector_request(uuid, boolean, text, text, text, text),
  public.apply_connector_requests(),
  public.update_connector_type(text, text, text, boolean, int)
to authenticated;

-- Safety net: finish approved requests every minute where pg_cron exists.
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.schedule('chargekaro-apply-connectors', '* * * * *', 'select private.apply_connector_requests()');
  end if;
exception when others then
  raise notice 'pg_cron schedule skipped: %', sqlerrm;
end;
$$;
