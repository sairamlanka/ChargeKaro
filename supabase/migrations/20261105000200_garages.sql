-- Roadside assistance, part 2: garages run from the same business account as
-- charging stations.
--
--   * businesses.capabilities says what a business offers: charging, garage
--     or both. Existing businesses stay charging-only, so the business app
--     shows them exactly what it showed before.
--   * garages are branches of a business, verified by the platform like
--     stations are.
--   * New member permissions garage.edit, assist.respond and assist.manage,
--     and a mechanic role, scoped to garages through garage_assignments.

-------------------------------------------------------------------------------
-- Business capabilities
-------------------------------------------------------------------------------

alter table public.businesses
  add column capabilities text[] not null default array['charging']
    constraint businesses_capabilities_valid
      check (cardinality(capabilities) between 1 and 2 and capabilities <@ array['charging', 'garage']);

-- Capabilities change only through set_business_capabilities / create_garage.
create or replace function private.guard_business_capabilities()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if private.is_client_write() and new.capabilities is distinct from old.capabilities then
    perform private.raise_error(403, 'protected_field', 'Use set_business_capabilities');
  end if;
  return new;
end;
$$;

create trigger businesses_guard_capabilities before update on public.businesses
  for each row execute function private.guard_business_capabilities();

-------------------------------------------------------------------------------
-- Member permissions and the mechanic role
-------------------------------------------------------------------------------

create or replace function private.business_permission_codes()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array[
    'station.edit', 'availability.edit', 'points.manage', 'points.status',
    'bookings.view', 'bookings.checkin', 'bookings.manage',
    'maintenance.report', 'maintenance.manage', 'documents.manage', 'reports.view',
    'garage.edit', 'assist.respond', 'assist.manage'
  ];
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
    else array['bookings.view', 'bookings.checkin', 'points.status', 'maintenance.report']
  end;
$$;

-- Mechanics only ever hold roadside permissions.
alter table public.business_members
  add constraint business_members_mechanic_limits
    check (role::text <> 'mechanic' or permissions <@ array['assist.respond', 'assist.manage']);

-------------------------------------------------------------------------------
-- Garages
-------------------------------------------------------------------------------

create type public.garage_status as enum (
  'draft',                 -- being set up by the business
  'pending_verification',  -- submitted, waiting for the platform
  'active',                -- verified; can receive requests
  'rejected',              -- platform asked for changes; can be resubmitted
  'suspended',             -- platform suspended it
  'deactivated'            -- closed by the business
);

create type public.assistance_breakdown_type as enum (
  'battery_issue', 'out_of_charge', 'tyre_puncture', 'mechanical_issue', 'towing', 'other'
);

create or replace function private.assistance_vehicle_types()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['two_wheeler', 'three_wheeler', 'four_wheeler', 'commercial'];
$$;

create table public.garages (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete restrict,
  name text not null check (char_length(trim(name)) between 2 and 120),
  description text check (description is null or char_length(description) <= 1000),
  address_line1 text not null check (char_length(trim(address_line1)) between 3 and 200),
  address_line2 text check (address_line2 is null or char_length(address_line2) <= 200),
  city text not null check (char_length(trim(city)) between 2 and 80),
  district text not null check (char_length(trim(district)) between 2 and 80),
  state text not null check (char_length(trim(state)) between 2 and 80),
  postal_code text not null check (postal_code ~ '^[1-9][0-9]{5}$'),
  latitude numeric(9, 6) not null check (latitude between -90 and 90),
  longitude numeric(9, 6) not null check (longitude between -180 and 180),
  contact_phone text not null check (contact_phone ~ '^\+[1-9][0-9]{7,14}$'),
  services public.assistance_breakdown_type[] not null check (cardinality(services) between 1 and 6),
  vehicle_types text[] not null default array['two_wheeler', 'four_wheeler']
    check (cardinality(vehicle_types) >= 1
           and vehicle_types <@ array['two_wheeler', 'three_wheeler', 'four_wheeler', 'commercial']),
  max_active_jobs int not null default 1 check (max_active_jobs between 1 and 20),
  -- Daily hours in India time. Both null = open 24 hours.
  opens_at time,
  closes_at time,
  is_online boolean not null default false,
  online_changed_at timestamptz,
  last_seen_at timestamptz,
  consecutive_ignored int not null default 0,
  auto_paused_at timestamptz,
  status public.garage_status not null default 'draft',
  status_reason text check (status_reason is null or char_length(status_reason) <= 500),
  submitted_at timestamptz,
  verified_at timestamptz,
  verified_by uuid references public.profiles (id),
  status_changed_at timestamptz,
  status_changed_by uuid references public.profiles (id),
  avg_rating numeric(3, 2),
  rating_count int not null default 0,
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint garages_hours_pair check ((opens_at is null) = (closes_at is null)),
  constraint garages_hours_order check (opens_at is null or opens_at <> closes_at)
);

create index garages_business_idx on public.garages (business_id);
create index garages_geo_idx on public.garages (latitude, longitude) where status = 'active';
create index garages_status_idx on public.garages (status);

create trigger garages_updated_at before update on public.garages
  for each row execute function private.set_updated_at();
create trigger garages_audit after insert or update or delete on public.garages
  for each row execute function private.audit_row_change();

create table public.garage_assignments (
  member_id uuid not null references public.business_members (id) on delete cascade,
  garage_id uuid not null references public.garages (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (member_id, garage_id)
);

create index garage_assignments_garage_idx on public.garage_assignments (garage_id);

create or replace function private.validate_garage_assignment()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.business_members m join public.garages g on g.business_id = m.business_id
     where m.id = new.member_id and g.id = new.garage_id) then
    perform private.raise_error(422, 'assignment_business_mismatch', 'Member and garage belong to different businesses');
  end if;
  return new;
end;
$$;

create trigger garage_assignments_validate before insert or update on public.garage_assignments
  for each row execute function private.validate_garage_assignment();
create trigger garage_assignments_audit after insert or delete on public.garage_assignments
  for each row execute function private.audit_row_change();

-- Verification documents (files live in the garage-documents bucket under
-- <business_id>/<garage_id>/...).
create table public.garage_documents (
  id uuid primary key default gen_random_uuid(),
  garage_id uuid not null references public.garages (id) on delete cascade,
  doc_type text not null check (doc_type in ('trade_licence', 'gst_certificate', 'owner_id_proof', 'shop_photo', 'other')),
  storage_path text not null unique,
  file_name text check (file_name is null or char_length(file_name) <= 200),
  review_status text not null default 'pending' check (review_status in ('pending', 'approved', 'rejected')),
  review_note text check (review_note is null or char_length(review_note) <= 500),
  reviewed_by uuid references public.profiles (id),
  reviewed_at timestamptz,
  uploaded_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);

create index garage_documents_garage_idx on public.garage_documents (garage_id, created_at);

-------------------------------------------------------------------------------
-- Authorization helpers
-------------------------------------------------------------------------------

-- Owner: everything on every garage of the business.
-- Others: only listed permissions, only on assigned garages.
create or replace function private.has_garage_permission(p_garage uuid, p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.garages g
      join public.business_members m on m.business_id = g.business_id
     where g.id = p_garage
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and (m.role = 'owner'
            or (p_permission = any (m.permissions)
                and exists (select 1 from public.garage_assignments a where a.member_id = m.id and a.garage_id = g.id)))
  );
$$;

create or replace function private.can_view_garage(p_garage uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.garages g
      join public.business_members m on m.business_id = g.business_id
     where g.id = p_garage
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and (m.role = 'owner'
            or exists (select 1 from public.garage_assignments a where a.member_id = m.id and a.garage_id = g.id))
  );
$$;

create or replace function private.require_garage_permission(p_garage uuid, p_permission text)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if not exists (select 1 from public.garages where id = p_garage) then
    perform private.raise_error(404, 'garage_not_found');
  end if;
  if not private.has_garage_permission(p_garage, p_permission) then
    perform private.raise_error(403, 'forbidden', format('Missing garage permission %s', p_permission));
  end if;
end;
$$;

-- Is the garage open right now (India time)? Overnight hours wrap midnight.
create or replace function private.garage_open_now(p_opens time, p_closes time, p_at timestamptz default now())
returns boolean
language sql
stable
set search_path = ''
as $$
  select case
    when p_opens is null then true
    when p_opens < p_closes then (p_at at time zone 'Asia/Kolkata')::time >= p_opens
                                 and (p_at at time zone 'Asia/Kolkata')::time < p_closes
    else (p_at at time zone 'Asia/Kolkata')::time >= p_opens
         or (p_at at time zone 'Asia/Kolkata')::time < p_closes
  end;
$$;

-------------------------------------------------------------------------------
-- JSON shapes
-------------------------------------------------------------------------------

create or replace function private.garage_json(g public.garages)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', g.id,
    'business_id', g.business_id,
    'business_name', (select coalesce(b.display_name, b.legal_name) from public.businesses b where b.id = g.business_id),
    'name', g.name,
    'description', g.description,
    'address_line1', g.address_line1,
    'address_line2', g.address_line2,
    'city', g.city,
    'district', g.district,
    'state', g.state,
    'postal_code', g.postal_code,
    'latitude', g.latitude,
    'longitude', g.longitude,
    'contact_phone', g.contact_phone,
    'services', to_jsonb(g.services),
    'vehicle_types', to_jsonb(g.vehicle_types),
    'max_active_jobs', g.max_active_jobs,
    'opens_at', to_char(g.opens_at, 'HH24:MI'),
    'closes_at', to_char(g.closes_at, 'HH24:MI'),
    'is_online', g.is_online,
    'open_now', private.garage_open_now(g.opens_at, g.closes_at),
    'auto_paused_at', g.auto_paused_at,
    'status', g.status,
    'status_reason', g.status_reason,
    'submitted_at', g.submitted_at,
    'verified_at', g.verified_at,
    'avg_rating', g.avg_rating,
    'rating_count', g.rating_count,
    'created_at', g.created_at,
    'documents', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', d.id, 'doc_type', d.doc_type, 'storage_path', d.storage_path, 'file_name', d.file_name,
                    'review_status', d.review_status, 'review_note', d.review_note, 'created_at', d.created_at)
                    order by d.created_at), '[]'::jsonb)
                    from public.garage_documents d where d.garage_id = g.id)
  );
$$;

-------------------------------------------------------------------------------
-- Business-side RPCs
-------------------------------------------------------------------------------

create or replace function public.set_business_capabilities(p_business_id uuid, p_capabilities text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caps text[];
begin
  if not private.is_business_owner(p_business_id) then
    perform private.raise_error(403, 'forbidden', 'Only the business owner changes what the business offers');
  end if;
  select coalesce(array_agg(distinct c order by c), '{}') into v_caps
    from unnest(coalesce(p_capabilities, '{}')) c where c is not null;
  if cardinality(v_caps) = 0 or not (v_caps <@ array['charging', 'garage']) then
    perform private.raise_error(422, 'invalid_capabilities', 'Pick charging, garage or both');
  end if;
  if not ('charging' = any (v_caps))
     and exists (select 1 from public.stations s where s.business_id = p_business_id and s.status <> 'deactivated') then
    perform private.raise_error(409, 'has_stations', 'Remove your charging stations before turning off charging');
  end if;
  if not ('garage' = any (v_caps))
     and exists (select 1 from public.garages g where g.business_id = p_business_id and g.status <> 'deactivated') then
    perform private.raise_error(409, 'has_garages', 'Close your garages before turning off roadside assistance');
  end if;
  update public.businesses set capabilities = v_caps where id = p_business_id;
  return v_caps;
end;
$$;

-- Validates and normalizes the garage form. Returns the cleaned values.
create or replace function private.clean_garage_input(p jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_services text[];
  v_vehicles text[];
  v_opens time;
  v_closes time;
  v_phone text := nullif(regexp_replace(coalesce(p ->> 'contact_phone', ''), '[\s-]', '', 'g'), '');
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    perform private.raise_error(422, 'invalid_input');
  end if;
  if v_phone ~ '^[6-9][0-9]{9}$' then
    v_phone := '+91' || v_phone;
  end if;
  if v_phone is null or v_phone !~ '^\+[1-9][0-9]{7,14}$' then
    perform private.raise_error(422, 'invalid_phone', 'Enter a valid contact phone number');
  end if;
  if char_length(trim(coalesce(p ->> 'name', ''))) < 2 then
    perform private.raise_error(422, 'invalid_name', 'Enter the garage name');
  end if;
  if (p ->> 'latitude') is null or (p ->> 'longitude') is null then
    perform private.raise_error(422, 'invalid_location', 'Pick the garage location on the map');
  end if;
  if coalesce(p ->> 'postal_code', '') !~ '^[1-9][0-9]{5}$' then
    perform private.raise_error(422, 'invalid_postal_code', 'Enter a 6-digit PIN code');
  end if;
  select coalesce(array_agg(distinct s), '{}') into v_services
    from jsonb_array_elements_text(coalesce(p -> 'services', '[]'::jsonb)) s;
  if cardinality(v_services) = 0
     or not (v_services <@ array['battery_issue', 'out_of_charge', 'tyre_puncture', 'mechanical_issue', 'towing', 'other']) then
    perform private.raise_error(422, 'invalid_services', 'Pick at least one service');
  end if;
  select coalesce(array_agg(distinct v), '{}') into v_vehicles
    from jsonb_array_elements_text(coalesce(p -> 'vehicle_types', '["two_wheeler","four_wheeler"]'::jsonb)) v;
  if cardinality(v_vehicles) = 0 or not (v_vehicles <@ private.assistance_vehicle_types()) then
    perform private.raise_error(422, 'invalid_vehicle_types', 'Pick at least one vehicle type');
  end if;
  begin
    v_opens := nullif(p ->> 'opens_at', '')::time;
    v_closes := nullif(p ->> 'closes_at', '')::time;
  exception when others then
    perform private.raise_error(422, 'invalid_hours', 'Use HH:MM for opening hours');
  end;
  if (v_opens is null) <> (v_closes is null) or (v_opens is not null and v_opens = v_closes) then
    perform private.raise_error(422, 'invalid_hours', 'Set both opening and closing time, or neither for 24 hours');
  end if;
  return jsonb_build_object(
    'name', trim(p ->> 'name'),
    'description', nullif(trim(coalesce(p ->> 'description', '')), ''),
    'address_line1', trim(coalesce(p ->> 'address_line1', '')),
    'address_line2', nullif(trim(coalesce(p ->> 'address_line2', '')), ''),
    'city', trim(coalesce(p ->> 'city', '')),
    'district', trim(coalesce(p ->> 'district', '')),
    'state', trim(coalesce(p ->> 'state', '')),
    'postal_code', p ->> 'postal_code',
    'latitude', (p ->> 'latitude')::numeric,
    'longitude', (p ->> 'longitude')::numeric,
    'contact_phone', v_phone,
    'services', to_jsonb(v_services),
    'vehicle_types', to_jsonb(v_vehicles),
    'max_active_jobs', least(greatest(coalesce((p ->> 'max_active_jobs')::int, 1), 1), 20),
    'opens_at', to_char(v_opens, 'HH24:MI'),
    'closes_at', to_char(v_closes, 'HH24:MI')
  );
end;
$$;

-- Creates (p_garage_id null, owner only) or edits (garage.edit) a garage.
-- Creating the first garage also turns on the garage capability.
create or replace function public.save_garage(p_business_id uuid, p_garage_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v jsonb;
  v_garage public.garages;
  v_business public.businesses;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  v := private.clean_garage_input(p_data);
  if p_garage_id is null then
    select * into v_business from public.businesses where id = p_business_id;
    if not found or not private.is_business_owner(p_business_id) then
      perform private.raise_error(403, 'forbidden', 'Only the business owner adds garages');
    end if;
    if v_business.status in ('suspended', 'deactivated') then
      perform private.raise_error(409, 'business_inactive');
    end if;
    if (select count(*) from public.garages where business_id = p_business_id and status <> 'deactivated') >= 50 then
      perform private.raise_error(422, 'garage_limit_reached');
    end if;
    insert into public.garages (business_id, name, description, address_line1, address_line2, city, district, state,
                                postal_code, latitude, longitude, contact_phone, services, vehicle_types,
                                max_active_jobs, opens_at, closes_at, created_by)
    values (p_business_id, v ->> 'name', v ->> 'description', v ->> 'address_line1', v ->> 'address_line2',
            v ->> 'city', v ->> 'district', v ->> 'state', v ->> 'postal_code', (v ->> 'latitude')::numeric,
            (v ->> 'longitude')::numeric, v ->> 'contact_phone',
            (select array_agg(x::public.assistance_breakdown_type) from jsonb_array_elements_text(v -> 'services') x),
            (select array_agg(x) from jsonb_array_elements_text(v -> 'vehicle_types') x),
            (v ->> 'max_active_jobs')::int, (v ->> 'opens_at')::time, (v ->> 'closes_at')::time, (select auth.uid()))
    returning * into v_garage;
    update public.businesses
       set capabilities = (select array_agg(distinct c order by c) from unnest(capabilities || array['garage']) c)
     where id = p_business_id and not ('garage' = any (capabilities));
  else
    perform private.require_garage_permission(p_garage_id, 'garage.edit');
    select * into v_garage from public.garages where id = p_garage_id for update;
    if v_garage.business_id <> p_business_id then
      perform private.raise_error(422, 'garage_business_mismatch');
    end if;
    if v_garage.status in ('suspended', 'deactivated') then
      perform private.raise_error(409, 'garage_inactive', 'This garage is suspended or closed');
    end if;
    update public.garages set
      name = v ->> 'name', description = v ->> 'description', address_line1 = v ->> 'address_line1',
      address_line2 = v ->> 'address_line2', city = v ->> 'city', district = v ->> 'district', state = v ->> 'state',
      postal_code = v ->> 'postal_code', latitude = (v ->> 'latitude')::numeric, longitude = (v ->> 'longitude')::numeric,
      contact_phone = v ->> 'contact_phone',
      services = (select array_agg(x::public.assistance_breakdown_type) from jsonb_array_elements_text(v -> 'services') x),
      vehicle_types = (select array_agg(x) from jsonb_array_elements_text(v -> 'vehicle_types') x),
      max_active_jobs = (v ->> 'max_active_jobs')::int, opens_at = (v ->> 'opens_at')::time,
      closes_at = (v ->> 'closes_at')::time
    where id = p_garage_id
    returning * into v_garage;
  end if;
  return private.garage_json(v_garage);
end;
$$;

create or replace function public.add_garage_document(p_garage_id uuid, p_doc_type text, p_storage_path text, p_file_name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
  v_id uuid;
begin
  perform private.require_garage_permission(p_garage_id, 'garage.edit');
  select * into v_garage from public.garages where id = p_garage_id;
  if p_storage_path is null or p_storage_path not like v_garage.business_id::text || '/' || v_garage.id::text || '/%' then
    perform private.raise_error(422, 'invalid_storage_path');
  end if;
  if p_doc_type not in ('trade_licence', 'gst_certificate', 'owner_id_proof', 'shop_photo', 'other') then
    perform private.raise_error(422, 'invalid_document_type');
  end if;
  insert into public.garage_documents (garage_id, doc_type, storage_path, file_name, uploaded_by)
  values (p_garage_id, p_doc_type, p_storage_path, left(p_file_name, 200), (select auth.uid()))
  returning id into v_id;
  return jsonb_build_object('id', v_id);
end;
$$;

-- Draft or rejected -> pending_verification. Needs an ID proof and a shop photo.
create or replace function public.submit_garage_for_verification(p_garage_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
  v_missing text[];
begin
  perform private.require_garage_permission(p_garage_id, 'garage.edit');
  select * into v_garage from public.garages where id = p_garage_id for update;
  if v_garage.status not in ('draft', 'rejected') then
    perform private.raise_error(409, 'invalid_status', 'This garage is already submitted or verified');
  end if;
  select coalesce(array_agg(t), '{}') into v_missing
    from unnest(array['owner_id_proof', 'shop_photo']) t
   where not exists (select 1 from public.garage_documents d
                      where d.garage_id = p_garage_id and d.doc_type = t and d.review_status <> 'rejected');
  if cardinality(v_missing) > 0 then
    perform private.raise_error(422, 'documents_missing', 'Upload: ' || array_to_string(v_missing, ', '));
  end if;
  update public.garages
     set status = 'pending_verification', submitted_at = now(), status_reason = null,
         status_changed_at = now(), status_changed_by = (select auth.uid())
   where id = p_garage_id
  returning * into v_garage;
  perform private.notify_platform_staff('garages.manage', 'assistance', 'garage.submitted', 'Garage waiting for verification',
    v_garage.name || ', ' || v_garage.city, jsonb_build_object('garage_id', v_garage.id),
    'garage.submitted:' || v_garage.id::text || ':' || extract(epoch from now())::bigint::text);
  return private.garage_json(v_garage);
end;
$$;

-- The business closes a garage (not while it has an open job).
create or replace function public.deactivate_garage(p_garage_id uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  select * into v_garage from public.garages where id = p_garage_id for update;
  if not found or not private.is_business_owner(v_garage.business_id) then
    perform private.raise_error(403, 'forbidden', 'Only the business owner closes a garage');
  end if;
  update public.garages
     set status = 'deactivated', is_online = false, status_reason = nullif(trim(coalesce(p_reason, '')), ''),
         status_changed_at = now(), status_changed_by = (select auth.uid())
   where id = p_garage_id
  returning * into v_garage;
  return private.garage_json(v_garage);
end;
$$;

-- Garages the caller can see in a business (owner: all; others: assigned).
create or replace function public.list_my_garages(p_business_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.garage_json(g) order by g.created_at), '[]'::jsonb)
    from public.garages g
   where g.business_id = p_business_id and private.can_view_garage(g.id);
$$;

create or replace function public.get_garage(p_garage_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  select * into v_garage from public.garages where id = p_garage_id;
  if not found or not private.can_view_garage(p_garage_id) then
    perform private.raise_error(404, 'garage_not_found');
  end if;
  return private.garage_json(v_garage);
end;
$$;

-- Owner sets which garages a member works at (replaces the list).
create or replace function public.set_member_garages(p_member_id uuid, p_garage_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member public.business_members;
begin
  select * into v_member from public.business_members where id = p_member_id;
  if not found or not private.is_business_owner(v_member.business_id) then
    perform private.raise_error(403, 'forbidden');
  end if;
  if v_member.role = 'owner' then
    perform private.raise_error(422, 'cannot_change_owner');
  end if;
  delete from public.garage_assignments where member_id = p_member_id;
  insert into public.garage_assignments (member_id, garage_id)
  select distinct p_member_id, x from unnest(coalesce(p_garage_ids, '{}')) x;
end;
$$;

-------------------------------------------------------------------------------
-- Access summary for the business app, now with capabilities and garages.
-------------------------------------------------------------------------------

create or replace function public.my_business_access()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'business_id', b.id,
    'business_name', coalesce(b.display_name, b.legal_name),
    'business_status', b.status,
    'business_status_reason', b.status_reason,
    'capabilities', to_jsonb(b.capabilities),
    'member_id', m.id,
    'role', m.role,
    'permissions', to_jsonb(m.permissions),
    'station_ids', case when m.role = 'owner'
                     then (select coalesce(jsonb_agg(s.id), '[]'::jsonb) from public.stations s where s.business_id = b.id)
                     else (select coalesce(jsonb_agg(a.station_id), '[]'::jsonb) from public.station_assignments a where a.member_id = m.id)
                   end,
    'garage_ids', case when m.role = 'owner'
                    then (select coalesce(jsonb_agg(g.id order by g.created_at), '[]'::jsonb) from public.garages g where g.business_id = b.id)
                    else (select coalesce(jsonb_agg(a.garage_id), '[]'::jsonb) from public.garage_assignments a where a.member_id = m.id)
                  end
  ) order by b.created_at), '[]'::jsonb)
  from public.business_members m
  join public.businesses b on b.id = m.business_id
  where m.user_id = (select auth.uid()) and m.status = 'active' and b.archived_at is null;
$$;

-- Team list rows now carry garage assignments too.
create or replace function private.member_json(m public.business_members)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', m.id,
    'business_id', m.business_id,
    'user_id', m.user_id,
    'role', m.role,
    'status', m.status,
    'permissions', to_jsonb(m.permissions),
    'created_at', m.created_at,
    'profiles', (select jsonb_build_object('full_name', p.full_name, 'email', p.email, 'phone', p.phone)
                   from public.profiles p where p.id = m.user_id),
    'station_assignments', (select coalesce(jsonb_agg(jsonb_build_object('station_id', a.station_id)), '[]'::jsonb)
                              from public.station_assignments a where a.member_id = m.id),
    'garage_assignments', (select coalesce(jsonb_agg(jsonb_build_object('garage_id', a.garage_id)), '[]'::jsonb)
                             from public.garage_assignments a where a.member_id = m.id)
  );
$$;

-------------------------------------------------------------------------------
-- Storage: garage verification documents
-------------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('garage-documents', 'garage-documents', false, 10485760, array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create policy "garage documents read" on storage.objects for select to authenticated using (
  bucket_id = 'garage-documents' and (
    private.has_garage_permission(private.try_uuid((storage.foldername(objects.name))[2]), 'garage.edit')
    or private.has_platform_permission('garages.manage')));

create policy "garage documents upload" on storage.objects for insert to authenticated with check (
  bucket_id = 'garage-documents'
  and private.has_garage_permission(private.try_uuid((storage.foldername(objects.name))[2]), 'garage.edit')
  and exists (select 1 from public.garages g where g.id = private.try_uuid((storage.foldername(objects.name))[2])
               and g.business_id = private.try_uuid((storage.foldername(objects.name))[1])));

-------------------------------------------------------------------------------
-- Platform permissions for garages and roadside requests
-------------------------------------------------------------------------------

insert into public.platform_permissions (code, description) values
  ('garages.manage', 'Verify, reject, suspend and reactivate roadside-assistance garages'),
  ('assistance.read_all', 'Read all roadside-assistance requests'),
  ('assistance.override', 'Cancel roadside-assistance requests on behalf of the platform')
on conflict (code) do nothing;

insert into public.platform_role_permissions (role, permission) values
  ('admin', 'garages.manage'),
  ('admin', 'assistance.read_all'),
  ('admin', 'assistance.override'),
  ('compliance_reviewer', 'garages.manage')
on conflict do nothing;

-------------------------------------------------------------------------------
-- RLS and privileges
-------------------------------------------------------------------------------

alter table public.garages enable row level security;
alter table public.garage_assignments enable row level security;
alter table public.garage_documents enable row level security;

revoke all on public.garages, public.garage_assignments, public.garage_documents from anon, authenticated;
grant select on public.garages, public.garage_assignments, public.garage_documents to authenticated;
grant all on public.garages, public.garage_assignments, public.garage_documents to service_role;

create policy garages_select on public.garages for select to authenticated using (
  private.can_view_garage(id) or private.has_platform_permission('garages.manage'));
create policy garage_assignments_select on public.garage_assignments for select to authenticated using (
  private.can_view_garage(garage_id) or private.has_platform_permission('garages.manage'));
create policy garage_documents_select on public.garage_documents for select to authenticated using (
  private.has_garage_permission(garage_id, 'garage.edit') or private.has_platform_permission('garages.manage'));

revoke execute on function
  private.guard_business_capabilities(),
  private.validate_garage_assignment(),
  private.garage_json(public.garages),
  private.clean_garage_input(jsonb),
  private.assistance_vehicle_types(),
  private.garage_open_now(time, time, timestamptz)
from public, anon, authenticated;

-- Called by RLS policies in the caller's context.
revoke execute on function
  private.has_garage_permission(uuid, text),
  private.can_view_garage(uuid),
  private.require_garage_permission(uuid, text)
from public, anon;
grant execute on function
  private.has_garage_permission(uuid, text),
  private.can_view_garage(uuid),
  private.require_garage_permission(uuid, text)
to authenticated, service_role;

revoke execute on function
  public.set_business_capabilities(uuid, text[]),
  public.save_garage(uuid, uuid, jsonb),
  public.add_garage_document(uuid, text, text, text),
  public.submit_garage_for_verification(uuid),
  public.deactivate_garage(uuid, text),
  public.list_my_garages(uuid),
  public.get_garage(uuid),
  public.set_member_garages(uuid, uuid[])
from public, anon;
grant execute on function
  public.set_business_capabilities(uuid, text[]),
  public.save_garage(uuid, uuid, jsonb),
  public.add_garage_document(uuid, text, text, text),
  public.submit_garage_for_verification(uuid),
  public.deactivate_garage(uuid, text),
  public.list_my_garages(uuid),
  public.get_garage(uuid),
  public.set_member_garages(uuid, uuid[])
to authenticated;
