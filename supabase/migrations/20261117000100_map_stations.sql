-- Map tab (2026-11-17): every onboarded station as a pin. Public fields only
-- (no owner, contact or business details); the same stations search shows
-- (active or temporarily closed, business active). Guests may call it.

create or replace function public.map_stations()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id,
           'name', s.name,
           'address_line1', s.address_line1,
           'city', s.city,
           'latitude', s.latitude,
           'longitude', s.longitude,
           'status', s.status,
           'is_demo', b.is_demo
         ) order by s.name), '[]'::jsonb)
    from (select * from public.stations
           where status in ('active', 'temporarily_closed') and latitude is not null and longitude is not null
           order by name
           limit 5000) s
    join public.businesses b on b.id = s.business_id and b.status = 'active';
$$;

revoke all on function public.map_stations() from public;
grant execute on function public.map_stations() to anon, authenticated;
