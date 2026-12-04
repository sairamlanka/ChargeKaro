-- Customer app, 2026-12-01:
--  1. Food for Plug-in (walk-in) charging: a walk-in booking can order food
--     while the car charges. Its food is ready "now + longest prep time"
--     instead of at the slot start.
--  2. ChargeKaro place QR codes: printed stickers on restaurant counters and
--     on chargers. The QR holds only a random code (https://chargekaro.in/q/<code>);
--     the app asks the server what the code points to, so a code can't be
--     guessed or forged and can be revoked by switching it off.
--  3. A restaurant's menu opened from its QR (no booking needed to look),
--     with the caller's bookings that can order there.

-------------------------------------------------------------------------------
-- 1. Food for Plug-in (walk-in) bookings
-------------------------------------------------------------------------------

-- When food for this booking would be ready: the slot start for an advance
-- booking; for walk-in, not before now + the longest prep time.
create or replace function private.food_ready_by(v_b public.bookings, p_prep int default 0)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select case
    when v_b.booking_kind = 'walk_in' then greatest(lower(v_b.period), now() + make_interval(mins => coalesce(p_prep, 0)))
    else lower(v_b.period)
  end;
$$;

-- Why food can't be ordered for this booking now (null = it can).
-- Walk-in: while charging (confirmed / arrived / in progress) with at
-- least 10 minutes of charging left.
create or replace function private.food_booking_block(v_b public.bookings)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when v_b.booking_kind = 'walk_in' then
      case
        when v_b.status not in ('confirmed', 'arrived', 'in_progress') then 'booking_not_confirmed'
        when upper(v_b.period) <= now() + make_interval(mins => (private.food_settings()->>'buffer_minutes')::int) then 'too_late'
        else null
      end
    when v_b.status <> 'confirmed' then 'booking_not_confirmed'
    when lower(v_b.period) <= now() + make_interval(mins => (private.food_settings()->>'buffer_minutes')::int + 5)
      then 'too_late'
    else null
  end;
$$;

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
    'booking_kind', v_b.booking_kind,
    'charging_ends_at', upper(v_b.period),
    'station_name', v_s.name,
    'ready_by', private.food_ready_by(v_b),
    'can_order', v_block is null,
    'block_reason', v_block,
    'radius_m', v_radius,
    'platform_fee_paise', (private.food_settings()->>'platform_fee_paise')::int,
    'buffer_minutes', (private.food_settings()->>'buffer_minutes')::int,
    'restaurants', coalesce((
      select jsonb_agg(c order by (c->>'open_now')::boolean desc, (c->>'distance_m')::numeric)
        from (select private.food_restaurant_card(r, v_s.latitude, v_s.longitude, private.food_ready_by(v_b)) c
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
  return private.food_restaurant_card(v_r, v_s.latitude, v_s.longitude, private.food_ready_by(v_b)) || jsonb_build_object(
    'booking_id', v_b.id,
    'booking_kind', v_b.booking_kind,
    'charging_ends_at', upper(v_b.period),
    'station_name', v_s.name,
    'ready_by', private.food_ready_by(v_b),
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
  if v_b.booking_kind = 'walk_in' then
    -- Plug-in (walk-in): cooked now, ready while the car charges.
    if v_block = 'too_late' or upper(v_b.period) < now() + make_interval(mins => p_max_prep) then
      perform private.raise_error(409, 'too_late',
        format('These items take %s minutes, longer than your charging time left', p_max_prep));
    end if;
  elsif lower(v_b.period) < now() + make_interval(mins => p_max_prep + v_buffer) then
    perform private.raise_error(409, 'too_late',
      format('Order at least %s minutes before your slot for these items', p_max_prep + v_buffer));
  end if;
  if not private.restaurant_open_at(v_r.id, now()) then
    perform private.raise_error(409, 'restaurant_closed', 'The restaurant is closed right now');
  end if;
  if not private.restaurant_open_at(v_r.id, private.food_ready_by(v_b, p_max_prep)) then
    perform private.raise_error(409, 'closed_at_slot', 'The restaurant is closed at your slot time');
  end if;
end;
$$;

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
  values (v_b.customer_id, v_b.id, v_r.id, v_items, v_note, private.food_ready_by(v_b, v_max_prep), v_max_prep,
          v_sub, v_disc_pct, v_disc, v_r.gst_percent, v_gst, v_fee, v_sub - v_disc + v_gst + v_fee,
          now() + make_interval(mins => (private.food_settings()->>'checkout_minutes')::int))
  returning * into v_c;
  return public.get_food_checkout(v_c.id);
end;
$$;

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
  v_ready timestamptz;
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
  -- Plug-in (walk-in): cooking starts now, so the ready time is set at
  -- payment and the restaurant gets the full 10 minutes to accept.
  if v_b.booking_kind = 'walk_in' then
    v_ready := private.food_ready_by(v_b, v_c.max_prep_minutes);
    v_accept_by := now() + make_interval(mins => (private.food_settings()->>'accept_minutes')::int);
  else
    v_ready := v_c.ready_by;
    v_accept_by := least(now() + make_interval(mins => (private.food_settings()->>'accept_minutes')::int),
                         lower(v_b.period) - make_interval(mins => v_c.max_prep_minutes));
  end if;

  insert into public.food_orders (restaurant_id, booking_id, customer_id, status, note, ready_by, accept_by,
                                  food_subtotal_paise, discount_percent, discount_paise, gst_percent, gst_paise,
                                  platform_fee_paise, restaurant_payout_paise, total_paise, checkout_id, gateway_payment_id,
                                  refund_status, closed_at, close_reason)
  values (v_c.restaurant_id, v_c.booking_id, v_c.customer_id,
          case when v_late is null then 'placed' else 'auto_cancelled' end::public.food_order_status,
          v_c.note, v_ready, greatest(v_accept_by, now()),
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
-- 2. Place QR codes
-------------------------------------------------------------------------------

-- One printable code per restaurant, station and charger. kind says what
-- it opens; exactly one target column is set.
create table if not exists public.place_qr_codes (
  code text primary key check (code ~ '^[0-9a-z]{14}$'),
  kind text not null check (kind in ('restaurant', 'station', 'charger')),
  restaurant_id uuid references public.restaurants (id) on delete cascade,
  station_id uuid references public.stations (id) on delete cascade,
  point_id uuid references public.charging_points (id) on delete cascade,
  active boolean not null default true,
  scan_count int not null default 0,
  last_scanned_at timestamptz,
  created_at timestamptz not null default now(),
  constraint place_qr_codes_target check (
    (kind = 'restaurant' and restaurant_id is not null and station_id is null and point_id is null)
    or (kind = 'station' and station_id is not null and restaurant_id is null and point_id is null)
    or (kind = 'charger' and point_id is not null and station_id is not null and restaurant_id is null))
);
-- One active code per place (a reprint after revoking makes a new one).
create unique index if not exists place_qr_codes_restaurant_active on public.place_qr_codes (restaurant_id) where active and kind = 'restaurant';
create unique index if not exists place_qr_codes_station_active on public.place_qr_codes (station_id) where active and kind = 'station';
create unique index if not exists place_qr_codes_point_active on public.place_qr_codes (point_id) where active and kind = 'charger';

-- Read only through the functions below.
alter table public.place_qr_codes enable row level security;
revoke all on public.place_qr_codes from anon, authenticated;

-- 14 characters of 0-9a-z (about 72 bits): not guessable.
create or replace function private.new_place_qr_code()
returns text
language sql
volatile
set search_path = ''
as $$
  select lower(private.random_code(14));
$$;

-- The active code for a place, made on first use.
create or replace function private.ensure_place_qr(p_kind text, p_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text;
  v_station uuid;
begin
  if p_kind = 'restaurant' then
    select code into v_code from public.place_qr_codes where kind = 'restaurant' and restaurant_id = p_id and active;
    if v_code is null then
      insert into public.place_qr_codes (code, kind, restaurant_id) values (private.new_place_qr_code(), 'restaurant', p_id)
      on conflict do nothing returning code into v_code;
    end if;
  elsif p_kind = 'station' then
    select code into v_code from public.place_qr_codes where kind = 'station' and station_id = p_id and active;
    if v_code is null then
      insert into public.place_qr_codes (code, kind, station_id) values (private.new_place_qr_code(), 'station', p_id)
      on conflict do nothing returning code into v_code;
    end if;
  elsif p_kind = 'charger' then
    select code into v_code from public.place_qr_codes where kind = 'charger' and point_id = p_id and active;
    if v_code is null then
      select station_id into v_station from public.charging_points where id = p_id;
      insert into public.place_qr_codes (code, kind, station_id, point_id) values (private.new_place_qr_code(), 'charger', v_station, p_id)
      on conflict do nothing returning code into v_code;
    end if;
  else
    perform private.raise_error(422, 'invalid_kind');
  end if;
  if v_code is null then
    -- Lost a race with another insert: read the winner.
    select code into v_code from public.place_qr_codes
     where active and kind = p_kind
       and p_id = case p_kind when 'restaurant' then restaurant_id when 'station' then station_id else point_id end;
  end if;
  return v_code;
end;
$$;

-- New restaurants, stations and chargers get a code straight away.
create or replace function private.place_qr_on_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.ensure_place_qr(tg_argv[0], new.id);
  return new;
end;
$$;

drop trigger if exists restaurants_place_qr on public.restaurants;
create trigger restaurants_place_qr after insert on public.restaurants
  for each row execute function private.place_qr_on_insert('restaurant');
drop trigger if exists stations_place_qr on public.stations;
create trigger stations_place_qr after insert on public.stations
  for each row execute function private.place_qr_on_insert('station');
drop trigger if exists charging_points_place_qr on public.charging_points;
create trigger charging_points_place_qr after insert on public.charging_points
  for each row execute function private.place_qr_on_insert('charger');

-- Existing places.
select private.ensure_place_qr('restaurant', id) from public.restaurants;
select private.ensure_place_qr('station', id) from public.stations;
select private.ensure_place_qr('charger', id) from public.charging_points where archived_at is null;

-- What a scanned code opens. Anyone may ask (guests can look at a menu or a
-- charger). Unknown, switched-off and not-live places all answer 404
-- qr_not_found, so a scan never tells more than "not a live ChargeKaro place".
create or replace function public.resolve_place_qr(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_q public.place_qr_codes;
  v_code text := lower(trim(coalesce(p_code, '')));
  v_name text;
  v_station_name text;
  v_live boolean;
begin
  if v_code !~ '^[0-9a-z]{14}$' then
    perform private.raise_error(404, 'qr_not_found', 'This QR code is not a ChargeKaro code');
  end if;
  if (select auth.uid()) is not null
     and not private.rate_limit_hit('place_qr', (select auth.uid())::text, 120, interval '1 hour') then
    perform private.raise_error(429, 'rate_limited', 'Too many scans. Please wait a few minutes.');
  end if;
  select * into v_q from public.place_qr_codes where code = v_code and active;
  if not found then
    perform private.raise_error(404, 'qr_not_found', 'This QR code is not a ChargeKaro code');
  end if;
  if v_q.kind = 'restaurant' then
    select r.name, r.status = 'verified' into v_name, v_live from public.restaurants r where r.id = v_q.restaurant_id;
  else
    select s.name, s.status = 'active' into v_station_name, v_live from public.stations s where s.id = v_q.station_id;
    if v_q.kind = 'charger' then
      select coalesce(nullif(p.name, ''), p.code), v_live and p.archived_at is null into v_name, v_live
        from public.charging_points p where p.id = v_q.point_id;
    else
      v_name := v_station_name;
    end if;
  end if;
  if not coalesce(v_live, false) then
    perform private.raise_error(404, 'qr_not_found', 'This place is not on ChargeKaro right now');
  end if;
  update public.place_qr_codes set scan_count = scan_count + 1, last_scanned_at = now() where code = v_q.code;
  return jsonb_build_object(
    'kind', v_q.kind,
    'restaurant_id', v_q.restaurant_id,
    'station_id', v_q.station_id,
    'point_id', v_q.point_id,
    'name', v_name,
    'station_name', v_station_name
  );
end;
$$;

-- Admin (restaurants.manage or stations) and the place's own business:
-- the code to print. Business members see only their own places.
create or replace function public.get_place_qr(p_kind text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ok boolean;
  v_code text;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_signed_in');
  end if;
  v_ok := case p_kind
    when 'restaurant' then private.can_view_restaurant(p_id) or private.has_platform_permission('restaurants.manage')
    when 'station' then private.is_platform_staff()
      or exists (select 1 from public.stations s where s.id = p_id and private.is_business_member(s.business_id))
    when 'charger' then private.is_platform_staff()
      or exists (select 1 from public.charging_points p join public.stations s on s.id = p.station_id
                  where p.id = p_id and private.is_business_member(s.business_id))
    else false
  end;
  if not coalesce(v_ok, false) then
    perform private.raise_error(404, 'not_found');
  end if;
  v_code := private.ensure_place_qr(p_kind, p_id);
  return jsonb_build_object('kind', p_kind, 'code', v_code, 'url', 'https://chargekaro.in/q/' || v_code);
end;
$$;

-------------------------------------------------------------------------------
-- 3. Menu from a restaurant's QR
-------------------------------------------------------------------------------

-- The menu of a verified restaurant, plus (for a signed-in customer) the
-- bookings that can order from it now: charging at a station within 1 km.
create or replace function public.food_menu_for_restaurant(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
  v_uid uuid := (select auth.uid());
  v_radius int := (private.food_settings()->>'radius_m')::int;
begin
  select * into v_r from public.restaurants where id = p_restaurant_id and status = 'verified';
  if not found then
    perform private.raise_error(404, 'restaurant_not_found', 'This restaurant is not on ChargeKaro right now');
  end if;
  return private.food_restaurant_card(v_r, v_r.latitude, v_r.longitude, now()) || jsonb_build_object(
    'platform_fee_paise', (private.food_settings()->>'platform_fee_paise')::int,
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.sort_order, c.name), '[]'::jsonb)
                     from public.menu_categories c
                    where c.restaurant_id = v_r.id
                      and exists (select 1 from public.menu_items i where i.category_id = c.id and i.archived_at is null)),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', i.id, 'category_id', i.category_id, 'name', i.name, 'description', i.description,
                'price_paise', i.price_paise, 'item_type', i.item_type, 'prep_minutes', i.prep_minutes,
                'photo_path', i.photo_path, 'is_available', i.is_available)
                order by i.sort_order, i.name), '[]'::jsonb)
                from public.menu_items i where i.restaurant_id = v_r.id and i.archived_at is null),
    'bookings', case when v_uid is null then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', b.id, 'reference', b.reference, 'station_name', s.name, 'kind', b.booking_kind,
               'start_at', lower(b.period), 'end_at', upper(b.period),
               'ready_by', private.food_ready_by(b))
               order by lower(b.period))
        from public.bookings b
        join public.stations s on s.id = b.station_id
       where b.customer_id = v_uid
         and b.status in ('confirmed', 'arrived', 'in_progress')
         and upper(b.period) > now()
         and lower(b.period) < now() + interval '2 days'
         and private.food_booking_block(b) is null
         and v_r.latitude is not null
         and private.restaurant_distance_m(s.latitude, s.longitude, v_r.latitude, v_r.longitude) <= v_radius), '[]'::jsonb) end
  );
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function
  private.food_ready_by(public.bookings, int),
  private.new_place_qr_code(),
  private.ensure_place_qr(text, uuid),
  private.place_qr_on_insert()
from public, anon, authenticated;

revoke execute on function public.get_place_qr(text, uuid) from public, anon;
grant execute on function public.resolve_place_qr(text) to anon, authenticated;
grant execute on function public.get_place_qr(text, uuid) to authenticated;
grant execute on function public.food_menu_for_restaurant(uuid) to anon, authenticated;
