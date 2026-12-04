-- DEMO DATA for testing food pre-orders. Run once in the Supabase SQL editor
-- (Dashboard > SQL Editor > New query > paste > Run). Safe to run again: it
-- removes its own demo restaurants first.
--
-- Creates two verified restaurants next to one approved station of the
-- business owned by owner@demo-ev.local. Set v_station_name below to pick the
-- station you will book (part of its name is enough); left empty, the first
-- approved station is used. Change v_email to use another owner.
--   Annapurna Tiffin     about 200 m away, veg, 10% ChargeKaro discount
--   Spice Route Kitchen  about 600 m away, veg + egg + non-veg, no discount
-- Both open 06:00 to 23:30 every day, with menus, documents and UPI payout.
--
-- To remove later:
--   delete from public.restaurants where name in ('Annapurna Tiffin', 'Spice Route Kitchen') and description like '[demo]%';
-- (only works while they have no food orders)

do $$
declare
  v_email text := 'sairamlanka8458@gmail.com';
  v_station_name text := '';   -- for example 'HITEC City'
  v_owner uuid;
  v_business uuid;
  v_station public.stations;
  v_r uuid;
  v_cat uuid;
  v_name text;
  v_lat numeric;
  v_lng numeric;
  v_disc numeric;
  v_cuisine text;
  v_menu jsonb;
  c jsonb;
  i jsonb;
  d int;
begin
  select id into v_owner from auth.users where lower(email) = lower(v_email);
  if v_owner is null then
    raise exception 'No login % found. Change v_email at the top of the script.', v_email;
  end if;
  select m.business_id into v_business
    from public.business_members m
   where m.user_id = v_owner and m.role = 'owner' and m.status = 'active'
   order by m.created_at limit 1;
  if v_business is null then
    raise exception '% is not a business owner', v_email;
  end if;
  select * into v_station from public.stations
   where business_id = v_business and status = 'active'
     and (coalesce(v_station_name, '') = '' or name ilike '%' || v_station_name || '%')
   order by created_at limit 1;
  if not found then
    raise exception 'No approved (active) station of % matches "%"', v_email, v_station_name;
  end if;

  -- Remove earlier demo restaurants (and their menus) of this business.
  delete from public.restaurants
   where business_id = v_business and description like '[demo]%'
     and not exists (select 1 from public.food_orders o where o.restaurant_id = restaurants.id);

  -- The business now also offers food.
  update public.businesses
     set capabilities = (select array_agg(distinct x order by x) from unnest(coalesce(capabilities, '{charging}') || '{restaurant}'::text[]) x)
   where id = v_business;

  for d in 1..2 loop
    if d = 1 then
      v_name := 'Annapurna Tiffin'; v_cuisine := 'South Indian tiffins'; v_disc := 10;
      v_lat := v_station.latitude + 0.0018; v_lng := v_station.longitude;            -- ~200 m north
      v_menu := '[
        {"cat": "Breakfast", "items": [
          {"name": "Idli (2 pcs)", "price": 6000, "type": "veg", "prep": 10, "desc": "Soft steamed idli with sambar and chutney"},
          {"name": "Masala Dosa", "price": 9000, "type": "veg", "prep": 15, "desc": "Crispy dosa with potato masala"},
          {"name": "Medu Vada (2 pcs)", "price": 5000, "type": "veg", "prep": 10, "desc": null},
          {"name": "Pesarattu Upma", "price": 11000, "type": "veg", "prep": 20, "desc": "Andhra style green gram dosa with upma"}]},
        {"cat": "Drinks", "items": [
          {"name": "Filter Coffee", "price": 3000, "type": "veg", "prep": 5, "desc": null},
          {"name": "Masala Chai", "price": 2500, "type": "veg", "prep": 5, "desc": null}]}
      ]';
    else
      v_name := 'Spice Route Kitchen'; v_cuisine := 'Biryani, North Indian'; v_disc := 0;
      v_lat := v_station.latitude; v_lng := v_station.longitude + 0.0056;            -- ~600 m east
      v_menu := '[
        {"cat": "Biryani", "items": [
          {"name": "Veg Dum Biryani", "price": 18000, "type": "veg", "prep": 25, "desc": null},
          {"name": "Egg Biryani", "price": 20000, "type": "egg", "prep": 25, "desc": null},
          {"name": "Chicken Dum Biryani", "price": 26000, "type": "non_veg", "prep": 30, "desc": "Hyderabadi style, with raita"}]},
        {"cat": "Quick bites", "items": [
          {"name": "Paneer Tikka Roll", "price": 14000, "type": "veg", "prep": 15, "desc": null},
          {"name": "Chicken 65", "price": 22000, "type": "non_veg", "prep": 20, "desc": null},
          {"name": "Sweet Lassi", "price": 8000, "type": "veg", "prep": 5, "desc": null}]}
      ]';
    end if;

    insert into public.restaurants (business_id, name, cuisine, description, contact_phone, address_line1, city, district, state,
                                    postal_code, latitude, longitude, fssai_number, gst_percent, accepting_orders, created_by)
    values (v_business, v_name, v_cuisine, '[demo] Test restaurant for food pre-orders', '+919876543210',
            'Near ' || v_station.name, v_station.city, v_station.district, v_station.state, v_station.postal_code,
            round(v_lat, 6), round(v_lng, 6), lpad((10000000000000 + d)::text, 14, '1'), 5, true, v_owner)
    returning id into v_r;

    insert into public.restaurant_hours (restaurant_id, weekday, opens_at, closes_at)
    select v_r, w, '06:00', '23:30' from generate_series(0, 6) w;

    insert into public.restaurant_documents (restaurant_id, doc_type, storage_bucket, storage_path, file_name, review_status, uploaded_by)
    values (v_r, 'fssai_certificate', 'restaurant-documents', v_business || '/' || v_r || '/demo-fssai.pdf', 'fssai.pdf', 'approved', v_owner),
           (v_r, 'shop_photo', 'restaurant-media', v_business || '/' || v_r || '/demo-shop.jpg', 'shop.jpg', 'approved', v_owner),
           (v_r, 'kitchen_photo', 'restaurant-documents', v_business || '/' || v_r || '/demo-kitchen.jpg', 'kitchen.jpg', 'approved', v_owner);

    insert into public.restaurant_payout_accounts (restaurant_id, method, account_holder, upi_id, updated_by)
    values (v_r, 'upi', v_name, case when d = 1 then 'annapurna@okaxis' else 'spiceroute@okicici' end, v_owner);

    for c in select * from jsonb_array_elements(v_menu) loop
      insert into public.menu_categories (restaurant_id, name, sort_order)
      values (v_r, c->>'cat', 0) returning id into v_cat;
      for i in select * from jsonb_array_elements(c->'items') loop
        insert into public.menu_items (restaurant_id, category_id, name, description, price_paise, item_type, prep_minutes)
        values (v_r, v_cat, i->>'name', i->>'desc', (i->>'price')::int, (i->>'type')::public.food_item_type, (i->>'prep')::int);
      end loop;
    end loop;

    -- Live for customers: verified, with the admin discount.
    update public.restaurants
       set status = 'verified', submitted_at = now(), verified_at = now(), status_changed_at = now(),
           customer_discount_percent = v_disc,
           discount_note = case when v_disc > 0 then 'Demo launch offer' end,
           discount_updated_at = case when v_disc > 0 then now() end
     where id = v_r;
    raise notice 'Created % near % (score %)', v_name, v_station.name,
      (select private.restaurant_completion(r) ->> 'score' from public.restaurants r where r.id = v_r);
  end loop;
end;
$$;

-- Check: the demo restaurants and the station(s) they are near (within 1 km).
select r.name, r.status, r.customer_discount_percent as discount_pct,
       round(private.restaurant_distance_m(s.latitude, s.longitude, r.latitude, r.longitude)) as metres_from_station,
       s.name as station,
       (select count(*) from public.menu_items i where i.restaurant_id = r.id) as items
  from public.restaurants r
  join public.stations s on s.business_id = r.business_id and s.status = 'active'
 where r.description like '[demo]%'
   and private.restaurant_distance_m(s.latitude, s.longitude, r.latitude, r.longitude) <= 1000
 order by r.name;
