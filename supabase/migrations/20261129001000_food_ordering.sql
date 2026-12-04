-- Food pre-order, phase 2: customers order food for a charging booking.
--
-- Flow
--   1. A customer with a confirmed booking sees verified restaurants within
--      1 km of the station that are open now and at the slot start
--      (food_restaurants_for_booking), opens a menu (food_menu_for_booking)
--      and builds a cart in the app.
--   2. create_food_checkout prices the cart on the server (discount, GST,
--      ₹14.99 fee) and keeps it for 15 minutes.
--   3. The food-payments Edge Function makes a Razorpay order for the checkout
--      and verifies the payment; record_food_gateway_payment then creates the
--      food order ('placed'). The finance ledger posts it by itself
--      (food_orders_to_journal trigger).
--   4. The restaurant has 10 minutes to accept; run_food_jobs (pg_cron, every
--      minute) auto-cancels late orders. Rejected and auto-cancelled orders
--      are refunded in full by the process-refunds worker.
--   5. A station-side cancellation of the booking cancels food that is not
--      being cooked yet (full refund); a reschedule moves its ready time.
--
-- Money is always computed here, never taken from the app.

-------------------------------------------------------------------------------
-- Settings
-------------------------------------------------------------------------------

create or replace function private.food_settings()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'radius_m', 1000,            -- restaurants within 1 km of the station
    'platform_fee_paise', 1499,  -- ₹14.99 per order, never discounted
    'accept_minutes', 10,        -- restaurant must accept within 10 minutes
    'buffer_minutes', 10,        -- order at least (longest prep + 10 min) before the slot
    'checkout_minutes', 15,      -- a priced cart is kept this long
    'max_quantity', 20,
    'max_items', 50
  );
$$;

-------------------------------------------------------------------------------
-- Checkouts (priced carts waiting for payment)
-------------------------------------------------------------------------------

create table if not exists public.food_checkouts (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles (id) on delete cascade,
  booking_id uuid not null references public.bookings (id) on delete cascade,
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  -- [{menu_item_id, name, item_type, price_paise, quantity, prep_minutes}]
  items jsonb not null check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) between 1 and 50),
  note text check (note is null or char_length(note) <= 300),
  ready_by timestamptz not null,
  max_prep_minutes int not null,
  food_subtotal_paise int not null check (food_subtotal_paise >= 0),
  discount_percent numeric(5, 2) not null default 0,
  discount_paise int not null default 0,
  gst_percent numeric(4, 2) not null default 5,
  gst_paise int not null default 0,
  platform_fee_paise int not null,
  total_paise int not null check (total_paise > 0),
  status text not null default 'open' check (status in ('open', 'paid', 'expired', 'failed')),
  gateway_order_id text unique,
  gateway_payment_id text,
  last_error text,
  food_order_id uuid references public.food_orders (id) on delete set null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint food_checkouts_money check (total_paise = food_subtotal_paise - discount_paise + gst_paise + platform_fee_paise)
);

create index if not exists food_checkouts_customer_idx on public.food_checkouts (customer_id, created_at desc);
create index if not exists food_checkouts_open_idx on public.food_checkouts (expires_at) where status = 'open';

drop trigger if exists food_checkouts_updated_at on public.food_checkouts;
create trigger food_checkouts_updated_at before update on public.food_checkouts
  for each row execute function private.set_updated_at();

alter table public.food_checkouts enable row level security;
revoke all on public.food_checkouts from anon, authenticated;
grant all on public.food_checkouts to service_role;
-- No client policy: the app reads checkouts through get_food_checkout.

-------------------------------------------------------------------------------
-- Food orders: payment and refund fields
-------------------------------------------------------------------------------

alter table public.food_orders add column if not exists checkout_id uuid unique references public.food_checkouts (id) on delete set null;
alter table public.food_orders add column if not exists gateway_payment_id text;
alter table public.food_orders add column if not exists gateway_refund_id text;
alter table public.food_orders add column if not exists refund_claimed_at timestamptz;
alter table public.food_orders add column if not exists refund_attempts int not null default 0;
alter table public.food_orders add column if not exists refund_error text;
alter table public.food_orders add column if not exists refunded_at timestamptz;

alter table public.food_orders drop constraint if exists food_orders_refund_status_check;
alter table public.food_orders add constraint food_orders_refund_status_check
  check (refund_status in ('none', 'pending', 'processing', 'processed', 'failed'));

create index if not exists food_orders_customer_idx on public.food_orders (customer_id, created_at desc);
create index if not exists food_orders_booking_idx on public.food_orders (booking_id);
create index if not exists food_orders_accept_idx on public.food_orders (accept_by) where status = 'placed';
create index if not exists food_orders_refund_idx on public.food_orders (refund_status) where refund_status in ('pending', 'processing');

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- Is the restaurant open at p_at (India time)? Overnight hours wrap midnight.
create or replace function private.restaurant_open_at(p_restaurant uuid, p_at timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with t as (
    select (p_at at time zone 'Asia/Kolkata') as local
  )
  select exists (
    select 1
      from public.restaurant_hours h, t
     where h.restaurant_id = p_restaurant
       and (
         -- same-day hours
         (h.opens_at < h.closes_at and h.weekday = extract(dow from t.local)::int
            and t.local::time >= h.opens_at and t.local::time < h.closes_at)
         -- overnight hours, evening part
         or (h.opens_at > h.closes_at and h.weekday = extract(dow from t.local)::int and t.local::time >= h.opens_at)
         -- overnight hours, after midnight part (opened the day before)
         or (h.opens_at > h.closes_at and h.weekday = (extract(dow from t.local)::int + 6) % 7 and t.local::time < h.closes_at)
       ));
$$;

-- Next opening time today or tomorrow, as 'HH24:MI' India time (null if none).
create or replace function private.restaurant_next_open(p_restaurant uuid, p_after timestamptz)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select to_char(h.opens_at, 'HH24:MI')
    from public.restaurant_hours h
   where h.restaurant_id = p_restaurant
     and (
       (h.weekday = extract(dow from (p_after at time zone 'Asia/Kolkata'))::int
          and h.opens_at > (p_after at time zone 'Asia/Kolkata')::time)
       or h.weekday = (extract(dow from (p_after at time zone 'Asia/Kolkata'))::int + 1) % 7)
   order by (h.weekday <> extract(dow from (p_after at time zone 'Asia/Kolkata'))::int), h.opens_at
   limit 1;
$$;

-- Everyone at the restaurant who handles orders: owners, plus members with
-- food.orders assigned to this restaurant.
create or replace function private.notify_restaurant(p_restaurant uuid, p_type text, p_title text, p_body text, p_data jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  for v_user in
    select distinct m.user_id
      from public.restaurants r
      join public.business_members m on m.business_id = r.business_id
     where r.id = p_restaurant
       and m.status = 'active'
       and (m.role = 'owner'
            or ('food.orders' = any (m.permissions)
                and exists (select 1 from public.restaurant_assignments a where a.member_id = m.id and a.restaurant_id = r.id)))
  loop
    perform private.notify(v_user, 'food', p_type, p_title, p_body, p_data);
  end loop;
end;
$$;

-- Booking that food can be ordered for: the caller's, confirmed, still ahead.
create or replace function private.food_booking(p_booking uuid)
returns public.bookings
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_signed_in');
  end if;
  select * into v_b from public.bookings where id = p_booking;
  if not found or v_b.customer_id <> (select auth.uid()) then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  return v_b;
end;
$$;

-- Why food can't be ordered for this booking now (null = it can).
create or replace function private.food_booking_block(v_b public.bookings)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when v_b.status <> 'confirmed' then 'booking_not_confirmed'
    when lower(v_b.period) <= now() + make_interval(mins => (private.food_settings()->>'buffer_minutes')::int + 5)
      then 'too_late'
    else null
  end;
$$;

-- One restaurant as the customer sees it, for a booking at a station.
create or replace function private.food_restaurant_card(r public.restaurants, p_lat numeric, p_lng numeric, p_ready_by timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id,
    'name', r.name,
    'cuisine', r.cuisine,
    'description', r.description,
    'address_line1', r.address_line1,
    'address_line2', r.address_line2,
    'city', r.city,
    'latitude', r.latitude,
    'longitude', r.longitude,
    'contact_phone', r.contact_phone,
    'distance_m', round(private.restaurant_distance_m(p_lat, p_lng, r.latitude, r.longitude)),
    'discount_percent', private.restaurant_discount_now(r),
    'gst_percent', r.gst_percent,
    'avg_rating', r.avg_rating,
    'rating_count', r.rating_count,
    'open_now', private.restaurant_open_at(r.id, now()),
    'open_at_slot', private.restaurant_open_at(r.id, p_ready_by),
    'opens_next', private.restaurant_next_open(r.id, now()),
    'accepting_orders', r.accepting_orders,
    'min_prep_minutes', (select min(i.prep_minutes) from public.menu_items i
                          where i.restaurant_id = r.id and i.archived_at is null and i.is_available),
    'item_count', (select count(*) from public.menu_items i
                    where i.restaurant_id = r.id and i.archived_at is null and i.is_available),
    -- Shop photo (public media bucket), else the first dish photo.
    'photo_path', coalesce(
      (select d.storage_path from public.restaurant_documents d
        where d.restaurant_id = r.id and d.doc_type = 'shop_photo' and d.storage_bucket = 'restaurant-media'
        order by d.created_at desc limit 1),
      (select i.photo_path from public.menu_items i
        where i.restaurant_id = r.id and i.archived_at is null and i.is_available and i.photo_path is not null
        order by i.sort_order, i.name limit 1)),
    'veg_only', not exists (select 1 from public.menu_items i
                             where i.restaurant_id = r.id and i.archived_at is null and i.item_type <> 'veg')
  );
$$;

-- What the customer sees of a food order (adds the pickup code and the
-- restaurant's contact details to the restaurant-side view).
create or replace function private.customer_food_order_json(o public.food_orders)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.food_order_json(o) || jsonb_build_object(
    'pickup_code', case when o.status in ('placed', 'accepted', 'preparing', 'ready') then o.pickup_code end,
    'refunded_at', o.refunded_at,
    'restaurant', (select jsonb_build_object(
                     'name', r.name, 'address_line1', r.address_line1, 'address_line2', r.address_line2, 'city', r.city,
                     'latitude', r.latitude, 'longitude', r.longitude, 'contact_phone', r.contact_phone)
                     from public.restaurants r where r.id = o.restaurant_id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('from', e.from_status, 'to', e.to_status, 'note', e.note, 'at', e.created_at)
                                         order by e.created_at), '[]'::jsonb)
                 from public.food_order_events e where e.order_id = o.id)
  );
$$;

-------------------------------------------------------------------------------
-- Customer: browse
-------------------------------------------------------------------------------

create or replace function public.food_restaurants_for_booking(p_booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_s public.stations;
  v_block text;
  v_radius int := (private.food_settings()->>'radius_m')::int;
begin
  v_b := private.food_booking(p_booking_id);
  select * into v_s from public.stations where id = v_b.station_id;
  v_block := private.food_booking_block(v_b);
  return jsonb_build_object(
    'booking_id', v_b.id,
    'station_name', v_s.name,
    'ready_by', lower(v_b.period),
    'can_order', v_block is null,
    'block_reason', v_block,
    'radius_m', v_radius,
    'platform_fee_paise', (private.food_settings()->>'platform_fee_paise')::int,
    'buffer_minutes', (private.food_settings()->>'buffer_minutes')::int,
    'restaurants', coalesce((
      select jsonb_agg(c order by (c->>'open_now')::boolean desc, (c->>'distance_m')::numeric)
        from (select private.food_restaurant_card(r, v_s.latitude, v_s.longitude, lower(v_b.period)) c
                from public.restaurants r
               where r.status = 'verified'
                 and r.latitude is not null
                 -- cheap box first, then the exact distance
                 and r.latitude between v_s.latitude - 0.02 and v_s.latitude + 0.02
                 and r.longitude between v_s.longitude - 0.02 and v_s.longitude + 0.02
                 and private.restaurant_distance_m(v_s.latitude, v_s.longitude, r.latitude, r.longitude) <= v_radius
                 and exists (select 1 from public.menu_items i
                              where i.restaurant_id = r.id and i.archived_at is null and i.is_available)) x), '[]'::jsonb),
    'orders', coalesce((select jsonb_agg(private.customer_food_order_json(o) order by o.created_at desc)
                          from public.food_orders o where o.booking_id = v_b.id and o.customer_id = v_b.customer_id), '[]'::jsonb)
  );
end;
$$;

create or replace function public.food_menu_for_booking(p_booking_id uuid, p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_s public.stations;
  v_r public.restaurants;
  v_block text;
begin
  v_b := private.food_booking(p_booking_id);
  select * into v_s from public.stations where id = v_b.station_id;
  select * into v_r from public.restaurants where id = p_restaurant_id and status = 'verified';
  if not found or v_r.latitude is null
     or private.restaurant_distance_m(v_s.latitude, v_s.longitude, v_r.latitude, v_r.longitude)
        > (private.food_settings()->>'radius_m')::int then
    perform private.raise_error(404, 'restaurant_not_found', 'This restaurant is not available for this station');
  end if;
  v_block := private.food_booking_block(v_b);
  return private.food_restaurant_card(v_r, v_s.latitude, v_s.longitude, lower(v_b.period)) || jsonb_build_object(
    'booking_id', v_b.id,
    'station_name', v_s.name,
    'ready_by', lower(v_b.period),
    'can_order', v_block is null,
    'block_reason', v_block,
    'platform_fee_paise', (private.food_settings()->>'platform_fee_paise')::int,
    'buffer_minutes', (private.food_settings()->>'buffer_minutes')::int,
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.sort_order, c.name), '[]'::jsonb)
                     from public.menu_categories c
                    where c.restaurant_id = v_r.id
                      and exists (select 1 from public.menu_items i where i.category_id = c.id and i.archived_at is null)),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', i.id, 'category_id', i.category_id, 'name', i.name, 'description', i.description,
                'price_paise', i.price_paise, 'item_type', i.item_type, 'prep_minutes', i.prep_minutes,
                'photo_path', i.photo_path, 'is_available', i.is_available)
                order by i.sort_order, i.name), '[]'::jsonb)
                from public.menu_items i where i.restaurant_id = v_r.id and i.archived_at is null)
  );
end;
$$;

-------------------------------------------------------------------------------
-- Customer: checkout
-------------------------------------------------------------------------------

-- Checks everything needed to take an order for this booking at this
-- restaurant with this longest prep time. Raises with a message the app shows.
create or replace function private.food_assert_orderable(v_b public.bookings, v_r public.restaurants, p_max_prep int)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.stations;
  v_block text := private.food_booking_block(v_b);
  v_buffer int := (private.food_settings()->>'buffer_minutes')::int;
begin
  if v_block = 'booking_not_confirmed' then
    perform private.raise_error(409, 'booking_not_confirmed', 'Food can be ordered only for a confirmed booking');
  end if;
  if v_r.status <> 'verified' then
    perform private.raise_error(409, 'restaurant_unavailable', 'This restaurant is not taking orders');
  end if;
  if not v_r.accepting_orders then
    perform private.raise_error(409, 'restaurant_paused', 'This restaurant has paused orders for now');
  end if;
  select * into v_s from public.stations where id = v_b.station_id;
  if v_r.latitude is null
     or private.restaurant_distance_m(v_s.latitude, v_s.longitude, v_r.latitude, v_r.longitude)
        > (private.food_settings()->>'radius_m')::int then
    perform private.raise_error(409, 'restaurant_too_far', 'This restaurant is not near your station');
  end if;
  if lower(v_b.period) < now() + make_interval(mins => p_max_prep + v_buffer) then
    perform private.raise_error(409, 'too_late',
      format('Order at least %s minutes before your slot for these items', p_max_prep + v_buffer));
  end if;
  if not private.restaurant_open_at(v_r.id, now()) then
    perform private.raise_error(409, 'restaurant_closed', 'The restaurant is closed right now');
  end if;
  if not private.restaurant_open_at(v_r.id, lower(v_b.period)) then
    perform private.raise_error(409, 'closed_at_slot', 'The restaurant is closed at your slot time');
  end if;
end;
$$;

-- p_items: [{"menu_item_id": uuid, "quantity": int}]
create or replace function public.create_food_checkout(p_booking_id uuid, p_restaurant_id uuid, p_items jsonb, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_r public.restaurants;
  v_items jsonb;
  v_lines int;
  v_bad int;
  v_qty int;
  v_sub int;
  v_max_prep int;
  v_disc_pct numeric;
  v_disc int;
  v_gst int;
  v_fee int := (private.food_settings()->>'platform_fee_paise')::int;
  v_c public.food_checkouts;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
begin
  v_b := private.food_booking(p_booking_id);
  if not private.rate_limit_hit('food_checkout', (select auth.uid())::text, 30, interval '1 hour') then
    perform private.raise_error(429, 'rate_limited', 'Too many tries. Please wait a few minutes.');
  end if;
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    perform private.raise_error(422, 'empty_cart', 'Add at least one item');
  end if;
  if char_length(coalesce(v_note, '')) > 300 then
    perform private.raise_error(422, 'note_too_long', 'Keep the note under 300 characters');
  end if;

  -- Merge repeated lines, check each item belongs to this restaurant and is available.
  with req as (
    select (e->>'menu_item_id')::uuid as id, sum((e->>'quantity')::int) as qty
      from jsonb_array_elements(p_items) e
     group by 1
  )
  select count(*),
         count(*) filter (where i.id is null or not i.is_available or i.archived_at is not null),
         max(req.qty)
    into v_lines, v_bad, v_qty
    from req left join public.menu_items i on i.id = req.id and i.restaurant_id = v_r.id;
  if v_lines > (private.food_settings()->>'max_items')::int then
    perform private.raise_error(422, 'too_many_items');
  end if;
  if v_bad > 0 then
    perform private.raise_error(409, 'item_unavailable', 'Some items are no longer available. Please check your cart.');
  end if;
  if v_qty < 1 or v_qty > (private.food_settings()->>'max_quantity')::int then
    perform private.raise_error(422, 'invalid_quantity', 'Quantity must be between 1 and 20');
  end if;

  select jsonb_agg(jsonb_build_object('menu_item_id', i.id, 'name', i.name, 'item_type', i.item_type,
                                      'price_paise', i.price_paise, 'quantity', req.qty, 'prep_minutes', i.prep_minutes)
                   order by i.sort_order, i.name),
         sum(i.price_paise * req.qty), max(i.prep_minutes)
    into v_items, v_sub, v_max_prep
    from (select (e->>'menu_item_id')::uuid as id, sum((e->>'quantity')::int)::int as qty
            from jsonb_array_elements(p_items) e group by 1) req
    join public.menu_items i on i.id = req.id;

  perform private.food_assert_orderable(v_b, v_r, v_max_prep);

  v_disc_pct := private.restaurant_discount_now(v_r);
  v_disc := round(v_sub * v_disc_pct / 100.0)::int;
  v_gst := round((v_sub - v_disc) * v_r.gst_percent / 100.0)::int;

  -- Only one open cart per booking: an older one is replaced.
  update public.food_checkouts set status = 'expired'
   where booking_id = v_b.id and customer_id = v_b.customer_id and status = 'open' and gateway_order_id is null;

  insert into public.food_checkouts (customer_id, booking_id, restaurant_id, items, note, ready_by, max_prep_minutes,
                                     food_subtotal_paise, discount_percent, discount_paise, gst_percent, gst_paise,
                                     platform_fee_paise, total_paise, expires_at)
  values (v_b.customer_id, v_b.id, v_r.id, v_items, v_note, lower(v_b.period), v_max_prep,
          v_sub, v_disc_pct, v_disc, v_r.gst_percent, v_gst, v_fee, v_sub - v_disc + v_gst + v_fee,
          now() + make_interval(mins => (private.food_settings()->>'checkout_minutes')::int))
  returning * into v_c;
  return public.get_food_checkout(v_c.id);
end;
$$;

create or replace function public.get_food_checkout(p_checkout_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c public.food_checkouts;
begin
  select * into v_c from public.food_checkouts where id = p_checkout_id;
  if not found or (v_c.customer_id <> (select auth.uid()) and current_user <> 'service_role') then
    perform private.raise_error(404, 'checkout_not_found');
  end if;
  return jsonb_build_object(
    'id', v_c.id,
    'booking_id', v_c.booking_id,
    'restaurant_id', v_c.restaurant_id,
    'restaurant_name', (select r.name from public.restaurants r where r.id = v_c.restaurant_id),
    'items', v_c.items,
    'note', v_c.note,
    'ready_by', v_c.ready_by,
    'max_prep_minutes', v_c.max_prep_minutes,
    'food_subtotal_paise', v_c.food_subtotal_paise,
    'discount_percent', v_c.discount_percent,
    'discount_paise', v_c.discount_paise,
    'gst_percent', v_c.gst_percent,
    'gst_paise', v_c.gst_paise,
    'platform_fee_paise', v_c.platform_fee_paise,
    'total_paise', v_c.total_paise,
    'status', case when v_c.status = 'open' and v_c.expires_at < now() then 'expired' else v_c.status end,
    'last_error', v_c.last_error,
    'food_order_id', v_c.food_order_id,
    'expires_at', v_c.expires_at);
end;
$$;

-------------------------------------------------------------------------------
-- Payment (service role only: called by the food-payments Edge Function)
-------------------------------------------------------------------------------

create or replace function public.prepare_food_payment(p_checkout_id uuid, p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.food_checkouts;
  v_b public.bookings;
  v_r public.restaurants;
begin
  select * into v_c from public.food_checkouts where id = p_checkout_id for update;
  if not found or v_c.customer_id <> p_customer_id then
    perform private.raise_error(404, 'checkout_not_found');
  end if;
  if v_c.status = 'paid' then
    perform private.raise_error(409, 'already_paid', 'This order is already paid');
  end if;
  if v_c.status <> 'open' or v_c.expires_at < now() then
    perform private.raise_error(409, 'checkout_expired', 'Your cart timed out. Please review it again.');
  end if;
  select * into v_b from public.bookings where id = v_c.booking_id;
  select * into v_r from public.restaurants where id = v_c.restaurant_id;
  perform private.food_assert_orderable(v_b, v_r, v_c.max_prep_minutes);
  return jsonb_build_object(
    'checkout_id', v_c.id,
    'amount_paise', v_c.total_paise,
    'currency', 'INR',
    'receipt', 'food_' || replace(v_c.id::text, '-', ''),
    'restaurant_name', v_r.name,
    'existing_gateway_order_id', v_c.gateway_order_id,
    'expires_at', v_c.expires_at);
end;
$$;

create or replace function public.record_food_payment_order(p_checkout_id uuid, p_gateway_order_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.food_checkouts set gateway_order_id = p_gateway_order_id
   where id = p_checkout_id and gateway_order_id is null;
end;
$$;

create or replace function public.food_payment_owner(p_gateway_order_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('checkout_id', c.id, 'customer_id', c.customer_id)
    from public.food_checkouts c where c.gateway_order_id = p_gateway_order_id;
$$;

-- Idempotent per checkout. A captured payment creates the food order. If
-- it arrives too late to cook in time (or the booking was cancelled), the
-- order is created already auto-cancelled so the refund runs.
create or replace function public.record_food_gateway_payment(
  p_gateway_order_id text,
  p_gateway_payment_id text,
  p_amount_paise bigint,
  p_currency text,
  p_status text,
  p_error_description text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.food_checkouts;
  v_b public.bookings;
  v_r public.restaurants;
  v_o public.food_orders;
  v_late text;
  v_accept_by timestamptz;
begin
  select * into v_c from public.food_checkouts where gateway_order_id = p_gateway_order_id for update;
  if not found then
    perform private.raise_error(404, 'payment_order_not_found');
  end if;
  if v_c.status = 'paid' then
    return jsonb_build_object('result', 'duplicate', 'food_order_id', v_c.food_order_id, 'checkout_id', v_c.id);
  end if;
  if p_status = 'failed' then
    update public.food_checkouts set last_error = left(coalesce(p_error_description, 'Payment failed'), 300) where id = v_c.id;
    return jsonb_build_object('result', 'failed_recorded', 'checkout_id', v_c.id);
  end if;
  if p_status <> 'captured' then
    return jsonb_build_object('result', 'pending', 'checkout_id', v_c.id);
  end if;
  if p_amount_paise <> v_c.total_paise or p_currency <> 'INR' then
    perform private.raise_error(400, 'amount_mismatch', 'Payment amount does not match the order');
  end if;

  select * into v_b from public.bookings where id = v_c.booking_id;
  select * into v_r from public.restaurants where id = v_c.restaurant_id;
  begin
    perform private.food_assert_orderable(v_b, v_r, v_c.max_prep_minutes);
  exception when others then
    v_late := 'Paid after the order could be accepted: ' || coalesce(nullif(sqlerrm, ''), 'not orderable');
  end;
  -- The restaurant gets 10 minutes, and never past the time it must start cooking.
  v_accept_by := least(now() + make_interval(mins => (private.food_settings()->>'accept_minutes')::int),
                       lower(v_b.period) - make_interval(mins => v_c.max_prep_minutes));

  insert into public.food_orders (restaurant_id, booking_id, customer_id, status, note, ready_by, accept_by,
                                  food_subtotal_paise, discount_percent, discount_paise, gst_percent, gst_paise,
                                  platform_fee_paise, restaurant_payout_paise, total_paise, checkout_id, gateway_payment_id,
                                  refund_status, closed_at, close_reason)
  values (v_c.restaurant_id, v_c.booking_id, v_c.customer_id,
          case when v_late is null then 'placed' else 'auto_cancelled' end::public.food_order_status,
          v_c.note, v_c.ready_by, greatest(v_accept_by, now()),
          v_c.food_subtotal_paise, v_c.discount_percent, v_c.discount_paise, v_c.gst_percent, v_c.gst_paise,
          v_c.platform_fee_paise, v_c.food_subtotal_paise - v_c.discount_paise + v_c.gst_paise, v_c.total_paise,
          v_c.id, p_gateway_payment_id,
          case when v_late is null then 'none' else 'pending' end,
          case when v_late is null then null else now() end,
          left(v_late, 300))
  returning * into v_o;

  insert into public.food_order_items (order_id, menu_item_id, name, item_type, price_paise, quantity, prep_minutes)
  select v_o.id, (e->>'menu_item_id')::uuid, e->>'name', (e->>'item_type')::public.food_item_type,
         (e->>'price_paise')::int, (e->>'quantity')::int, (e->>'prep_minutes')::int
    from jsonb_array_elements(v_c.items) e;
  insert into public.food_order_events (order_id, from_status, to_status, actor_id, note)
  values (v_o.id, null, v_o.status, v_c.customer_id, v_late);

  update public.food_checkouts set status = 'paid', gateway_payment_id = p_gateway_payment_id, food_order_id = v_o.id, last_error = null
   where id = v_c.id;

  if v_late is null then
    perform private.notify_restaurant(v_o.restaurant_id, 'food_order.placed', 'New food order ' || v_o.order_no,
      format('Ready by %s. Accept within 10 minutes.', to_char(v_o.ready_by at time zone 'Asia/Kolkata', 'DD Mon, HH12:MI AM')),
      jsonb_build_object('food_order_id', v_o.id, 'restaurant_id', v_o.restaurant_id, 'route', '/food'));
    perform private.notify(v_o.customer_id, 'food', 'food_order.placed', 'Food order placed',
      v_r.name || ' · ' || v_o.order_no || ': waiting for the restaurant to accept',
      jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  else
    perform private.notify(v_o.customer_id, 'food', 'food_order.auto_cancelled', 'Food order cancelled, full refund started',
      v_r.name || ' · ' || v_o.order_no || ': it was too late to prepare it for your slot',
      jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  end if;
  return jsonb_build_object('result', case when v_late is null then 'placed' else 'refund_initiated' end,
                            'food_order_id', v_o.id, 'checkout_id', v_c.id);
end;
$$;

-------------------------------------------------------------------------------
-- Customer: my orders
-------------------------------------------------------------------------------

create or replace function public.get_my_food_orders(p_booking_id uuid default null, p_limit int default 50)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.customer_food_order_json(o) order by o.created_at desc), '[]'::jsonb)
    from (select * from public.food_orders o
           where o.customer_id = (select auth.uid())
             and (p_booking_id is null or o.booking_id = p_booking_id)
           order by o.created_at desc
           limit least(greatest(coalesce(p_limit, 50), 1), 200)) o;
$$;

create or replace function public.get_my_food_order(p_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_o public.food_orders;
begin
  select * into v_o from public.food_orders where id = p_order_id and customer_id = (select auth.uid());
  if not found then
    perform private.raise_error(404, 'order_not_found');
  end if;
  return private.customer_food_order_json(v_o);
end;
$$;

-------------------------------------------------------------------------------
-- Jobs: auto-cancel orders not accepted in time
-------------------------------------------------------------------------------

create or replace function private.food_auto_cancel_one(p_order uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_o public.food_orders;
  v_from public.food_order_status;
  v_name text;
begin
  select * into v_o from public.food_orders where id = p_order for update;
  v_from := v_o.status;
  update public.food_orders set status = 'auto_cancelled', closed_at = now(), close_reason = left(p_reason, 300),
         refund_status = 'pending'
   where id = p_order
   returning * into v_o;
  insert into public.food_order_events (order_id, from_status, to_status, actor_id, note)
  values (p_order, v_from, 'auto_cancelled', null, p_reason);
  select r.name into v_name from public.restaurants r where r.id = v_o.restaurant_id;
  perform private.notify(v_o.customer_id, 'food', 'food_order.auto_cancelled', 'Food order cancelled, full refund started',
    v_name || ' · ' || v_o.order_no || ': ' || p_reason,
    jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  perform private.notify_restaurant(v_o.restaurant_id, 'food_order.auto_cancelled', 'Order ' || v_o.order_no || ' cancelled',
    p_reason, jsonb_build_object('food_order_id', v_o.id, 'restaurant_id', v_o.restaurant_id, 'route', '/food'));
end;
$$;

create or replace function public.run_food_jobs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_cancelled int := 0;
  v_expired int;
begin
  for v_id in
    select id from public.food_orders where status = 'placed' and accept_by < now()
     order by accept_by limit 200 for update skip locked
  loop
    perform private.food_auto_cancel_one(v_id, 'The restaurant did not accept in time');
    v_cancelled := v_cancelled + 1;
  end loop;
  update public.food_checkouts set status = 'expired' where status = 'open' and expires_at < now() - interval '1 hour';
  get diagnostics v_expired = row_count;
  return jsonb_build_object('auto_cancelled', v_cancelled, 'checkouts_expired', v_expired);
end;
$$;

-- Booking changes: a cancelled or expired booking cancels food that is not
-- being cooked yet; a reschedule moves the ready time of open orders.
create or replace function private.food_on_booking_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_o public.food_orders;
begin
  if new.status in ('cancelled', 'expired') and old.status is distinct from new.status then
    for v_o in select * from public.food_orders where booking_id = new.id and status in ('placed', 'accepted') loop
      perform private.food_auto_cancel_one(v_o.id, 'Your charging booking was cancelled');
    end loop;
  elsif lower(new.period) is distinct from lower(old.period) then
    for v_o in select * from public.food_orders where booking_id = new.id and status in ('placed', 'accepted') loop
      update public.food_orders set ready_by = lower(new.period) where id = v_o.id;
      perform private.notify_restaurant(v_o.restaurant_id, 'food_order.rescheduled', 'Order ' || v_o.order_no || ' moved',
        'New ready time ' || to_char(lower(new.period) at time zone 'Asia/Kolkata', 'DD Mon, HH12:MI AM'),
        jsonb_build_object('food_order_id', v_o.id, 'restaurant_id', v_o.restaurant_id, 'route', '/food'));
    end loop;
  end if;
  return null;
end;
$$;

drop trigger if exists bookings_food_orders on public.bookings;
create trigger bookings_food_orders after update of status, period on public.bookings
  for each row execute function private.food_on_booking_change();

-------------------------------------------------------------------------------
-- Refunds (service role only: the process-refunds worker)
-------------------------------------------------------------------------------

-- Hands out refunds to submit to Razorpay. Test payments made with the
-- development sheet (pay_dev_...) are marked refunded at once.
create or replace function public.claim_food_refunds(p_limit int default 20)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  update public.food_orders set refund_status = 'processed', refunded_at = now(), gateway_refund_id = 'rfnd_dev'
   where refund_status = 'pending' and gateway_payment_id like 'pay_dev_%';

  with c as (
    select id from public.food_orders
     where gateway_payment_id is not null
       and (refund_status = 'pending'
            or (refund_status = 'processing' and refund_claimed_at < now() - interval '10 minutes'))
     order by closed_at nulls first
     limit least(greatest(coalesce(p_limit, 20), 1), 100)
     for update skip locked
  ), u as (
    update public.food_orders o set refund_status = 'processing', refund_claimed_at = now(), refund_attempts = o.refund_attempts + 1
      from c where o.id = c.id
    returning o.id, o.gateway_payment_id, o.total_paise, o.order_no
  )
  select coalesce(jsonb_agg(jsonb_build_object('food_order_id', id, 'gateway_payment_id', gateway_payment_id,
                                               'amount_paise', total_paise, 'order_no', order_no)), '[]'::jsonb)
    into v_out from u;
  return v_out;
end;
$$;

-- p_status: processed | processing | failed. Failures are retried a few
-- times; after that ChargeKaro finance is alerted.
create or replace function public.record_food_refund_result(p_food_order_id uuid, p_gateway_refund_id text, p_status text,
                                                            p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_o public.food_orders;
begin
  select * into v_o from public.food_orders where id = p_food_order_id for update;
  if not found then
    perform private.raise_error(404, 'order_not_found');
  end if;
  if v_o.refund_status = 'processed' then
    return jsonb_build_object('result', 'duplicate');
  end if;
  if p_status = 'processed' then
    update public.food_orders set refund_status = 'processed', refunded_at = now(),
           gateway_refund_id = coalesce(p_gateway_refund_id, gateway_refund_id), refund_error = null
     where id = v_o.id;
    perform private.notify(v_o.customer_id, 'food', 'food_order.refunded', 'Food refund processed',
      format('₹%s for %s is on its way to your account', to_char(v_o.total_paise / 100.0, 'FM999990.00'), v_o.order_no),
      jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  elsif p_status = 'processing' then
    update public.food_orders set gateway_refund_id = coalesce(p_gateway_refund_id, gateway_refund_id) where id = v_o.id;
  else
    update public.food_orders set
      refund_status = case when refund_attempts >= 5 then 'failed' else 'pending' end,
      refund_error = left(coalesce(p_reason, 'Refund failed'), 500)
     where id = v_o.id
     returning * into v_o;
    if v_o.refund_status = 'failed' then
      perform private.notify_platform_staff('finance.read', 'food', 'food_order.refund_failed', 'Food refund failed',
        v_o.order_no || ': ' || coalesce(p_reason, 'Refund failed'), jsonb_build_object('food_order_id', v_o.id));
    end if;
  end if;
  return jsonb_build_object('result', 'recorded');
end;
$$;

-------------------------------------------------------------------------------
-- Schedule
-------------------------------------------------------------------------------

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    begin
      perform cron.unschedule('chargekaro-food-jobs');
    exception when others then null;
    end;
    perform cron.schedule('chargekaro-food-jobs', '* * * * *', 'select public.run_food_jobs()');
  end if;
exception when others then
  raise notice 'pg_cron schedule skipped: %', sqlerrm;
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function
  private.food_settings(),
  private.restaurant_open_at(uuid, timestamptz),
  private.restaurant_next_open(uuid, timestamptz),
  private.notify_restaurant(uuid, text, text, text, jsonb),
  private.food_booking(uuid),
  private.food_booking_block(public.bookings),
  private.food_restaurant_card(public.restaurants, numeric, numeric, timestamptz),
  private.customer_food_order_json(public.food_orders),
  private.food_assert_orderable(public.bookings, public.restaurants, int),
  private.food_auto_cancel_one(uuid, text),
  private.food_on_booking_change()
from public;

revoke execute on function
  public.food_restaurants_for_booking(uuid),
  public.food_menu_for_booking(uuid, uuid),
  public.create_food_checkout(uuid, uuid, jsonb, text),
  public.get_food_checkout(uuid),
  public.get_my_food_orders(uuid, int),
  public.get_my_food_order(uuid),
  public.prepare_food_payment(uuid, uuid),
  public.record_food_payment_order(uuid, text),
  public.food_payment_owner(text),
  public.record_food_gateway_payment(text, text, bigint, text, text, text),
  public.run_food_jobs(),
  public.claim_food_refunds(int),
  public.record_food_refund_result(uuid, text, text, text)
from public, anon;

grant execute on function
  public.food_restaurants_for_booking(uuid),
  public.food_menu_for_booking(uuid, uuid),
  public.create_food_checkout(uuid, uuid, jsonb, text),
  public.get_food_checkout(uuid),
  public.get_my_food_orders(uuid, int),
  public.get_my_food_order(uuid)
to authenticated;

grant execute on function
  public.get_food_checkout(uuid),
  public.prepare_food_payment(uuid, uuid),
  public.record_food_payment_order(uuid, text),
  public.food_payment_owner(text),
  public.record_food_gateway_payment(text, text, bigint, text, text, text),
  public.run_food_jobs(),
  public.claim_food_refunds(int),
  public.record_food_refund_result(uuid, text, text, text)
to service_role;
