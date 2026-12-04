-- ChargeKaro place QR codes: one per restaurant, station and charger.
-- Run in the Supabase SQL editor. The "link" column is what goes in the QR;
-- the "code" column can also be typed in the app (Scan > Enter code).
select q.kind,
       coalesce(r.name, s.name) as place,
       case when q.kind = 'charger' then coalesce(nullif(p.name, ''), p.code) end as charger,
       q.code,
       'https://chargekaro.in/q/' || q.code as link,
       q.scan_count,
       q.last_scanned_at
  from public.place_qr_codes q
  left join public.restaurants r on r.id = q.restaurant_id
  left join public.stations s on s.id = q.station_id
  left join public.charging_points p on p.id = q.point_id
 where q.active
 order by q.kind, place, charger;

-- Switch off a sticker that was lost or misused (a new one is made the next
-- time someone asks for that place's code):
-- update public.place_qr_codes set active = false where code = 'paste-code-here';
