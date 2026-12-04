-- Dine-in and takeaway food orders, 2026-12-01 (Sairam): anyone who scans a
-- restaurant's QR can order, also without a charging booking.
--  * order_type: 'booking' (food for a charging booking, as before),
--    'dine_in' (with a table) or 'takeaway' (counter QR, no table).
--  * Dine-in / takeaway: cooked straight away (ready = now + longest prep),
--    no platform fee (Sairam: "No fee for dine-in"), restaurant still has
--    10 minutes to accept, full refund on reject / not accepted.
--  * Tables: restaurant_tables + one QR per table (place_qr_codes kind
--    'table'). Admin sets the number of tables and prints the stickers.

-------------------------------------------------------------------------------
-- Tables and columns
-------------------------------------------------------------------------------

create table if not exists public.restaurant_tables (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  label text not null check (char_length(trim(label)) between 1 and 20),
  sort_order int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists restaurant_tables_label_unique on public.restaurant_tables (restaurant_id, lower(label));
alter table public.restaurant_tables enable row level security;
revoke all on public.restaurant_tables from anon, authenticated;

alter table public.food_orders add column if not exists order_type text not null default 'booking';
alter table public.food_orders add column if not exists table_label text;
alter table public.food_orders drop constraint if exists food_orders_order_type_check;
alter table public.food_orders add constraint food_orders_order_type_check check (
  order_type in ('booking', 'dine_in', 'takeaway')
  and (order_type <> 'dine_in' or table_label is not null)
  and (table_label is null or char_length(table_label) <= 20));

alter table public.food_checkouts alter column booking_id drop not null;
alter table public.food_checkouts add column if not exists order_type text not null default 'booking';
alter table public.food_checkouts add column if not exists table_label text;
alter table public.food_checkouts drop constraint if exists food_checkouts_order_type_check;
alter table public.food_checkouts add constraint food_checkouts_order_type_check check (
  order_type in ('booking', 'dine_in', 'takeaway')
  and ((order_type = 'booking') = (booking_id is not null))
  and (order_type <> 'dine_in' or table_label is not null));

alter table public.place_qr_codes add column if not exists table_id uuid references public.restaurant_tables (id) on delete cascade;
alter table public.place_qr_codes drop constraint if exists place_qr_codes_kind_check;
alter table public.place_qr_codes add constraint place_qr_codes_kind_check check (kind in ('restaurant', 'station', 'charger', 'table'));
alter table public.place_qr_codes drop constraint if exists place_qr_codes_target;
alter table public.place_qr_codes add constraint place_qr_codes_target check (
  (kind = 'restaurant' and restaurant_id is not null and station_id is null and point_id is null and table_id is null)
  or (kind = 'table' and restaurant_id is not null and table_id is not null and station_id is null and point_id is null)
  or (kind = 'station' and station_id is not null and restaurant_id is null and point_id is null and table_id is null)
  or (kind = 'charger' and point_id is not null and station_id is not null and restaurant_id is null and table_id is null));
create unique index if not exists place_qr_codes_table_active on public.place_qr_codes (table_id) where active and kind = 'table';

-------------------------------------------------------------------------------
-- Rules
-------------------------------------------------------------------------------

-- Platform fee on dine-in / takeaway orders (none for now).
create or replace function private.food_dine_in_fee()
returns int
language sql
immutable
set search_path = ''
as $$
  select 0;
$$;

-- A guest ordering at the restaurant: it must be verified, taking orders
-- and open now.
create or replace function private.food_assert_dine_in(v_r public.restaurants)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if v_r.status <> 'verified' then
    perform private.raise_error(409, 'restaurant_unavailable', 'This restaurant is not taking orders');
  end if;
  if not v_r.accepting_orders then
    perform private.raise_error(409, 'restaurant_paused', 'This restaurant has paused orders for now');
  end if;
  if not private.restaurant_open_at(v_r.id, now()) then
    perform private.raise_error(409, 'restaurant_closed', 'The restaurant is closed right now');
  end if;
end;
$$;

-- The same checks for any priced cart, with or without a booking.
create or replace function private.food_assert_checkout_orderable(v_c public.food_checkouts)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_r public.restaurants;
begin
  select * into v_r from public.restaurants where id = v_c.restaurant_id;
  if v_c.booking_id is null then
    perform private.food_assert_dine_in(v_r);
  else
    select * into v_b from public.bookings where id = v_c.booking_id;
    perform private.food_assert_orderable(v_b, v_r, v_c.max_prep_minutes);
  end if;
end;
$$;

-------------------------------------------------------------------------------
-- Customer: dine-in / takeaway checkout
-------------------------------------------------------------------------------

create or replace function public.create_dine_in_food_checkout(p_restaurant_id uuid, p_items jsonb, p_table text default null, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_table text := nullif(trim(coalesce(p_table, '')), '');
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
  v_fee int := private.food_dine_in_fee();
  v_c public.food_checkouts;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
begin
  if v_uid is null then
    perform private.raise_error(401, 'not_signed_in');
  end if;
  if not private.rate_limit_hit('food_checkout', v_uid::text, 30, interval '1 hour') then
    perform private.raise_error(429, 'rate_limited', 'Too many tries. Please wait a few minutes.');
  end if;
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  if v_table is not null and not exists (select 1 from public.restaurant_tables t
                                          where t.restaurant_id = v_r.id and t.active and lower(t.label) = lower(v_table)) then
    perform private.raise_error(422, 'unknown_table', 'Pick your table from the list');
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

  perform private.food_assert_dine_in(v_r);

  v_disc_pct := private.restaurant_discount_now(v_r);
  v_disc := round(v_sub * v_disc_pct / 100.0)::int;
  v_gst := round((v_sub - v_disc) * v_r.gst_percent / 100.0)::int;

  -- Only one open dine-in cart per restaurant: an older one is replaced.
  update public.food_checkouts set status = 'expired'
   where booking_id is null and restaurant_id = v_r.id and customer_id = v_uid and status = 'open' and gateway_order_id is null;

  insert into public.food_checkouts (customer_id, booking_id, order_type, table_label, restaurant_id, items, note, ready_by, max_prep_minutes,
                                     food_subtotal_paise, discount_percent, discount_paise, gst_percent, gst_paise,
                                     platform_fee_paise, total_paise, expires_at)
  values (v_uid, null, case when v_table is null then 'takeaway' else 'dine_in' end,
          (select t.label from public.restaurant_tables t where t.restaurant_id = v_r.id and t.active and lower(t.label) = lower(v_table)),
          v_r.id, v_items, v_note, now() + make_interval(mins => v_max_prep), v_max_prep,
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
    'order_type', v_c.order_type,
    'table_label', v_c.table_label,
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
  select * into v_r from public.restaurants where id = v_c.restaurant_id;
  perform private.food_assert_checkout_orderable(v_c);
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
    perform private.food_assert_checkout_orderable(v_c);
  exception when others then
    v_late := 'Paid after the order could be accepted: ' || coalesce(nullif(sqlerrm, ''), 'not orderable');
  end;
  -- The restaurant gets 10 minutes, and never past the time it must start cooking.
  -- Plug-in (walk-in): cooking starts now, so the ready time is set at
  -- payment and the restaurant gets the full 10 minutes to accept.
  if v_c.booking_id is null or v_b.booking_kind = 'walk_in' then
    v_ready := case when v_c.booking_id is null then now() + make_interval(mins => v_c.max_prep_minutes)
                    else private.food_ready_by(v_b, v_c.max_prep_minutes) end;
    v_accept_by := now() + make_interval(mins => (private.food_settings()->>'accept_minutes')::int);
  else
    v_ready := v_c.ready_by;
    v_accept_by := least(now() + make_interval(mins => (private.food_settings()->>'accept_minutes')::int),
                         lower(v_b.period) - make_interval(mins => v_c.max_prep_minutes));
  end if;

  insert into public.food_orders (restaurant_id, booking_id, order_type, table_label, customer_id, status, note, ready_by, accept_by,
                                  food_subtotal_paise, discount_percent, discount_paise, gst_percent, gst_paise,
                                  platform_fee_paise, restaurant_payout_paise, total_paise, checkout_id, gateway_payment_id,
                                  refund_status, closed_at, close_reason)
  values (v_c.restaurant_id, v_c.booking_id, v_c.order_type, v_c.table_label, v_c.customer_id,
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
      case v_o.order_type
        when 'dine_in' then format('Dine-in, %s. Start now: ready by %s. Accept within 10 minutes.', v_o.table_label, to_char(v_o.ready_by at time zone 'Asia/Kolkata', 'HH12:MI AM'))
        when 'takeaway' then format('Takeaway at the counter. Start now: ready by %s. Accept within 10 minutes.', to_char(v_o.ready_by at time zone 'Asia/Kolkata', 'HH12:MI AM'))
        else format('Ready by %s. Accept within 10 minutes.', to_char(v_o.ready_by at time zone 'Asia/Kolkata', 'DD Mon, HH12:MI AM'))
      end,
      jsonb_build_object('food_order_id', v_o.id, 'restaurant_id', v_o.restaurant_id, 'route', '/food'));
    perform private.notify(v_o.customer_id, 'food', 'food_order.placed', 'Food order placed',
      v_r.name || ' · ' || v_o.order_no || ': waiting for the restaurant to accept',
      jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  else
    perform private.notify(v_o.customer_id, 'food', 'food_order.auto_cancelled', 'Food order cancelled, full refund started',
      v_r.name || ' · ' || v_o.order_no || ': ' || case when v_c.booking_id is null then 'the restaurant could not take it any more' else 'it was too late to prepare it for your slot' end,
      jsonb_build_object('food_order_id', v_o.id, 'route', '/food-orders/' || v_o.id::text));
  end if;
  return jsonb_build_object('result', case when v_late is null then 'placed' else 'refund_initiated' end,
                            'food_order_id', v_o.id, 'checkout_id', v_c.id);
end;
$$;


-------------------------------------------------------------------------------
-- Order views: order type and table
-------------------------------------------------------------------------------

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
    'order_type', o.order_type,
    'table_label', o.table_label,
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
                  'station_name', s.name, 'slot_start', lower(b.period), 'slot_end', upper(b.period), 'status', b.status,
                  'kind', b.booking_kind)
                  from public.bookings b join public.stations s on s.id = b.station_id where b.id = o.booking_id),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'name', i.name, 'item_type', i.item_type, 'price_paise', i.price_paise, 'quantity', i.quantity,
                'prep_minutes', i.prep_minutes) order by i.name), '[]'::jsonb)
                from public.food_order_items i where i.order_id = o.id)
  );
$$;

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
    -- Ordering at the restaurant itself (dine-in or takeaway): no platform fee.
    'dine_in_fee_paise', private.food_dine_in_fee(),
    'can_order_here', v_r.accepting_orders and private.restaurant_open_at(v_r.id, now()),
    'tables', (select coalesce(jsonb_agg(t.label order by t.sort_order, t.label), '[]'::jsonb)
                 from public.restaurant_tables t where t.restaurant_id = v_r.id and t.active),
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
-- Table QR codes
-------------------------------------------------------------------------------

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
  elsif p_kind = 'table' then
    select code into v_code from public.place_qr_codes where kind = 'table' and table_id = p_id and active;
    if v_code is null then
      insert into public.place_qr_codes (code, kind, restaurant_id, table_id)
      select private.new_place_qr_code(), 'table', t.restaurant_id, t.id from public.restaurant_tables t where t.id = p_id
      on conflict do nothing returning code into v_code;
    end if;
  else
    perform private.raise_error(422, 'invalid_kind');
  end if;
  if v_code is null then
    -- Lost a race with another insert: read the winner.
    select code into v_code from public.place_qr_codes
     where active and kind = p_kind
       and p_id = case p_kind when 'restaurant' then restaurant_id when 'station' then station_id when 'table' then table_id else point_id end;
  end if;
  return v_code;
end;
$$;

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
  v_table text;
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
  if v_q.kind in ('restaurant', 'table') then
    select r.name, r.status = 'verified' into v_name, v_live from public.restaurants r where r.id = v_q.restaurant_id;
    if v_q.kind = 'table' then
      select t.label, v_live and t.active into v_table, v_live from public.restaurant_tables t where t.id = v_q.table_id;
    end if;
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
    'table', v_table,
    'name', v_name,
    'station_name', v_station_name
  );
end;
$$;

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
    when 'table' then exists (select 1 from public.restaurant_tables t where t.id = p_id
                               and (private.can_view_restaurant(t.restaurant_id) or private.has_platform_permission('restaurants.manage')))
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


-- Admin: the restaurant's tables ("Table 1" .. "Table N"). Raising the
-- number adds tables, lowering it switches the extra ones off (their
-- stickers stop working until the table is added back; the codes are kept). Returns every active table with its QR code.
create or replace function public.admin_set_restaurant_tables(p_restaurant_id uuid, p_count int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.restaurants;
begin
  perform private.require_platform_permission('restaurants.manage');
  if p_count is null or p_count < 0 or p_count > 200 then
    perform private.raise_error(422, 'invalid_count', 'Enter 0 to 200 tables');
  end if;
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if not found then
    perform private.raise_error(404, 'restaurant_not_found');
  end if;
  insert into public.restaurant_tables (restaurant_id, label, sort_order)
  select v_r.id, 'Table ' || n, n from generate_series(1, p_count) n
  on conflict (restaurant_id, lower(label)) do update set active = true, sort_order = excluded.sort_order;
  update public.restaurant_tables set active = false
   where restaurant_id = v_r.id and active and label ~ '^Table [0-9]+$' and substring(label from 7)::int > p_count;
  perform private.ensure_place_qr('table', t.id) from public.restaurant_tables t where t.restaurant_id = v_r.id and t.active;
  perform private.write_audit('restaurant.tables_set', 'restaurants', v_r.id::text, null, jsonb_build_object('count', p_count), null);
  return public.admin_get_restaurant_tables(v_r.id);
end;
$$;

create or replace function public.admin_get_restaurant_tables(p_restaurant_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('restaurants.manage');
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label, 'code', q.code, 'url', 'https://chargekaro.in/q/' || q.code)
                     order by t.sort_order, t.label)
      from public.restaurant_tables t
      left join public.place_qr_codes q on q.table_id = t.id and q.kind = 'table' and q.active
     where t.restaurant_id = p_restaurant_id and t.active), '[]'::jsonb);
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function
  private.food_dine_in_fee(),
  private.food_assert_dine_in(public.restaurants),
  private.food_assert_checkout_orderable(public.food_checkouts)
from public, anon, authenticated;

revoke execute on function public.create_dine_in_food_checkout(uuid, jsonb, text, text) from public, anon;
revoke execute on function public.admin_set_restaurant_tables(uuid, int) from public, anon;
revoke execute on function public.admin_get_restaurant_tables(uuid) from public, anon;
grant execute on function public.create_dine_in_food_checkout(uuid, jsonb, text, text) to authenticated;
grant execute on function public.admin_set_restaurant_tables(uuid, int) to authenticated;
grant execute on function public.admin_get_restaurant_tables(uuid) to authenticated;
