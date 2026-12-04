-- Restaurants and food pre-orders, part 2 (phase 1: restaurant side).
--
--   * businesses.capabilities gains 'restaurant'. A restaurant is a branch of
--     a business, like a garage. The business owner is the restaurant owner.
--   * Restaurant staff (role restaurant_staff) handle orders and mark items
--     out of stock at their assigned restaurants. Nothing else.
--   * A restaurant can be saved with partial details. It stays hidden from
--     customers (status incomplete) until its profile score reaches 100%,
--     then moves to pending_verification by itself. ChargeKaro admin verifies
--     it and only then is it live.
--   * Payout details (bank account + IFSC, or UPI) are part of the profile and
--     live in their own table that only the owner reads in full. Admin sees
--     them masked.
--   * A flat customer discount per restaurant is negotiated by ChargeKaro and
--     set only by admin. It applies to the food subtotal; GST is charged on
--     the discounted amount; the platform fee is never discounted; the
--     restaurant is paid the discounted food amount plus GST.
--   * food_orders / food_order_items hold orders tied to a charging booking.
--     Customers place them in phase 2; this file adds the tables and the
--     restaurant/admin side (inbox, status actions, admin lists).
--
-- Safe to re-run.

-------------------------------------------------------------------------------
-- Business capabilities and member permissions
-------------------------------------------------------------------------------

alter table public.businesses drop constraint if exists businesses_capabilities_valid;
alter table public.businesses
  add constraint businesses_capabilities_valid
    check (cardinality(capabilities) between 1 and 3
           and capabilities <@ array['charging', 'garage', 'restaurant']);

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
    'garage.edit', 'assist.respond', 'assist.manage',
    'restaurant.edit', 'food.orders', 'menu.stock'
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
    when 'restaurant_staff' then array['food.orders', 'menu.stock']
    else private.staff_permission_ceiling()
  end;
$$;

-- The only permissions restaurant staff can ever hold.
alter table public.business_members drop constraint if exists business_members_restaurant_staff_limits;
alter table public.business_members
  add constraint business_members_restaurant_staff_limits
    check (role::text <> 'restaurant_staff' or permissions <@ array['food.orders', 'menu.stock']);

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
  if cardinality(v_caps) = 0 or not (v_caps <@ array['charging', 'garage', 'restaurant']) then
    perform private.raise_error(422, 'invalid_capabilities', 'Pick charging, garage, restaurant or a mix');
  end if;
  if not ('charging' = any (v_caps))
     and exists (select 1 from public.stations s where s.business_id = p_business_id and s.status <> 'deactivated') then
    perform private.raise_error(409, 'has_stations', 'Remove your charging stations before turning off charging');
  end if;
  if not ('garage' = any (v_caps))
     and exists (select 1 from public.garages g where g.business_id = p_business_id and g.status <> 'deactivated') then
    perform private.raise_error(409, 'has_garages', 'Close your garages before turning off roadside assistance');
  end if;
  if not ('restaurant' = any (v_caps))
     and exists (select 1 from public.restaurants r where r.business_id = p_business_id and r.status <> 'deactivated') then
    perform private.raise_error(409, 'has_restaurants', 'Close your restaurants before turning off food orders');
  end if;
  update public.businesses set capabilities = v_caps where id = p_business_id;
  return v_caps;
end;
$$;

-------------------------------------------------------------------------------
-- Types
-------------------------------------------------------------------------------

do $$ begin
  create type public.restaurant_status as enum (
    'incomplete',            -- profile below 100%; hidden from customers
    'pending_verification',  -- profile 100%; waiting for ChargeKaro admin
    'verified',              -- live for customers
    'rejected',              -- admin asked for changes; resubmits at 100% after an edit
    'suspended',             -- admin suspended it
    'deactivated'            -- closed by the business
  );
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.food_order_status as enum (
    'placed',          -- paid, waiting for the restaurant to accept
    'accepted',
    'preparing',
    'ready',
    'picked_up',
    'rejected',        -- restaurant said no: full refund
    'auto_cancelled',  -- not accepted in time: full refund
    'no_show'          -- customer never collected: no refund
  );
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.food_item_type as enum ('veg', 'egg', 'non_veg');
exception when duplicate_object then null; end $$;

-------------------------------------------------------------------------------
-- Restaurants
-------------------------------------------------------------------------------

create table if not exists public.restaurants (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete restrict,
  -- Profile. Everything except the name may be empty while the profile is
  -- incomplete; the score says what is still missing.
  name text not null check (char_length(trim(name)) between 2 and 120),
  cuisine text check (cuisine is null or char_length(cuisine) <= 120),
  description text check (description is null or char_length(description) <= 1000),
  contact_phone text check (contact_phone is null or contact_phone ~ '^\+[1-9][0-9]{7,14}$'),
  address_line1 text check (address_line1 is null or char_length(address_line1) <= 200),
  address_line2 text check (address_line2 is null or char_length(address_line2) <= 200),
  city text check (city is null or char_length(city) <= 80),
  district text check (district is null or char_length(district) <= 80),
  state text check (state is null or char_length(state) <= 80),
  postal_code text check (postal_code is null or postal_code ~ '^[1-9][0-9]{5}$'),
  latitude numeric(9, 6) check (latitude is null or latitude between -90 and 90),
  longitude numeric(9, 6) check (longitude is null or longitude between -180 and 180),
  fssai_number text check (fssai_number is null or fssai_number ~ '^[0-9]{14}$'),
  gst_percent numeric(4, 2) not null default 5 check (gst_percent in (0, 5, 12, 18)),
  accepting_orders boolean not null default true,
  -- Verification
  status public.restaurant_status not null default 'incomplete',
  status_reason text check (status_reason is null or char_length(status_reason) <= 500),
  submitted_at timestamptz,
  verified_at timestamptz,
  verified_by uuid references public.profiles (id),
  status_changed_at timestamptz,
  status_changed_by uuid references public.profiles (id),
  -- Customer discount: set only by ChargeKaro admin.
  customer_discount_percent numeric(5, 2) not null default 0
    check (customer_discount_percent >= 0 and customer_discount_percent <= 50),
  discount_note text check (discount_note is null or char_length(discount_note) <= 300),
  discount_valid_until date,
  discount_updated_by uuid references public.profiles (id),
  discount_updated_at timestamptz,
  avg_rating numeric(3, 2),
  rating_count int not null default 0,
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint restaurants_pin_pair check ((latitude is null) = (longitude is null))
);

create index if not exists restaurants_business_idx on public.restaurants (business_id);
create index if not exists restaurants_status_idx on public.restaurants (status);
create index if not exists restaurants_geo_idx on public.restaurants (latitude, longitude) where status = 'verified';

drop trigger if exists restaurants_updated_at on public.restaurants;
create trigger restaurants_updated_at before update on public.restaurants
  for each row execute function private.set_updated_at();
drop trigger if exists restaurants_audit on public.restaurants;
create trigger restaurants_audit after insert or update or delete on public.restaurants
  for each row execute function private.audit_row_change();

-- Only ChargeKaro admin changes verification fields and the discount; only
-- through the RPCs below, never a direct client write.
create or replace function private.guard_restaurant_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if private.is_client_write() then
    perform private.raise_error(403, 'protected_field', 'Use the restaurant RPCs');
  end if;
  return new;
end;
$$;

drop trigger if exists restaurants_guard on public.restaurants;
create trigger restaurants_guard before insert or update on public.restaurants
  for each row execute function private.guard_restaurant_fields();

-- Opening hours per weekday (0 = Sunday, India time). No row = closed that
-- day. Overnight hours (closes before opens) wrap midnight.
create table if not exists public.restaurant_hours (
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  weekday smallint not null check (weekday between 0 and 6),
  opens_at time not null,
  closes_at time not null,
  primary key (restaurant_id, weekday),
  constraint restaurant_hours_order check (opens_at <> closes_at)
);

create table if not exists public.restaurant_assignments (
  member_id uuid not null references public.business_members (id) on delete cascade,
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (member_id, restaurant_id)
);

create index if not exists restaurant_assignments_restaurant_idx on public.restaurant_assignments (restaurant_id);

create or replace function private.validate_restaurant_assignment()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.business_members m join public.restaurants r on r.business_id = m.business_id
     where m.id = new.member_id and r.id = new.restaurant_id) then
    perform private.raise_error(422, 'assignment_business_mismatch', 'Member and restaurant belong to different businesses');
  end if;
  return new;
end;
$$;

drop trigger if exists restaurant_assignments_validate on public.restaurant_assignments;
create trigger restaurant_assignments_validate before insert or update on public.restaurant_assignments
  for each row execute function private.validate_restaurant_assignment();
drop trigger if exists restaurant_assignments_audit on public.restaurant_assignments;
create trigger restaurant_assignments_audit after insert or delete on public.restaurant_assignments
  for each row execute function private.audit_row_change();

-- Files: fssai_certificate and kitchen_photo go to the private
-- restaurant-documents bucket; shop_photo goes to the public restaurant-media
-- bucket (customers see it). Paths are <business_id>/<restaurant_id>/...
create table if not exists public.restaurant_documents (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  doc_type text not null check (doc_type in ('fssai_certificate', 'shop_photo', 'kitchen_photo', 'other')),
  storage_bucket text not null check (storage_bucket in ('restaurant-documents', 'restaurant-media')),
  storage_path text not null unique,
  file_name text check (file_name is null or char_length(file_name) <= 200),
  review_status text not null default 'pending' check (review_status in ('pending', 'approved', 'rejected')),
  review_note text check (review_note is null or char_length(review_note) <= 500),
  reviewed_by uuid references public.profiles (id),
  reviewed_at timestamptz,
  uploaded_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);

create index if not exists restaurant_documents_restaurant_idx on public.restaurant_documents (restaurant_id, created_at);

-- Payout details. No client can select this table; owners read it in full
-- through get_restaurant_payout, admin sees it masked.
create table if not exists public.restaurant_payout_accounts (
  restaurant_id uuid primary key references public.restaurants (id) on delete cascade,
  method text not null check (method in ('bank', 'upi')),
  account_holder text not null check (char_length(trim(account_holder)) between 2 and 120),
  account_number text check (account_number is null or account_number ~ '^[0-9]{9,18}$'),
  ifsc text check (ifsc is null or ifsc ~ '^[A-Z]{4}0[A-Z0-9]{6}$'),
  upi_id text check (upi_id is null or upi_id ~ '^[a-zA-Z0-9._-]{2,64}@[a-zA-Z]{2,64}$'),
  updated_by uuid references public.profiles (id),
  updated_at timestamptz not null default now(),
  constraint restaurant_payout_shape check (
    (method = 'bank' and account_number is not null and ifsc is not null and upi_id is null)
    or (method = 'upi' and upi_id is not null and account_number is null and ifsc is null))
);

-------------------------------------------------------------------------------
-- Menu
-------------------------------------------------------------------------------

create table if not exists public.menu_categories (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  name text not null check (char_length(trim(name)) between 1 and 60),
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  unique (restaurant_id, name)
);

create table if not exists public.menu_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  category_id uuid references public.menu_categories (id) on delete set null,
  name text not null check (char_length(trim(name)) between 2 and 120),
  description text check (description is null or char_length(description) <= 300),
  -- Price before GST, in paise.
  price_paise int not null check (price_paise between 100 and 10000000),
  item_type public.food_item_type not null default 'veg',
  prep_minutes int not null default 15 check (prep_minutes between 1 and 180),
  photo_path text,
  is_available boolean not null default true,
  sort_order int not null default 0,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists menu_items_restaurant_idx on public.menu_items (restaurant_id) where archived_at is null;

drop trigger if exists menu_items_updated_at on public.menu_items;
create trigger menu_items_updated_at before update on public.menu_items
  for each row execute function private.set_updated_at();

-------------------------------------------------------------------------------
-- Food orders (placed by customers in phase 2)
-------------------------------------------------------------------------------

create sequence if not exists public.food_order_no_seq start 1001;

create table if not exists public.food_orders (
  id uuid primary key default gen_random_uuid(),
  order_no text not null unique default ('FD-' || nextval('public.food_order_no_seq')::text),
  restaurant_id uuid not null references public.restaurants (id) on delete restrict,
  booking_id uuid references public.bookings (id) on delete set null,
  customer_id uuid not null references public.profiles (id) on delete restrict,
  status public.food_order_status not null default 'placed',
  note text check (note is null or char_length(note) <= 300),
  -- Food is ready by the charging slot start.
  ready_by timestamptz not null,
  -- The restaurant must accept by this time or the order is auto-cancelled.
  accept_by timestamptz not null,
  pickup_code text not null default lpad((floor(random() * 10000))::int::text, 4, '0') check (pickup_code ~ '^[0-9]{4}$'),
  -- Money, all in paise. total = food_subtotal - discount + gst + platform_fee.
  food_subtotal_paise int not null check (food_subtotal_paise >= 0),
  discount_percent numeric(5, 2) not null default 0,
  discount_paise int not null default 0 check (discount_paise >= 0),
  gst_percent numeric(4, 2) not null default 5,
  gst_paise int not null default 0 check (gst_paise >= 0),
  platform_fee_paise int not null default 1499 check (platform_fee_paise >= 0),
  restaurant_payout_paise int not null check (restaurant_payout_paise >= 0),
  total_paise int not null check (total_paise >= 0),
  refund_status text not null default 'none' check (refund_status in ('none', 'pending', 'processed', 'failed')),
  paid_out_at timestamptz,
  accepted_at timestamptz,
  preparing_at timestamptz,
  ready_at timestamptz,
  picked_up_at timestamptz,
  closed_at timestamptz,
  close_reason text check (close_reason is null or char_length(close_reason) <= 300),
  handled_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint food_orders_money check (
    total_paise = food_subtotal_paise - discount_paise + gst_paise + platform_fee_paise
    and restaurant_payout_paise = food_subtotal_paise - discount_paise + gst_paise)
);

create index if not exists food_orders_restaurant_idx on public.food_orders (restaurant_id, created_at desc);
create index if not exists food_orders_customer_idx on public.food_orders (customer_id, created_at desc);
create index if not exists food_orders_booking_idx on public.food_orders (booking_id);
create index if not exists food_orders_open_idx on public.food_orders (accept_by) where status = 'placed';

drop trigger if exists food_orders_updated_at on public.food_orders;
create trigger food_orders_updated_at before update on public.food_orders
  for each row execute function private.set_updated_at();

create table if not exists public.food_order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.food_orders (id) on delete cascade,
  menu_item_id uuid references public.menu_items (id) on delete set null,
  name text not null,
  item_type public.food_item_type not null,
  price_paise int not null check (price_paise >= 0),
  quantity int not null check (quantity between 1 and 50),
  prep_minutes int not null default 15
);

create index if not exists food_order_items_order_idx on public.food_order_items (order_id);

create table if not exists public.food_order_events (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.food_orders (id) on delete cascade,
  from_status public.food_order_status,
  to_status public.food_order_status not null,
  actor_id uuid references public.profiles (id),
  note text,
  created_at timestamptz not null default now()
);

create index if not exists food_order_events_order_idx on public.food_order_events (order_id, created_at);

-------------------------------------------------------------------------------
-- Authorization helpers
-------------------------------------------------------------------------------

-- Owner: everything on every restaurant of the business.
-- Others: only listed permissions, only on assigned restaurants.
create or replace function private.has_restaurant_permission(p_restaurant uuid, p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurants r
      join public.business_members m on m.business_id = r.business_id
     where r.id = p_restaurant
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and (m.role = 'owner'
            or (p_permission = any (m.permissions)
                and exists (select 1 from public.restaurant_assignments a where a.member_id = m.id and a.restaurant_id = r.id)))
  );
$$;

create or replace function private.can_view_restaurant(p_restaurant uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurants r
      join public.business_members m on m.business_id = r.business_id
     where r.id = p_restaurant
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and (m.role = 'owner'
            or exists (select 1 from public.restaurant_assignments a where a.member_id = m.id and a.restaurant_id = r.id))
  );
$$;

create or replace function private.require_restaurant_permission(p_restaurant uuid, p_permission text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if not exists (select 1 from public.restaurants where id = p_restaurant) then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  if not private.has_restaurant_permission(p_restaurant, p_permission) then
    perform private.raise_error(403, 'forbidden', format('Missing restaurant permission %s', p_permission));
  end if;
end;
$$;

-- The discount that applies right now (0 after its end date).
create or replace function private.restaurant_discount_now(r public.restaurants)
returns numeric
language sql
stable
set search_path = ''
as $$
  select case
    when r.discount_valid_until is not null and r.discount_valid_until < (now() at time zone 'Asia/Kolkata')::date then 0
    else r.customer_discount_percent
  end;
$$;

-------------------------------------------------------------------------------
-- Profile score
-------------------------------------------------------------------------------

-- Weighted checklist. Weights add up to 100.
create or replace function private.restaurant_completion(r public.restaurants)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with items(key, label, weight, done, sort) as (
    values
      ('basic', 'Name, cuisine and phone', 10,
        char_length(trim(coalesce(r.cuisine, ''))) > 0 and r.contact_phone is not null, 1),
      ('address', 'Address with State, District, City and PIN', 10,
        char_length(trim(coalesce(r.address_line1, ''))) > 0 and char_length(trim(coalesce(r.city, ''))) > 0
        and char_length(trim(coalesce(r.district, ''))) > 0 and char_length(trim(coalesce(r.state, ''))) > 0
        and r.postal_code is not null, 2),
      ('map_pin', 'Location pin on the map', 10, r.latitude is not null, 3),
      ('hours', 'Opening hours', 10, exists (select 1 from public.restaurant_hours h where h.restaurant_id = r.id), 4),
      ('fssai_number', 'FSSAI licence number', 10, r.fssai_number is not null, 5),
      ('fssai_certificate', 'FSSAI certificate', 15, exists (
        select 1 from public.restaurant_documents d
         where d.restaurant_id = r.id and d.doc_type = 'fssai_certificate' and d.review_status <> 'rejected'), 6),
      ('shop_photo', 'Shop front photo', 5, exists (
        select 1 from public.restaurant_documents d
         where d.restaurant_id = r.id and d.doc_type = 'shop_photo' and d.review_status <> 'rejected'), 7),
      ('kitchen_photo', 'Kitchen photo', 5, exists (
        select 1 from public.restaurant_documents d
         where d.restaurant_id = r.id and d.doc_type = 'kitchen_photo' and d.review_status <> 'rejected'), 8),
      ('menu', 'At least 3 menu items', 10,
        (select count(*) from public.menu_items i where i.restaurant_id = r.id and i.archived_at is null) >= 3, 9),
      ('payout', 'Payout details (bank account or UPI)', 15,
        exists (select 1 from public.restaurant_payout_accounts p where p.restaurant_id = r.id), 10)
  )
  select jsonb_build_object(
    'score', coalesce(sum(weight) filter (where done), 0),
    'missing', coalesce(jsonb_agg(key order by sort) filter (where not done), '[]'::jsonb),
    'items', jsonb_agg(jsonb_build_object('key', key, 'label', label, 'weight', weight, 'done', done) order by sort))
  from items;
$$;

create or replace function public.restaurant_profile_completion(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found or not (private.can_view_restaurant(p_restaurant_id) or private.has_platform_permission('restaurants.manage')) then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  return private.restaurant_completion(v_r);
end;
$$;

-- incomplete <-> pending_verification follows the score. A rejected
-- restaurant goes back to pending once the owner has edited it and the
-- score is 100. Verified, suspended and closed restaurants are left alone.
create or replace function private.refresh_restaurant_status(p_restaurant uuid)
returns public.restaurants
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_score int;
  v_to public.restaurant_status;
begin
  select * into v_r from public.restaurants where id = p_restaurant for update;
  if v_r.status not in ('incomplete', 'pending_verification', 'rejected') then
    return v_r;
  end if;
  v_score := (private.restaurant_completion(v_r) ->> 'score')::int;
  v_to := case when v_score >= 100 then 'pending_verification' else 'incomplete' end;
  if v_to = v_r.status then
    return v_r;
  end if;
  update public.restaurants
     set status = v_to,
         submitted_at = case when v_to = 'pending_verification' then now() else submitted_at end,
         status_reason = case when v_to = 'pending_verification' then null else status_reason end,
         status_changed_at = now(), status_changed_by = (select auth.uid())
   where id = p_restaurant
  returning * into v_r;
  if v_to = 'pending_verification' then
    perform private.notify_platform_staff('restaurants.manage', 'food', 'restaurant.submitted',
      'Restaurant waiting for verification', v_r.name || coalesce(', ' || v_r.city, ''),
      jsonb_build_object('restaurant_id', v_r.id, 'route', '/restaurants/' || v_r.id::text),
      'restaurant.submitted:' || v_r.id::text || ':' || extract(epoch from now())::bigint::text);
  end if;
  return v_r;
end;
$$;

-------------------------------------------------------------------------------
-- JSON shapes
-------------------------------------------------------------------------------

create or replace function private.restaurant_payout_masked(p_restaurant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when p.restaurant_id is null then null else jsonb_build_object(
    'method', p.method,
    'account_holder', p.account_holder,
    'account_last4', case when p.method = 'bank' then right(p.account_number, 4) end,
    'ifsc', p.ifsc,
    'upi_masked', case when p.method = 'upi'
                    then left(p.upi_id, 2) || '***@' || split_part(p.upi_id, '@', 2) end,
    'updated_at', p.updated_at)
  end
  from (select 1) one
  left join public.restaurant_payout_accounts p on p.restaurant_id = p_restaurant;
$$;

create or replace function private.menu_json(p_restaurant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'sort_order', c.sort_order)
                                             order by c.sort_order, c.name), '[]'::jsonb)
                     from public.menu_categories c where c.restaurant_id = p_restaurant),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', i.id, 'category_id', i.category_id, 'name', i.name, 'description', i.description,
                'price_paise', i.price_paise, 'item_type', i.item_type, 'prep_minutes', i.prep_minutes,
                'photo_path', i.photo_path, 'is_available', i.is_available, 'sort_order', i.sort_order)
                order by i.sort_order, i.name), '[]'::jsonb)
                from public.menu_items i where i.restaurant_id = p_restaurant and i.archived_at is null));
$$;

create or replace function private.restaurant_json(r public.restaurants)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id,
    'business_id', r.business_id,
    'business_name', (select coalesce(b.display_name, b.legal_name) from public.businesses b where b.id = r.business_id),
    'name', r.name,
    'cuisine', r.cuisine,
    'description', r.description,
    'contact_phone', r.contact_phone,
    'address_line1', r.address_line1,
    'address_line2', r.address_line2,
    'city', r.city,
    'district', r.district,
    'state', r.state,
    'postal_code', r.postal_code,
    'latitude', r.latitude,
    'longitude', r.longitude,
    'fssai_number', r.fssai_number,
    'gst_percent', r.gst_percent,
    'accepting_orders', r.accepting_orders,
    'status', r.status,
    'status_reason', r.status_reason,
    'submitted_at', r.submitted_at,
    'verified_at', r.verified_at,
    'customer_discount_percent', r.customer_discount_percent,
    'discount_note', r.discount_note,
    'discount_valid_until', r.discount_valid_until,
    'discount_now_percent', private.restaurant_discount_now(r),
    'avg_rating', r.avg_rating,
    'rating_count', r.rating_count,
    'created_at', r.created_at,
    'completion', private.restaurant_completion(r),
    'hours', (select coalesce(jsonb_agg(jsonb_build_object(
                'weekday', h.weekday, 'opens_at', to_char(h.opens_at, 'HH24:MI'), 'closes_at', to_char(h.closes_at, 'HH24:MI'))
                order by h.weekday), '[]'::jsonb)
                from public.restaurant_hours h where h.restaurant_id = r.id),
    'documents', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', d.id, 'doc_type', d.doc_type, 'storage_bucket', d.storage_bucket, 'storage_path', d.storage_path,
                    'file_name', d.file_name, 'review_status', d.review_status, 'review_note', d.review_note,
                    'created_at', d.created_at) order by d.created_at), '[]'::jsonb)
                    from public.restaurant_documents d where d.restaurant_id = r.id),
    'payout', private.restaurant_payout_masked(r.id)
  );
$$;

create or replace function private.food_order_json(o public.food_orders)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', o.id,
    'order_no', o.order_no,
    'restaurant_id', o.restaurant_id,
    'restaurant_name', (select r.name from public.restaurants r where r.id = o.restaurant_id),
    'booking_id', o.booking_id,
    -- Restaurants see only the customer's first name.
    'customer_first_name', (select split_part(coalesce(nullif(trim(p.full_name), ''), 'Customer'), ' ', 1)
                              from public.profiles p where p.id = o.customer_id),
    'status', o.status,
    'note', o.note,
    'ready_by', o.ready_by,
    'accept_by', o.accept_by,
    'food_subtotal_paise', o.food_subtotal_paise,
    'discount_percent', o.discount_percent,
    'discount_paise', o.discount_paise,
    'gst_percent', o.gst_percent,
    'gst_paise', o.gst_paise,
    'platform_fee_paise', o.platform_fee_paise,
    'restaurant_payout_paise', o.restaurant_payout_paise,
    'total_paise', o.total_paise,
    'refund_status', o.refund_status,
    'accepted_at', o.accepted_at,
    'preparing_at', o.preparing_at,
    'ready_at', o.ready_at,
    'picked_up_at', o.picked_up_at,
    'closed_at', o.closed_at,
    'close_reason', o.close_reason,
    'created_at', o.created_at,
    'max_prep_minutes', (select coalesce(max(i.prep_minutes), 0) from public.food_order_items i where i.order_id = o.id),
    'start_cooking_at', o.ready_by - make_interval(mins => (select coalesce(max(i.prep_minutes), 0)
                                                               from public.food_order_items i where i.order_id = o.id)),
    'booking', (select jsonb_build_object(
                  'station_name', s.name, 'slot_start', lower(b.period), 'slot_end', upper(b.period), 'status', b.status)
                  from public.bookings b join public.stations s on s.id = b.station_id where b.id = o.booking_id),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'name', i.name, 'item_type', i.item_type, 'price_paise', i.price_paise, 'quantity', i.quantity,
                'prep_minutes', i.prep_minutes) order by i.name), '[]'::jsonb)
                from public.food_order_items i where i.order_id = o.id)
  );
$$;

-------------------------------------------------------------------------------
-- Business-side RPCs: profile
-------------------------------------------------------------------------------

-- Creates (p_restaurant_id null, owner only) or edits (restaurant.edit) a
-- restaurant. Any field may be left empty; only the name is required.
-- Creating the first restaurant also turns on the restaurant capability.
create or replace function public.save_restaurant(p_business_id uuid, p_restaurant_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_business public.businesses;
  v_phone text := nullif(regexp_replace(coalesce(p_data ->> 'contact_phone', ''), '[\s-]', '', 'g'), '');
  v_fssai text := nullif(regexp_replace(coalesce(p_data ->> 'fssai_number', ''), '\s', '', 'g'), '');
  v_pin text := nullif(trim(coalesce(p_data ->> 'postal_code', '')), '');
  v_lat numeric;
  v_lng numeric;
  v_gst numeric := coalesce(nullif(p_data ->> 'gst_percent', '')::numeric, 5);
  t text;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' then
    perform private.raise_error(422, 'invalid_input');
  end if;
  if char_length(trim(coalesce(p_data ->> 'name', ''))) < 2 then
    perform private.raise_error(422, 'invalid_name', 'Enter the restaurant name');
  end if;
  if v_phone ~ '^[6-9][0-9]{9}$' then
    v_phone := '+91' || v_phone;
  end if;
  if v_phone is not null and v_phone !~ '^\+[1-9][0-9]{7,14}$' then
    perform private.raise_error(422, 'invalid_phone', 'Enter a valid phone number');
  end if;
  if v_fssai is not null and v_fssai !~ '^[0-9]{14}$' then
    perform private.raise_error(422, 'invalid_fssai', 'FSSAI licence number has 14 digits');
  end if;
  if v_pin is not null and v_pin !~ '^[1-9][0-9]{5}$' then
    perform private.raise_error(422, 'invalid_postal_code', 'Enter a 6-digit PIN code');
  end if;
  if v_gst not in (0, 5, 12, 18) then
    perform private.raise_error(422, 'invalid_gst', 'GST must be 0, 5, 12 or 18%');
  end if;
  begin
    v_lat := nullif(p_data ->> 'latitude', '')::numeric;
    v_lng := nullif(p_data ->> 'longitude', '')::numeric;
  exception when others then
    perform private.raise_error(422, 'invalid_location', 'Pick the location on the map');
  end;
  if (v_lat is null) <> (v_lng is null) then
    perform private.raise_error(422, 'invalid_location', 'Pick the location on the map');
  end if;
  foreach t in array array['cuisine', 'address_line1', 'address_line2', 'city', 'district', 'state'] loop
    if char_length(coalesce(p_data ->> t, '')) > 200 then
      perform private.raise_error(422, 'invalid_input', t || ' is too long');
    end if;
  end loop;

  if p_restaurant_id is null then
    select * into v_business from public.businesses where id = p_business_id;
    if not found or not private.is_business_owner(p_business_id) then
      perform private.raise_error(403, 'forbidden', 'Only the business owner adds restaurants');
    end if;
    if v_business.status in ('suspended', 'deactivated') then
      perform private.raise_error(409, 'business_inactive');
    end if;
    if (select count(*) from public.restaurants where business_id = p_business_id and status <> 'deactivated') >= 50 then
      perform private.raise_error(422, 'restaurant_limit_reached');
    end if;
    insert into public.restaurants (business_id, name, cuisine, description, contact_phone, address_line1, address_line2,
                                    city, district, state, postal_code, latitude, longitude, fssai_number, gst_percent,
                                    created_by)
    values (p_business_id, trim(p_data ->> 'name'), nullif(trim(coalesce(p_data ->> 'cuisine', '')), ''),
            nullif(trim(coalesce(p_data ->> 'description', '')), ''), v_phone,
            nullif(trim(coalesce(p_data ->> 'address_line1', '')), ''), nullif(trim(coalesce(p_data ->> 'address_line2', '')), ''),
            nullif(trim(coalesce(p_data ->> 'city', '')), ''), nullif(trim(coalesce(p_data ->> 'district', '')), ''),
            nullif(trim(coalesce(p_data ->> 'state', '')), ''), v_pin, v_lat, v_lng, v_fssai, v_gst, (select auth.uid()))
    returning * into v_r;
    update public.businesses
       set capabilities = (select array_agg(distinct c order by c) from unnest(capabilities || array['restaurant']) c)
     where id = p_business_id and not ('restaurant' = any (capabilities));
  else
    perform private.require_restaurant_permission(p_restaurant_id, 'restaurant.edit');
    select * into v_r from public.restaurants where id = p_restaurant_id for update;
    if v_r.business_id <> p_business_id then
      perform private.raise_error(422, 'restaurant_business_mismatch');
    end if;
    if v_r.status in ('suspended', 'deactivated') then
      perform private.raise_error(409, 'restaurant_inactive', 'This restaurant is suspended or closed');
    end if;
    update public.restaurants set
      name = trim(p_data ->> 'name'),
      cuisine = nullif(trim(coalesce(p_data ->> 'cuisine', '')), ''),
      description = nullif(trim(coalesce(p_data ->> 'description', '')), ''),
      contact_phone = v_phone,
      address_line1 = nullif(trim(coalesce(p_data ->> 'address_line1', '')), ''),
      address_line2 = nullif(trim(coalesce(p_data ->> 'address_line2', '')), ''),
      city = nullif(trim(coalesce(p_data ->> 'city', '')), ''),
      district = nullif(trim(coalesce(p_data ->> 'district', '')), ''),
      state = nullif(trim(coalesce(p_data ->> 'state', '')), ''),
      postal_code = v_pin, latitude = v_lat, longitude = v_lng, fssai_number = v_fssai, gst_percent = v_gst
    where id = p_restaurant_id
    returning * into v_r;
  end if;
  v_r := private.refresh_restaurant_status(v_r.id);
  return private.restaurant_json(v_r);
end;
$$;

-- Replaces the weekly hours. p_hours: [{weekday 0-6, opens_at 'HH:MM', closes_at 'HH:MM'}].
create or replace function public.set_restaurant_hours(p_restaurant_id uuid, p_hours jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  h jsonb;
  v_r public.restaurants;
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'restaurant.edit');
  if p_hours is null or jsonb_typeof(p_hours) <> 'array' then
    perform private.raise_error(422, 'invalid_hours');
  end if;
  delete from public.restaurant_hours where restaurant_id = p_restaurant_id;
  for h in select * from jsonb_array_elements(p_hours) loop
    begin
      insert into public.restaurant_hours (restaurant_id, weekday, opens_at, closes_at)
      values (p_restaurant_id, (h ->> 'weekday')::smallint, (h ->> 'opens_at')::time, (h ->> 'closes_at')::time);
    exception
      when unique_violation then
        perform private.raise_error(422, 'invalid_hours', 'Each day can appear once');
      when others then
        perform private.raise_error(422, 'invalid_hours', 'Use HH:MM and a different opening and closing time');
    end;
  end loop;
  v_r := private.refresh_restaurant_status(p_restaurant_id);
  return private.restaurant_json(v_r);
end;
$$;

create or replace function public.add_restaurant_document(p_restaurant_id uuid, p_doc_type text, p_storage_path text, p_file_name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_bucket text;
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'restaurant.edit');
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if p_doc_type not in ('fssai_certificate', 'shop_photo', 'kitchen_photo', 'other') then
    perform private.raise_error(422, 'invalid_document_type');
  end if;
  if p_storage_path is null or p_storage_path not like v_r.business_id::text || '/' || v_r.id::text || '/%' then
    perform private.raise_error(422, 'invalid_storage_path');
  end if;
  v_bucket := case when p_doc_type = 'shop_photo' then 'restaurant-media' else 'restaurant-documents' end;
  -- A new file of the same kind replaces the old one.
  if p_doc_type <> 'other' then
    delete from public.restaurant_documents where restaurant_id = p_restaurant_id and doc_type = p_doc_type;
  end if;
  insert into public.restaurant_documents (restaurant_id, doc_type, storage_bucket, storage_path, file_name, uploaded_by)
  values (p_restaurant_id, p_doc_type, v_bucket, p_storage_path, left(p_file_name, 200), (select auth.uid()));
  v_r := private.refresh_restaurant_status(p_restaurant_id);
  return private.restaurant_json(v_r);
end;
$$;

create or replace function public.remove_restaurant_document(p_document_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc public.restaurant_documents;
  v_r public.restaurants;
begin
  select * into v_doc from public.restaurant_documents where id = p_document_id;
  if not found then
    perform private.raise_error(404, 'document_not_found');
  end if;
  perform private.require_restaurant_permission(v_doc.restaurant_id, 'restaurant.edit');
  select * into v_r from public.restaurants where id = v_doc.restaurant_id;
  if v_r.status = 'verified' and v_doc.doc_type in ('fssai_certificate', 'shop_photo', 'kitchen_photo') then
    perform private.raise_error(409, 'document_required', 'Upload a new file to replace it instead');
  end if;
  delete from public.restaurant_documents where id = p_document_id;
  v_r := private.refresh_restaurant_status(v_doc.restaurant_id);
  return private.restaurant_json(v_r);
end;
$$;

-- Owner only. p_data: {method 'bank'|'upi', account_holder, account_number, ifsc, upi_id}
create or replace function public.save_restaurant_payout(p_restaurant_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_method text := lower(trim(coalesce(p_data ->> 'method', '')));
  v_holder text := trim(coalesce(p_data ->> 'account_holder', ''));
  v_acct text := nullif(regexp_replace(coalesce(p_data ->> 'account_number', ''), '\s', '', 'g'), '');
  v_ifsc text := nullif(upper(trim(coalesce(p_data ->> 'ifsc', ''))), '');
  v_upi text := nullif(lower(trim(coalesce(p_data ->> 'upi_id', ''))), '');
begin
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found or not private.is_business_owner(v_r.business_id) then
    perform private.raise_error(403, 'forbidden', 'Only the restaurant owner sets payout details');
  end if;
  if char_length(v_holder) < 2 then
    perform private.raise_error(422, 'invalid_account_holder', 'Enter the account holder name');
  end if;
  if v_method = 'bank' then
    if v_acct is null or v_acct !~ '^[0-9]{9,18}$' then
      perform private.raise_error(422, 'invalid_account_number', 'Account number has 9 to 18 digits');
    end if;
    if v_ifsc is null or v_ifsc !~ '^[A-Z]{4}0[A-Z0-9]{6}$' then
      perform private.raise_error(422, 'invalid_ifsc', 'Enter a valid IFSC, like SBIN0001234');
    end if;
    v_upi := null;
  elsif v_method = 'upi' then
    if v_upi is null or v_upi !~ '^[a-z0-9._-]{2,64}@[a-z]{2,64}$' then
      perform private.raise_error(422, 'invalid_upi', 'Enter a valid UPI ID, like name@okaxis');
    end if;
    v_acct := null;
    v_ifsc := null;
  else
    perform private.raise_error(422, 'invalid_method', 'Pick bank account or UPI');
  end if;
  insert into public.restaurant_payout_accounts (restaurant_id, method, account_holder, account_number, ifsc, upi_id, updated_by, updated_at)
  values (p_restaurant_id, v_method, v_holder, v_acct, v_ifsc, v_upi, (select auth.uid()), now())
  on conflict (restaurant_id) do update
    set method = excluded.method, account_holder = excluded.account_holder, account_number = excluded.account_number,
        ifsc = excluded.ifsc, upi_id = excluded.upi_id, updated_by = excluded.updated_by, updated_at = now();
  -- Audit without the account number itself.
  perform private.write_audit('restaurant.payout_saved', 'restaurants', p_restaurant_id::text, null,
    private.restaurant_payout_masked(p_restaurant_id), null);
  v_r := private.refresh_restaurant_status(p_restaurant_id);
  return private.restaurant_json(v_r);
end;
$$;

-- Owner only: the full payout details, to show in the edit form.
create or replace function public.get_restaurant_payout(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_p public.restaurant_payout_accounts;
begin
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found or not private.is_business_owner(v_r.business_id) then
    perform private.raise_error(403, 'forbidden');
  end if;
  select * into v_p from public.restaurant_payout_accounts where restaurant_id = p_restaurant_id;
  if not found then
    return null;
  end if;
  return jsonb_build_object('method', v_p.method, 'account_holder', v_p.account_holder,
    'account_number', v_p.account_number, 'ifsc', v_p.ifsc, 'upi_id', v_p.upi_id, 'updated_at', v_p.updated_at);
end;
$$;

-- Owner or staff with food.orders: pause / resume new orders.
create or replace function public.set_restaurant_accepting(p_restaurant_id uuid, p_accepting boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'food.orders');
  update public.restaurants set accepting_orders = coalesce(p_accepting, false)
   where id = p_restaurant_id
  returning * into v_r;
  return private.restaurant_json(v_r);
end;
$$;

create or replace function public.deactivate_restaurant(p_restaurant_id uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  select * into v_r from public.restaurants where id = p_restaurant_id for update;
  if not found or not private.is_business_owner(v_r.business_id) then
    perform private.raise_error(403, 'forbidden', 'Only the business owner closes a restaurant');
  end if;
  if exists (select 1 from public.food_orders o
              where o.restaurant_id = p_restaurant_id and o.status in ('placed', 'accepted', 'preparing', 'ready')) then
    perform private.raise_error(409, 'has_open_orders', 'Finish or reject open orders first');
  end if;
  update public.restaurants
     set status = 'deactivated', accepting_orders = false, status_reason = nullif(trim(coalesce(p_reason, '')), ''),
         status_changed_at = now(), status_changed_by = (select auth.uid())
   where id = p_restaurant_id
  returning * into v_r;
  return private.restaurant_json(v_r);
end;
$$;

-- Restaurants the caller can see in a business (owner: all; staff: assigned).
create or replace function public.list_my_restaurants(p_business_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.restaurant_json(r) order by r.created_at), '[]'::jsonb)
    from public.restaurants r
   where r.business_id = p_business_id and private.can_view_restaurant(r.id);
$$;

-- One restaurant with its menu.
create or replace function public.get_restaurant(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found or not private.can_view_restaurant(p_restaurant_id) then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  return private.restaurant_json(v_r) || jsonb_build_object('menu', private.menu_json(p_restaurant_id));
end;
$$;

-- Owner sets which restaurants a member works at (replaces the list).
create or replace function public.set_member_restaurants(p_member_id uuid, p_restaurant_ids uuid[])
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
  delete from public.restaurant_assignments where member_id = p_member_id;
  insert into public.restaurant_assignments (member_id, restaurant_id)
  select distinct p_member_id, x from unnest(coalesce(p_restaurant_ids, '{}')) x;
end;
$$;

-------------------------------------------------------------------------------
-- Business-side RPCs: menu
-------------------------------------------------------------------------------

create or replace function public.save_menu_category(p_restaurant_id uuid, p_category_id uuid, p_name text, p_sort_order int default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := trim(coalesce(p_name, ''));
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'restaurant.edit');
  if char_length(v_name) < 1 or char_length(v_name) > 60 then
    perform private.raise_error(422, 'invalid_name', 'Enter a category name');
  end if;
  begin
    if p_category_id is null then
      insert into public.menu_categories (restaurant_id, name, sort_order)
      values (p_restaurant_id, v_name, coalesce(p_sort_order, 0));
    else
      update public.menu_categories set name = v_name, sort_order = coalesce(p_sort_order, sort_order)
       where id = p_category_id and restaurant_id = p_restaurant_id;
      if not found then
        perform private.raise_error(404, 'category_not_found');
      end if;
    end if;
  exception when unique_violation then
    perform private.raise_error(409, 'duplicate_category', 'This category already exists');
  end;
  return private.menu_json(p_restaurant_id);
end;
$$;

-- Items in the category move to "no category".
create or replace function public.delete_menu_category(p_category_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant uuid;
begin
  select restaurant_id into v_restaurant from public.menu_categories where id = p_category_id;
  if v_restaurant is null then
    perform private.raise_error(404, 'category_not_found');
  end if;
  perform private.require_restaurant_permission(v_restaurant, 'restaurant.edit');
  delete from public.menu_categories where id = p_category_id;
  return private.menu_json(v_restaurant);
end;
$$;

-- p_data: {category_id, name, description, price_paise, item_type, prep_minutes, photo_path, is_available, sort_order}
create or replace function public.save_menu_item(p_restaurant_id uuid, p_item_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_cat uuid := nullif(p_data ->> 'category_id', '')::uuid;
  v_price int;
  v_prep int;
  v_type public.food_item_type;
  v_photo text := nullif(trim(coalesce(p_data ->> 'photo_path', '')), '');
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'restaurant.edit');
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if char_length(trim(coalesce(p_data ->> 'name', ''))) < 2 then
    perform private.raise_error(422, 'invalid_name', 'Enter the item name');
  end if;
  begin
    v_price := (p_data ->> 'price_paise')::int;
    v_prep := coalesce(nullif(p_data ->> 'prep_minutes', '')::int, 15);
    v_type := coalesce(nullif(p_data ->> 'item_type', ''), 'veg')::public.food_item_type;
  exception when others then
    perform private.raise_error(422, 'invalid_input', 'Check price, prep time and type');
  end;
  if v_price is null or v_price < 100 or v_price > 10000000 then
    perform private.raise_error(422, 'invalid_price', 'Price must be between ₹1 and ₹1,00,000');
  end if;
  if v_prep < 1 or v_prep > 180 then
    perform private.raise_error(422, 'invalid_prep_minutes', 'Prep time must be 1 to 180 minutes');
  end if;
  if v_cat is not null and not exists (select 1 from public.menu_categories c where c.id = v_cat and c.restaurant_id = p_restaurant_id) then
    perform private.raise_error(422, 'invalid_category');
  end if;
  if v_photo is not null and v_photo not like v_r.business_id::text || '/' || v_r.id::text || '/%' then
    perform private.raise_error(422, 'invalid_storage_path');
  end if;
  if p_item_id is null then
    if (select count(*) from public.menu_items where restaurant_id = p_restaurant_id and archived_at is null) >= 300 then
      perform private.raise_error(422, 'menu_limit_reached');
    end if;
    insert into public.menu_items (restaurant_id, category_id, name, description, price_paise, item_type, prep_minutes,
                                   photo_path, is_available, sort_order)
    values (p_restaurant_id, v_cat, trim(p_data ->> 'name'), nullif(trim(coalesce(p_data ->> 'description', '')), ''),
            v_price, v_type, v_prep, v_photo, coalesce((p_data ->> 'is_available')::boolean, true),
            coalesce((p_data ->> 'sort_order')::int, 0));
  else
    update public.menu_items set
      category_id = v_cat, name = trim(p_data ->> 'name'),
      description = nullif(trim(coalesce(p_data ->> 'description', '')), ''),
      price_paise = v_price, item_type = v_type, prep_minutes = v_prep, photo_path = v_photo,
      is_available = coalesce((p_data ->> 'is_available')::boolean, is_available),
      sort_order = coalesce((p_data ->> 'sort_order')::int, sort_order)
    where id = p_item_id and restaurant_id = p_restaurant_id and archived_at is null;
    if not found then
      perform private.raise_error(404, 'item_not_found');
    end if;
  end if;
  perform private.refresh_restaurant_status(p_restaurant_id);
  return private.menu_json(p_restaurant_id);
end;
$$;

-- Removes an item from the menu (old orders keep their copy).
create or replace function public.archive_menu_item(p_item_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant uuid;
begin
  select restaurant_id into v_restaurant from public.menu_items where id = p_item_id and archived_at is null;
  if v_restaurant is null then
    perform private.raise_error(404, 'item_not_found');
  end if;
  perform private.require_restaurant_permission(v_restaurant, 'restaurant.edit');
  update public.menu_items set archived_at = now(), is_available = false where id = p_item_id;
  perform private.refresh_restaurant_status(v_restaurant);
  return private.menu_json(v_restaurant);
end;
$$;

-- Owner or staff with menu.stock: "out of stock today" switch.
create or replace function public.set_menu_item_available(p_item_id uuid, p_available boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant uuid;
begin
  select restaurant_id into v_restaurant from public.menu_items where id = p_item_id and archived_at is null;
  if v_restaurant is null then
    perform private.raise_error(404, 'item_not_found');
  end if;
  perform private.require_restaurant_permission(v_restaurant, 'menu.stock');
  update public.menu_items set is_available = coalesce(p_available, false) where id = p_item_id;
  return private.menu_json(v_restaurant);
end;
$$;

-------------------------------------------------------------------------------
-- Business-side RPCs: orders inbox
-------------------------------------------------------------------------------

-- p_scope: 'today' (default: open orders + today's closed ones), 'open', 'all'.
create or replace function public.list_restaurant_orders(p_restaurant_id uuid, p_scope text default 'today', p_limit int default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_restaurant_permission(p_restaurant_id, 'food.orders');
  return coalesce((
    select jsonb_agg(private.food_order_json(o) order by
             case o.status when 'placed' then 0 when 'accepted' then 1 when 'preparing' then 1 when 'ready' then 2 else 3 end,
             o.ready_by)
      from (select * from public.food_orders o
             where o.restaurant_id = p_restaurant_id
               and case coalesce(p_scope, 'today')
                     when 'open' then o.status in ('placed', 'accepted', 'preparing', 'ready')
                     when 'all' then true
                     else o.status in ('placed', 'accepted', 'preparing', 'ready')
                          or (o.created_at at time zone 'Asia/Kolkata')::date = (now() at time zone 'Asia/Kolkata')::date
                   end
             order by o.created_at desc
             limit least(greatest(coalesce(p_limit, 100), 1), 500)) o), '[]'::jsonb);
end;
$$;

-- accept | reject (reason) | start | ready | picked_up (code) | no_show
create or replace function public.food_order_action(p_order_id uuid, p_action text, p_code text default null, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_o public.food_orders;
  v_from public.food_order_status;
  v_to public.food_order_status;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  select * into v_o from public.food_orders where id = p_order_id for update;
  if not found then
    perform private.raise_error(404, 'order_not_found');
  end if;
  perform private.require_restaurant_permission(v_o.restaurant_id, 'food.orders');
  v_from := v_o.status;
  case p_action
    when 'accept' then
      if v_from <> 'placed' then perform private.raise_error(409, 'invalid_status', 'Only new orders can be accepted'); end if;
      if now() > v_o.accept_by then perform private.raise_error(409, 'accept_window_over', 'Too late to accept this order'); end if;
      v_to := 'accepted';
    when 'reject' then
      if v_from <> 'placed' then perform private.raise_error(409, 'invalid_status', 'Only new orders can be rejected'); end if;
      if v_reason is null then perform private.raise_error(422, 'reason_required', 'Tell the customer why'); end if;
      v_to := 'rejected';
    when 'start' then
      if v_from <> 'accepted' then perform private.raise_error(409, 'invalid_status'); end if;
      v_to := 'preparing';
    when 'ready' then
      if v_from not in ('accepted', 'preparing') then perform private.raise_error(409, 'invalid_status'); end if;
      v_to := 'ready';
    when 'picked_up' then
      if v_from not in ('accepted', 'preparing', 'ready') then perform private.raise_error(409, 'invalid_status'); end if;
      if coalesce(trim(p_code), '') <> v_o.pickup_code then
        perform private.raise_error(422, 'wrong_pickup_code', 'Pickup code does not match');
      end if;
      v_to := 'picked_up';
    when 'no_show' then
      if v_from <> 'ready' then perform private.raise_error(409, 'invalid_status', 'Mark it ready first'); end if;
      if now() < greatest(v_o.ready_by, coalesce(v_o.ready_at, v_o.ready_by)) + interval '30 minutes' then
        perform private.raise_error(409, 'too_early', 'Wait 30 minutes after the ready time');
      end if;
      v_to := 'no_show';
    else
      perform private.raise_error(422, 'invalid_action');
  end case;

  update public.food_orders set
    status = v_to,
    handled_by = (select auth.uid()),
    accepted_at = case when v_to = 'accepted' then now() else accepted_at end,
    preparing_at = case when v_to = 'preparing' then now() else preparing_at end,
    ready_at = case when v_to = 'ready' then now() else ready_at end,
    picked_up_at = case when v_to = 'picked_up' then now() else picked_up_at end,
    closed_at = case when v_to in ('picked_up', 'rejected', 'no_show') then now() else closed_at end,
    close_reason = case when v_to = 'rejected' then v_reason else close_reason end,
    refund_status = case when v_to = 'rejected' then 'pending' else refund_status end
  where id = p_order_id
  returning * into v_o;
  insert into public.food_order_events (order_id, from_status, to_status, actor_id, note)
  values (p_order_id, v_from, v_to, (select auth.uid()), v_reason);

  perform private.notify(v_o.customer_id, 'food', 'food_order.' || v_to::text,
    case v_to
      when 'accepted' then 'Food order accepted'
      when 'rejected' then 'Food order rejected, full refund started'
      when 'preparing' then 'Your food is being prepared'
      when 'ready' then 'Your food is ready'
      when 'picked_up' then 'Enjoy your meal'
      else 'Food order closed' end,
    (select r.name from public.restaurants r where r.id = v_o.restaurant_id) || ' · ' || v_o.order_no
      || case when v_to = 'rejected' then ': ' || v_reason else '' end,
    jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  return private.food_order_json(v_o);
end;
$$;

-------------------------------------------------------------------------------
-- Admin RPCs
-------------------------------------------------------------------------------

create or replace function private.restaurant_stats_json(p_restaurant uuid, p_days int default 30)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'days', p_days,
    'orders', count(*),
    'kept_orders', count(*) filter (where status in ('picked_up', 'no_show')),
    'food_value_paise', coalesce(sum(food_subtotal_paise - discount_paise) filter (where status in ('picked_up', 'no_show')), 0),
    'platform_fee_paise', coalesce(sum(platform_fee_paise) filter (where status in ('picked_up', 'no_show')), 0),
    'missed', count(*) filter (where status in ('rejected', 'auto_cancelled')),
    'no_shows', count(*) filter (where status = 'no_show'),
    'owed_paise', (select coalesce(sum(o2.restaurant_payout_paise), 0) from public.food_orders o2
                    where o2.restaurant_id = p_restaurant and o2.status in ('picked_up', 'no_show') and o2.paid_out_at is null))
  from public.food_orders
  where restaurant_id = p_restaurant and created_at >= now() - make_interval(days => p_days);
$$;

create or replace function public.admin_list_restaurants(p_status text default null, p_search text default null, p_limit int default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(lower(trim(coalesce(p_search, ''))), '');
begin
  perform private.require_platform_permission('restaurants.manage');
  return coalesce((
    select jsonb_agg(x order by x ->> 'sort_key' desc)
      from (
        select private.restaurant_json(r) - 'documents' - 'hours'
               || jsonb_build_object(
                    'business_status', b.status,
                    'owner_email', b.contact_email,
                    'profile_score', (private.restaurant_completion(r) ->> 'score')::int,
                    'missing_items', private.restaurant_completion(r) -> 'missing',
                    'menu_item_count', (select count(*) from public.menu_items i where i.restaurant_id = r.id and i.archived_at is null),
                    'nearest_station', (select jsonb_build_object('id', s.id, 'name', s.name,
                                          'distance_m', round(private.restaurant_distance_m(r.latitude, r.longitude, s.latitude, s.longitude)))
                                          from public.stations s
                                         where r.latitude is not null and s.status = 'active'
                                         order by private.restaurant_distance_m(r.latitude, r.longitude, s.latitude, s.longitude)
                                         limit 1),
                    'stats', private.restaurant_stats_json(r.id, 30),
                    'sort_key', case r.status when 'pending_verification' then '2' when 'incomplete' then '1' else '0' end
                                || to_char(coalesce(r.submitted_at, r.created_at), 'YYYYMMDDHH24MISS')) as x
          from public.restaurants r
          join public.businesses b on b.id = r.business_id
         where (p_status is null or p_status = '' or r.status::text = p_status)
           and (v_search is null
                or lower(r.name) like '%' || v_search || '%'
                or lower(coalesce(r.city, '')) like '%' || v_search || '%'
                or lower(coalesce(b.display_name, b.legal_name)) like '%' || v_search || '%'
                or lower(coalesce(b.contact_email, '')) like '%' || v_search || '%'
                or coalesce(r.contact_phone, '') like '%' || v_search || '%'
                or coalesce(r.fssai_number, '') like '%' || v_search || '%')
         order by coalesce(r.submitted_at, r.created_at) desc
         limit least(greatest(coalesce(p_limit, 200), 1), 500)
      ) s), '[]'::jsonb);
end;
$$;

-- Straight-line distance in metres (haversine).
create or replace function private.restaurant_distance_m(lat1 numeric, lng1 numeric, lat2 numeric, lng2 numeric)
returns double precision
language sql
immutable
set search_path = ''
as $$
  select 2 * 6371000 * asin(sqrt(
    power(sin(radians((lat2 - lat1)::double precision) / 2), 2)
    + cos(radians(lat1::double precision)) * cos(radians(lat2::double precision))
      * power(sin(radians((lng2 - lng1)::double precision) / 2), 2)));
$$;

create or replace function public.admin_get_restaurant(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  perform private.require_platform_permission('restaurants.manage');
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  return private.restaurant_json(v_r)
    || jsonb_build_object(
         'menu', private.menu_json(p_restaurant_id),
         'profile_score', (private.restaurant_completion(v_r) ->> 'score')::int,
         'missing_items', private.restaurant_completion(v_r) -> 'missing',
         'owner', (select jsonb_build_object('business_status', b.status, 'legal_name', b.legal_name,
                                             'owner_name', b.owner_full_name, 'email', b.contact_email, 'phone', b.contact_phone)
                     from public.businesses b where b.id = v_r.business_id),
         'nearest_stations', (select coalesce(jsonb_agg(x order by (x ->> 'distance_m')::numeric), '[]'::jsonb) from (
                                select jsonb_build_object('id', s.id, 'name', s.name,
                                         'distance_m', round(private.restaurant_distance_m(v_r.latitude, v_r.longitude, s.latitude, s.longitude))) x
                                  from public.stations s
                                 where v_r.latitude is not null and s.status = 'active'
                                 order by private.restaurant_distance_m(v_r.latitude, v_r.longitude, s.latitude, s.longitude)
                                 limit 3) n),
         'stats', private.restaurant_stats_json(p_restaurant_id, 30));
end;
$$;

-- verify | reject | suspend | reactivate
create or replace function public.admin_set_restaurant_status(p_restaurant_id uuid, p_action text, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_before public.restaurant_status;
  v_to public.restaurant_status;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  perform private.require_platform_permission('restaurants.manage');
  select * into v_r from public.restaurants where id = p_restaurant_id for update;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  v_before := v_r.status;
  case p_action
    when 'verify' then
      if v_r.status <> 'pending_verification' then
        perform private.raise_error(409, 'invalid_status', 'Only restaurants waiting for verification can be verified');
      end if;
      if (private.restaurant_completion(v_r) ->> 'score')::int < 100 then
        perform private.raise_error(409, 'profile_incomplete', 'The profile is not 100% yet');
      end if;
      v_to := 'verified';
    when 'reject' then
      if v_r.status not in ('pending_verification', 'incomplete') then
        perform private.raise_error(409, 'invalid_status', 'Only unverified restaurants can be rejected');
      end if;
      v_to := 'rejected';
    when 'suspend' then
      if v_r.status <> 'verified' then
        perform private.raise_error(409, 'invalid_status', 'Only verified restaurants can be suspended');
      end if;
      v_to := 'suspended';
    when 'reactivate' then
      if v_r.status <> 'suspended' then
        perform private.raise_error(409, 'invalid_status', 'Only suspended restaurants can be reactivated');
      end if;
      v_to := 'verified';
    else
      perform private.raise_error(422, 'invalid_action');
  end case;
  if p_action in ('reject', 'suspend') and v_reason is null then
    perform private.raise_error(422, 'reason_required', 'Give a reason the restaurant will see');
  end if;

  update public.restaurants
     set status = v_to, status_reason = v_reason, status_changed_at = now(), status_changed_by = (select auth.uid()),
         verified_at = case when p_action = 'verify' then now() else verified_at end,
         verified_by = case when p_action = 'verify' then (select auth.uid()) else verified_by end
   where id = p_restaurant_id
  returning * into v_r;

  if p_action = 'verify' then
    update public.restaurant_documents
       set review_status = 'approved', reviewed_by = (select auth.uid()), reviewed_at = now()
     where restaurant_id = p_restaurant_id and review_status = 'pending';
    update public.businesses
       set status = 'active', status_changed_at = now(), status_changed_by = (select auth.uid())
     where id = v_r.business_id and status = 'pending_verification';
  end if;

  perform private.write_audit('restaurant.' || p_action, 'restaurants', p_restaurant_id::text,
    jsonb_build_object('status', v_before), jsonb_build_object('status', v_to), v_reason);
  perform private.notify_business(v_r.business_id, null, null, 'food', 'restaurant.' || p_action,
    case p_action
      when 'verify' then 'Restaurant verified'
      when 'reject' then 'Restaurant needs changes'
      when 'suspend' then 'Restaurant suspended'
      else 'Restaurant reactivated' end,
    case p_action
      when 'verify' then v_r.name || ' is live. Customers charging nearby can now order from you.'
      when 'reactivate' then v_r.name || ' can receive orders again.'
      else v_r.name || ': ' || v_reason end,
    jsonb_build_object('restaurant_id', p_restaurant_id, 'route', '/restaurant/' || p_restaurant_id::text));
  return private.restaurant_json(v_r);
end;
$$;

create or replace function public.admin_set_restaurant_discount(p_restaurant_id uuid, p_percent numeric, p_note text default null, p_valid_until date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_before numeric;
  v_pct numeric := round(coalesce(p_percent, 0), 2);
begin
  perform private.require_platform_permission('restaurants.manage');
  if v_pct < 0 or v_pct > 50 then
    perform private.raise_error(422, 'invalid_discount', 'Discount must be between 0 and 50%');
  end if;
  if p_valid_until is not null and p_valid_until < (now() at time zone 'Asia/Kolkata')::date then
    perform private.raise_error(422, 'invalid_valid_until', 'The end date is in the past');
  end if;
  select * into v_r from public.restaurants where id = p_restaurant_id for update;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  v_before := v_r.customer_discount_percent;
  update public.restaurants
     set customer_discount_percent = v_pct,
         discount_note = nullif(trim(coalesce(p_note, '')), ''),
         discount_valid_until = case when v_pct = 0 then null else p_valid_until end,
         discount_updated_by = (select auth.uid()), discount_updated_at = now()
   where id = p_restaurant_id
  returning * into v_r;
  perform private.write_audit('restaurant.discount', 'restaurants', p_restaurant_id::text,
    jsonb_build_object('customer_discount_percent', v_before),
    jsonb_build_object('customer_discount_percent', v_pct, 'valid_until', p_valid_until), nullif(trim(coalesce(p_note, '')), ''));
  if v_pct <> v_before then
    perform private.notify_business(v_r.business_id, null, null, 'food', 'restaurant.discount',
      case when v_pct = 0 then 'ChargeKaro deal ended' else 'ChargeKaro deal: ' || trim(to_char(v_pct, 'FM990.##')) || '% off' end,
      case when v_pct = 0 then v_r.name || ' no longer shows a customer discount.'
           else 'Customers get ' || trim(to_char(v_pct, 'FM990.##')) || '% off food at ' || v_r.name
                || coalesce(' until ' || to_char(p_valid_until, 'DD Mon YYYY'), '') || '.' end,
      jsonb_build_object('restaurant_id', p_restaurant_id));
  end if;
  return private.restaurant_json(v_r);
end;
$$;

create or replace function public.admin_review_restaurant_document(p_document_id uuid, p_approve boolean, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc public.restaurant_documents;
begin
  perform private.require_platform_permission('restaurants.manage');
  update public.restaurant_documents
     set review_status = case when p_approve then 'approved' else 'rejected' end,
         review_note = nullif(trim(coalesce(p_note, '')), ''), reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_document_id
  returning * into v_doc;
  if not found then
    perform private.raise_error(404, 'document_not_found');
  end if;
  return private.restaurant_json(private.refresh_restaurant_status(v_doc.restaurant_id));
end;
$$;

-- All orders of one restaurant, newest first. Returns {total, rows}.
create or replace function public.admin_list_restaurant_orders(
  p_restaurant_id uuid,
  p_status text default null,
  p_from timestamptz default null,
  p_to timestamptz default null,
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
  v_search text := nullif(lower(trim(coalesce(p_search, ''))), '');
begin
  perform private.require_platform_permission('restaurants.manage');
  return (
    with f as (
      select o.* from public.food_orders o
        left join public.profiles p on p.id = o.customer_id
       where o.restaurant_id = p_restaurant_id
         and (p_status is null or p_status = '' or o.status::text = p_status)
         and (p_from is null or o.created_at >= p_from)
         and (p_to is null or o.created_at < p_to)
         and (v_search is null or lower(o.order_no) like '%' || v_search || '%'
              or lower(coalesce(p.full_name, '')) like '%' || v_search || '%'))
    select jsonb_build_object(
      'total', (select count(*) from f),
      'rows', coalesce((select jsonb_agg(private.food_order_json(x) || jsonb_build_object(
                         'pickup_code', null,
                         'events', (select coalesce(jsonb_agg(jsonb_build_object('from', e.from_status, 'to', e.to_status,
                                       'note', e.note, 'at', e.created_at) order by e.created_at), '[]'::jsonb)
                                      from public.food_order_events e where e.order_id = x.id))
                         order by x.created_at desc)
                        from (select * from f order by created_at desc
                               limit least(greatest(coalesce(p_limit, 50), 1), 500)
                               offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb)));
end;
$$;

-- Count for the admin Attention page.
create or replace function public.admin_count_restaurants_pending()
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select case when private.has_platform_permission('restaurants.manage')
    then (select count(*)::int from public.restaurants where status = 'pending_verification')
    else 0 end;
$$;

-------------------------------------------------------------------------------
-- Access summary and team rows now carry restaurants too.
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
                  end,
    'restaurant_ids', case when m.role = 'owner'
                    then (select coalesce(jsonb_agg(r.id order by r.created_at), '[]'::jsonb) from public.restaurants r where r.business_id = b.id)
                    else (select coalesce(jsonb_agg(a.restaurant_id), '[]'::jsonb) from public.restaurant_assignments a where a.member_id = m.id)
                  end,
    'company_id', b.company_id,
    'company_name', (select c.brand_name from public.companies c where c.id = b.company_id)
  ) order by b.created_at), '[]'::jsonb)
  from public.business_members m
  join public.businesses b on b.id = m.business_id
  where m.user_id = (select auth.uid()) and m.status = 'active' and b.archived_at is null;
$$;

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
                             from public.garage_assignments a where a.member_id = m.id),
    'restaurant_assignments', (select coalesce(jsonb_agg(jsonb_build_object('restaurant_id', a.restaurant_id)), '[]'::jsonb)
                                 from public.restaurant_assignments a where a.member_id = m.id)
  );
$$;

-------------------------------------------------------------------------------
-- Storage
-------------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('restaurant-documents', 'restaurant-documents', false, 10485760, array['application/pdf', 'image/jpeg', 'image/png', 'image/webp']),
  ('restaurant-media', 'restaurant-media', true, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "restaurant documents read" on storage.objects;
create policy "restaurant documents read" on storage.objects for select to authenticated using (
  bucket_id = 'restaurant-documents' and (
    private.has_restaurant_permission(private.try_uuid((storage.foldername(objects.name))[2]), 'restaurant.edit')
    or private.has_platform_permission('restaurants.manage')));

drop policy if exists "restaurant files upload" on storage.objects;
create policy "restaurant files upload" on storage.objects for insert to authenticated with check (
  bucket_id in ('restaurant-documents', 'restaurant-media')
  and private.has_restaurant_permission(private.try_uuid((storage.foldername(objects.name))[2]), 'restaurant.edit')
  and exists (select 1 from public.restaurants r where r.id = private.try_uuid((storage.foldername(objects.name))[2])
               and r.business_id = private.try_uuid((storage.foldername(objects.name))[1])));

drop policy if exists "restaurant media read" on storage.objects;
create policy "restaurant media read" on storage.objects for select to anon, authenticated using (
  bucket_id = 'restaurant-media');

-------------------------------------------------------------------------------
-- Platform permission
-------------------------------------------------------------------------------

insert into public.platform_permissions (code, description) values
  ('restaurants.manage', 'Verify, reject, suspend and reactivate restaurants, set their customer discount and see their orders')
on conflict (code) do nothing;

insert into public.platform_role_permissions (role, permission) values
  ('admin', 'restaurants.manage'),
  ('compliance_reviewer', 'restaurants.manage')
on conflict do nothing;

-------------------------------------------------------------------------------
-- RLS and privileges
-------------------------------------------------------------------------------

alter table public.restaurants enable row level security;
alter table public.restaurant_hours enable row level security;
alter table public.restaurant_assignments enable row level security;
alter table public.restaurant_documents enable row level security;
alter table public.restaurant_payout_accounts enable row level security;
alter table public.menu_categories enable row level security;
alter table public.menu_items enable row level security;
alter table public.food_orders enable row level security;
alter table public.food_order_items enable row level security;
alter table public.food_order_events enable row level security;

revoke all on public.restaurants, public.restaurant_hours, public.restaurant_assignments, public.restaurant_documents,
  public.restaurant_payout_accounts, public.menu_categories, public.menu_items, public.food_orders,
  public.food_order_items, public.food_order_events
from anon, authenticated;
revoke all on sequence public.food_order_no_seq from anon, authenticated;
grant select on public.restaurants, public.restaurant_hours, public.restaurant_assignments, public.restaurant_documents,
  public.menu_categories, public.menu_items, public.food_orders, public.food_order_items, public.food_order_events
to authenticated;
grant all on public.restaurants, public.restaurant_hours, public.restaurant_assignments, public.restaurant_documents,
  public.restaurant_payout_accounts, public.menu_categories, public.menu_items, public.food_orders,
  public.food_order_items, public.food_order_events
to service_role;
grant usage on sequence public.food_order_no_seq to service_role;

drop policy if exists restaurants_select on public.restaurants;
create policy restaurants_select on public.restaurants for select to authenticated using (
  private.can_view_restaurant(id) or private.has_platform_permission('restaurants.manage'));
drop policy if exists restaurant_hours_select on public.restaurant_hours;
create policy restaurant_hours_select on public.restaurant_hours for select to authenticated using (
  private.can_view_restaurant(restaurant_id) or private.has_platform_permission('restaurants.manage'));
drop policy if exists restaurant_assignments_select on public.restaurant_assignments;
create policy restaurant_assignments_select on public.restaurant_assignments for select to authenticated using (
  private.can_view_restaurant(restaurant_id) or private.has_platform_permission('restaurants.manage'));
drop policy if exists restaurant_documents_select on public.restaurant_documents;
create policy restaurant_documents_select on public.restaurant_documents for select to authenticated using (
  private.has_restaurant_permission(restaurant_id, 'restaurant.edit') or private.has_platform_permission('restaurants.manage'));
drop policy if exists menu_categories_select on public.menu_categories;
create policy menu_categories_select on public.menu_categories for select to authenticated using (
  private.can_view_restaurant(restaurant_id) or private.has_platform_permission('restaurants.manage'));
drop policy if exists menu_items_select on public.menu_items;
create policy menu_items_select on public.menu_items for select to authenticated using (
  private.can_view_restaurant(restaurant_id) or private.has_platform_permission('restaurants.manage'));
drop policy if exists food_orders_select on public.food_orders;
create policy food_orders_select on public.food_orders for select to authenticated using (
  customer_id = (select auth.uid())
  or private.has_restaurant_permission(restaurant_id, 'food.orders')
  or private.has_platform_permission('restaurants.manage'));
drop policy if exists food_order_items_select on public.food_order_items;
create policy food_order_items_select on public.food_order_items for select to authenticated using (
  exists (select 1 from public.food_orders o where o.id = order_id));
drop policy if exists food_order_events_select on public.food_order_events;
create policy food_order_events_select on public.food_order_events for select to authenticated using (
  exists (select 1 from public.food_orders o where o.id = order_id));
-- restaurant_payout_accounts: no client policy at all (RPCs only).

revoke execute on function
  private.guard_restaurant_fields(),
  private.validate_restaurant_assignment(),
  private.restaurant_discount_now(public.restaurants),
  private.restaurant_completion(public.restaurants),
  private.refresh_restaurant_status(uuid),
  private.restaurant_payout_masked(uuid),
  private.menu_json(uuid),
  private.restaurant_json(public.restaurants),
  private.food_order_json(public.food_orders),
  private.restaurant_stats_json(uuid, int),
  private.restaurant_distance_m(numeric, numeric, numeric, numeric)
from public, anon, authenticated;

-- Called by RLS policies in the caller's context.
revoke execute on function
  private.has_restaurant_permission(uuid, text),
  private.can_view_restaurant(uuid),
  private.require_restaurant_permission(uuid, text)
from public, anon;
grant execute on function
  private.has_restaurant_permission(uuid, text),
  private.can_view_restaurant(uuid),
  private.require_restaurant_permission(uuid, text)
to authenticated, service_role;

revoke execute on function
  public.restaurant_profile_completion(uuid),
  public.save_restaurant(uuid, uuid, jsonb),
  public.set_restaurant_hours(uuid, jsonb),
  public.add_restaurant_document(uuid, text, text, text),
  public.remove_restaurant_document(uuid),
  public.save_restaurant_payout(uuid, jsonb),
  public.get_restaurant_payout(uuid),
  public.set_restaurant_accepting(uuid, boolean),
  public.deactivate_restaurant(uuid, text),
  public.list_my_restaurants(uuid),
  public.get_restaurant(uuid),
  public.set_member_restaurants(uuid, uuid[]),
  public.save_menu_category(uuid, uuid, text, int),
  public.delete_menu_category(uuid),
  public.save_menu_item(uuid, uuid, jsonb),
  public.archive_menu_item(uuid),
  public.set_menu_item_available(uuid, boolean),
  public.list_restaurant_orders(uuid, text, int),
  public.food_order_action(uuid, text, text, text),
  public.admin_list_restaurants(text, text, int),
  public.admin_get_restaurant(uuid),
  public.admin_set_restaurant_status(uuid, text, text),
  public.admin_set_restaurant_discount(uuid, numeric, text, date),
  public.admin_review_restaurant_document(uuid, boolean, text),
  public.admin_list_restaurant_orders(uuid, text, timestamptz, timestamptz, text, int, int),
  public.admin_count_restaurants_pending()
from public, anon;
grant execute on function
  public.restaurant_profile_completion(uuid),
  public.save_restaurant(uuid, uuid, jsonb),
  public.set_restaurant_hours(uuid, jsonb),
  public.add_restaurant_document(uuid, text, text, text),
  public.remove_restaurant_document(uuid),
  public.save_restaurant_payout(uuid, jsonb),
  public.get_restaurant_payout(uuid),
  public.set_restaurant_accepting(uuid, boolean),
  public.deactivate_restaurant(uuid, text),
  public.list_my_restaurants(uuid),
  public.get_restaurant(uuid),
  public.set_member_restaurants(uuid, uuid[]),
  public.save_menu_category(uuid, uuid, text, int),
  public.delete_menu_category(uuid),
  public.save_menu_item(uuid, uuid, jsonb),
  public.archive_menu_item(uuid),
  public.set_menu_item_available(uuid, boolean),
  public.list_restaurant_orders(uuid, text, int),
  public.food_order_action(uuid, text, text, text),
  public.admin_list_restaurants(text, text, int),
  public.admin_get_restaurant(uuid),
  public.admin_set_restaurant_status(uuid, text, text),
  public.admin_set_restaurant_discount(uuid, numeric, text, date),
  public.admin_review_restaurant_document(uuid, boolean, text),
  public.admin_list_restaurant_orders(uuid, text, timestamptz, timestamptz, text, int, int),
  public.admin_count_restaurants_pending()
to authenticated;

-- Realtime: the orders inbox refreshes when an order arrives or changes
-- (RLS still limits each listener to the orders it may see).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'food_orders') then
    alter publication supabase_realtime add table public.food_orders;
  end if;
end;
$$;
