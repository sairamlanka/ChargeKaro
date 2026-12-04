-- Car list for the slot length suggestion.
--
-- When a customer opens a station, the app asks which car they drive, the
-- battery % now and the % they want, and suggests how long to book. The
-- suggestion needs each car's battery size and how fast it charges on AC
-- and on DC. There is no reliable free source for Indian EVs, so ChargeKaro
-- keeps its own list: seeded below with popular 4-wheelers (each variant
-- separately, because batteries differ) and edited by platform staff in the
-- Admin app. A car missing from the list can be entered by hand in the app
-- ("Other"); that stays on the customer's phone.
--
-- dc_kw is the car's peak DC power (shown to customers). dc_avg_kw is its
-- average over a 20 -> 80% fast charge, worked out from the maker's
-- published fast-charge time: cars hold their peak only briefly, so the
-- suggestion uses the average. Seed values are approximate public figures.

create table public.ev_models (
  id uuid primary key default gen_random_uuid(),
  brand text not null check (char_length(trim(brand)) between 1 and 40),
  model text not null check (char_length(trim(model)) between 1 and 60),
  variant text check (variant is null or char_length(trim(variant)) between 1 and 60),
  battery_kwh numeric(6, 2) not null check (battery_kwh between 2 and 250),
  ac_kw numeric(5, 2) not null check (ac_kw > 0 and ac_kw <= 50),
  dc_kw numeric(6, 2) check (dc_kw is null or (dc_kw > 0 and dc_kw <= 500)),
  dc_avg_kw numeric(6, 2) check (dc_avg_kw is null or (dc_avg_kw > 0 and dc_avg_kw <= 500)),
  connector text not null default 'ccs2' references public.connector_catalog (code),
  sort_order int not null default 100,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (dc_avg_kw is null or (dc_kw is not null and dc_avg_kw <= dc_kw))
);
create unique index ev_models_name_key on public.ev_models (lower(brand), lower(model), lower(coalesce(variant, '')));

comment on table public.ev_models is
  'Cars customers pick to get a suggested slot length. Edited by platform staff (vehicles.manage).';

alter table public.ev_models enable row level security;
-- Readable before sign-in: the station popup works for guests too.
create policy ev_models_select on public.ev_models for select to anon, authenticated
  using (is_active or private.has_platform_permission('vehicles.manage'));
grant select on public.ev_models to anon, authenticated;

insert into public.platform_permissions (code, description) values
  ('vehicles.manage', 'Add and edit cars in the list customers pick from for slot suggestions')
on conflict do nothing;
insert into public.platform_role_permissions (role, permission) values ('admin', 'vehicles.manage')
on conflict do nothing;

insert into public.ev_models (brand, model, variant, battery_kwh, ac_kw, dc_kw, dc_avg_kw, connector, sort_order) values
  ('Tata', 'Tiago.ev', 'Medium Range', 19.2, 3.3, 25, 17, 'ccs2', 10),
  ('Tata', 'Tiago.ev', 'Long Range', 24, 7.2, 25, 17, 'ccs2', 11),
  ('Tata', 'Tigor.ev', null, 26, 7.2, 25, 18, 'ccs2', 12),
  ('Tata', 'Punch.ev', 'Medium Range', 25, 7.2, 50, 25, 'ccs2', 13),
  ('Tata', 'Punch.ev', 'Long Range', 35, 7.2, 50, 25, 'ccs2', 14),
  ('Tata', 'Nexon.ev', 'Medium Range (30 kWh)', 30, 7.2, 50, 25, 'ccs2', 15),
  ('Tata', 'Nexon.ev', '45 kWh', 45, 7.2, 60, 45, 'ccs2', 16),
  ('Tata', 'Nexon EV Max', 'Long Range (40.5 kWh)', 40.5, 7.2, 50, 26, 'ccs2', 17),
  ('Tata', 'Curvv.ev', '45 kWh', 45, 7.2, 70, 45, 'ccs2', 18),
  ('Tata', 'Curvv.ev', '55 kWh', 55, 7.2, 70, 50, 'ccs2', 19),
  ('Tata', 'Harrier.ev', '65 kWh', 65, 7.2, 120, 60, 'ccs2', 20),
  ('Tata', 'Harrier.ev', '75 kWh', 75, 7.2, 120, 65, 'ccs2', 21),
  ('MG', 'Comet EV', null, 17.3, 3.3, null, null, 'type2_ac', 30),
  ('MG', 'Windsor EV', '38 kWh', 38, 7.4, 45, 33, 'ccs2', 31),
  ('MG', 'Windsor EV', 'Pro (52.9 kWh)', 52.9, 7.4, 60, 45, 'ccs2', 32),
  ('MG', 'ZS EV', null, 50.3, 7.4, 76, 45, 'ccs2', 33),
  ('Mahindra', 'XUV400', 'EC (34.5 kWh)', 34.5, 3.3, 50, 30, 'ccs2', 40),
  ('Mahindra', 'XUV400', 'EL (39.4 kWh)', 39.4, 7.2, 50, 35, 'ccs2', 41),
  ('Mahindra', 'BE 6', '59 kWh', 59, 11, 140, 90, 'ccs2', 42),
  ('Mahindra', 'BE 6', '79 kWh', 79, 11, 175, 100, 'ccs2', 43),
  ('Mahindra', 'XEV 9e', '59 kWh', 59, 11, 140, 90, 'ccs2', 44),
  ('Mahindra', 'XEV 9e', '79 kWh', 79, 11, 175, 100, 'ccs2', 45),
  ('Hyundai', 'Creta Electric', '42 kWh', 42, 11, 50, 30, 'ccs2', 50),
  ('Hyundai', 'Creta Electric', 'Long Range (51.4 kWh)', 51.4, 11, 50, 37, 'ccs2', 51),
  ('Hyundai', 'Ioniq 5', null, 72.6, 11, 150, 120, 'ccs2', 52),
  ('Kia', 'EV6', null, 84, 11, 240, 150, 'ccs2', 55),
  ('BYD', 'Atto 3', '49.9 kWh', 49.9, 7, 70, 50, 'ccs2', 60),
  ('BYD', 'Atto 3', '60.5 kWh', 60.5, 7, 80, 55, 'ccs2', 61),
  ('BYD', 'Seal', '61.4 kWh', 61.4, 7, 110, 80, 'ccs2', 62),
  ('BYD', 'Seal', '82.5 kWh', 82.5, 7, 150, 100, 'ccs2', 63),
  ('BYD', 'eMAX 7', '55.4 kWh', 55.4, 7, 89, 60, 'ccs2', 64),
  ('BYD', 'eMAX 7', '71.8 kWh', 71.8, 7, 115, 75, 'ccs2', 65),
  ('Citroen', 'eC3', null, 29.2, 3.3, 50, 30, 'ccs2', 70),
  ('Maruti Suzuki', 'e Vitara', '49 kWh', 49, 11, 70, 50, 'ccs2', 75),
  ('Maruti Suzuki', 'e Vitara', '61 kWh', 61, 11, 70, 55, 'ccs2', 76),
  ('Tesla', 'Model Y', 'Rear-Wheel Drive', 60, 11, 175, 100, 'ccs2', 80)
on conflict do nothing;

-- Active cars in display order; staff can ask for switched-off ones too.
create or replace function public.list_ev_models(p_include_inactive boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', m.id, 'brand', m.brand, 'model', m.model, 'variant', m.variant,
           'battery_kwh', m.battery_kwh, 'ac_kw', m.ac_kw, 'dc_kw', m.dc_kw, 'dc_avg_kw', m.dc_avg_kw,
           'connector', m.connector, 'sort_order', m.sort_order, 'is_active', m.is_active)
         order by m.sort_order, m.brand, m.model, m.variant nulls first), '[]'::jsonb)
  from public.ev_models m
  where m.is_active or (p_include_inactive and private.has_platform_permission('vehicles.manage'));
$$;

-- Staff add a car (p_id null) or change one. Returns its id.
create or replace function public.save_ev_model(
  p_id uuid,
  p_brand text,
  p_model text,
  p_variant text,
  p_battery_kwh numeric,
  p_ac_kw numeric,
  p_dc_kw numeric default null,
  p_dc_avg_kw numeric default null,
  p_connector text default 'ccs2',
  p_is_active boolean default true,
  p_sort_order int default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before public.ev_models;
  v_id uuid := p_id;
  v_brand text := nullif(regexp_replace(trim(coalesce(p_brand, '')), '\s+', ' ', 'g'), '');
  v_model text := nullif(regexp_replace(trim(coalesce(p_model, '')), '\s+', ' ', 'g'), '');
  v_variant text := nullif(regexp_replace(trim(coalesce(p_variant, '')), '\s+', ' ', 'g'), '');
begin
  perform private.require_platform_permission('vehicles.manage');
  if v_brand is null or v_model is null then
    perform private.raise_error(422, 'ev_model_name_invalid', 'Brand and model are required');
  end if;
  if p_battery_kwh is null or p_battery_kwh not between 2 and 250 then
    perform private.raise_error(422, 'ev_model_battery_invalid', 'Battery size must be between 2 and 250 kWh');
  end if;
  if p_ac_kw is null or p_ac_kw <= 0 or p_ac_kw > 50 then
    perform private.raise_error(422, 'ev_model_ac_invalid', 'AC charging speed must be between 0 and 50 kW');
  end if;
  if (p_dc_kw is not null and (p_dc_kw <= 0 or p_dc_kw > 500))
     or (p_dc_avg_kw is not null and (p_dc_kw is null or p_dc_avg_kw <= 0 or p_dc_avg_kw > p_dc_kw)) then
    perform private.raise_error(422, 'ev_model_dc_invalid', 'DC average must be above 0 and not above the DC peak');
  end if;
  if not exists (select 1 from public.connector_catalog where code = coalesce(p_connector, 'ccs2')) then
    perform private.raise_error(422, 'ev_model_connector_invalid', 'Unknown connector');
  end if;
  if exists (select 1 from public.ev_models
              where lower(brand) = lower(v_brand) and lower(model) = lower(v_model)
                and lower(coalesce(variant, '')) = lower(coalesce(v_variant, ''))
                and id is distinct from p_id) then
    perform private.raise_error(409, 'ev_model_exists', 'This car is already in the list');
  end if;

  if p_id is null then
    insert into public.ev_models (brand, model, variant, battery_kwh, ac_kw, dc_kw, dc_avg_kw, connector, is_active, sort_order)
    values (v_brand, v_model, v_variant, p_battery_kwh, p_ac_kw, p_dc_kw, p_dc_avg_kw, coalesce(p_connector, 'ccs2'),
            coalesce(p_is_active, true), coalesce(p_sort_order, 100))
    returning id into v_id;
  else
    select * into v_before from public.ev_models where id = p_id for update;
    if not found then
      perform private.raise_error(404, 'ev_model_not_found');
    end if;
    update public.ev_models
       set brand = v_brand, model = v_model, variant = v_variant, battery_kwh = p_battery_kwh, ac_kw = p_ac_kw,
           dc_kw = p_dc_kw, dc_avg_kw = p_dc_avg_kw, connector = coalesce(p_connector, 'ccs2'),
           is_active = coalesce(p_is_active, true), sort_order = coalesce(p_sort_order, sort_order), updated_at = now()
     where id = p_id;
  end if;
  perform private.write_audit(case when p_id is null then 'ev_model.create' else 'ev_model.update' end,
    'ev_models', v_id::text, case when p_id is null then null else to_jsonb(v_before) end,
    (select to_jsonb(m) from public.ev_models m where m.id = v_id), null);
  return v_id;
end;
$$;

revoke execute on function public.list_ev_models(boolean) from public;
grant execute on function public.list_ev_models(boolean) to anon, authenticated;
revoke execute on function public.save_ev_model(uuid, text, text, text, numeric, numeric, numeric, numeric, text, boolean, int)
  from public, anon;
grant execute on function public.save_ev_model(uuid, text, text, text, numeric, numeric, numeric, numeric, text, boolean, int)
  to authenticated;
