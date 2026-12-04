-- Partner requests from the marketing website (chargekaroo.netlify.app).
--
-- A station owner fills the "Get in touch with us" form. The website saves the
-- request here FIRST (public.submit_partner_request, callable without login),
-- then emails it to chargekaroo@gmail.com. So a request is never lost if the
-- email service fails.
--
-- Admin panel: "Partner requests" page, for staff with applications.review
-- (the people who already review business applications). They see every
-- request, mark it contacted / joined / not interested, and keep notes.
--
-- Abuse limits on the public function: 5 requests per phone per day,
-- 10 per IP address per hour, 300 in total per hour.
-- Safe to re-run.

create table if not exists public.partner_requests (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique default ('PR' || private.random_code(6)),
  name text not null check (char_length(name) between 2 and 80),
  phone text not null check (phone ~ '^\+?[0-9]{10,13}$'),
  email text check (email is null or (char_length(email) <= 120 and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  station_name text not null check (char_length(station_name) between 2 and 120),
  city text not null check (char_length(city) between 2 and 80),
  business_type text not null default 'Charging station' check (char_length(business_type) <= 60),
  chargers int check (chargers is null or chargers between 0 and 1000),
  message text check (message is null or char_length(message) <= 2000),
  source text not null default 'website',
  status text not null default 'new' check (status in ('new', 'contacted', 'joined', 'not_interested')),
  notes text check (notes is null or char_length(notes) <= 2000),
  handled_by uuid references public.profiles (id) on delete set null,
  handled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists partner_requests_recent_idx on public.partner_requests (created_at desc);
create index if not exists partner_requests_status_idx on public.partner_requests (status, created_at desc);

drop trigger if exists partner_requests_updated_at on public.partner_requests;
create trigger partner_requests_updated_at before update on public.partner_requests
  for each row execute function private.set_updated_at();

comment on table public.partner_requests is
  'Partner requests from the website form. Written only by submit_partner_request / update_partner_request; read by staff with applications.review.';

alter table public.partner_requests enable row level security;

drop policy if exists partner_requests_select on public.partner_requests;
create policy partner_requests_select on public.partner_requests for select to authenticated using (
  private.has_platform_permission('applications.review')
);

revoke all on public.partner_requests from anon, authenticated;
grant select on public.partner_requests to authenticated;
grant all on public.partner_requests to service_role;

-- Public: called by the website without login. Returns the request reference.
create or replace function public.submit_partner_request(
  p_name text,
  p_phone text,
  p_station text,
  p_city text,
  p_email text default null,
  p_type text default null,
  p_chargers text default null,
  p_message text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
  v_chargers int;
  v_ip text;
  v_ref text;
begin
  if char_length(trim(coalesce(p_name, ''))) < 2 or char_length(trim(coalesce(p_station, ''))) < 2
     or char_length(trim(coalesce(p_city, ''))) < 2 then
    perform private.raise_error(400, 'missing_details', 'Name, station name and city are required');
  end if;
  if v_phone !~ '^\+?[0-9]{10,13}$' then
    perform private.raise_error(400, 'invalid_phone', 'Enter a valid phone number');
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    v_email := null;
  end if;
  v_chargers := case when coalesce(p_chargers, '') ~ '^[0-9]{1,4}$' then least(p_chargers::int, 1000) end;

  begin
    v_ip := split_part(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ',', 1);
  exception when others then
    v_ip := null;
  end;

  if not private.rate_limit_hit('partner_request_phone', right(v_phone, 10), 5, interval '1 day')
     or not private.rate_limit_hit('partner_request_ip', v_ip, 10, interval '1 hour')
     or not private.rate_limit_hit('partner_request_all', 'all', 300, interval '1 hour') then
    perform private.raise_error(429, 'too_many_requests', 'Too many requests. Please call or email us instead.');
  end if;

  insert into public.partner_requests (name, phone, email, station_name, city, business_type, chargers, message)
  values (left(trim(p_name), 80), v_phone, v_email, left(trim(p_station), 120), left(trim(p_city), 80),
          left(coalesce(nullif(trim(p_type), ''), 'Charging station'), 60), v_chargers,
          nullif(left(trim(coalesce(p_message, '')), 2000), ''))
  returning reference into v_ref;
  return v_ref;
end;
$$;

-- Staff: change status and notes.
create or replace function public.update_partner_request(p_id uuid, p_status text, p_notes text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('applications.review');
  if p_status not in ('new', 'contacted', 'joined', 'not_interested') then
    perform private.raise_error(400, 'invalid_status');
  end if;
  update public.partner_requests
     set status = p_status,
         notes = nullif(left(trim(coalesce(p_notes, '')), 2000), ''),
         handled_by = (select auth.uid()),
         handled_at = now()
   where id = p_id;
  if not found then
    perform private.raise_error(404, 'request_not_found');
  end if;
end;
$$;

revoke all on function public.submit_partner_request(text, text, text, text, text, text, text, text) from public;
grant execute on function public.submit_partner_request(text, text, text, text, text, text, text, text) to anon, authenticated;
revoke all on function public.update_partner_request(uuid, text, text) from public, anon;
grant execute on function public.update_partner_request(uuid, text, text) to authenticated;
