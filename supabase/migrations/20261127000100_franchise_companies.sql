-- Company owners (franchisor brands) above station businesses (2026-11-27).
--
-- A company (brand, e.g. "GoEV") gives franchises to many station owners.
-- Each franchise is an existing business (its owner keeps full control of
-- stations, prices, team and bookings). The company owner gets a read-only,
-- brand-wide view: bookings, revenue, units (kWh) and per-franchise /
-- per-station breakdowns.
--
-- Flow:
--   1. A signed-in user creates a company in the Business app
--      (create_company). It starts as pending_verification.
--   2. A platform admin approves it (admin_set_company_status, needs
--      businesses.manage). Admins can also suspend / deactivate.
--   3. Franchises are linked in one of two ways:
--        a. the company sends a link request to the franchise owner's email
--           (request_franchise_link); the owner accepts in the Business app
--           (respond_franchise_link). The franchise's data is shared only
--           after the owner accepts.
--        b. a platform admin links a business directly (admin_link_business),
--           for agreements made outside the app.
--      A business belongs to at most one company. The company or an admin
--      can remove a franchise (unlink).
--   4. get_company_report gives the dashboard numbers. Revenue and units only
--      count prepaid charging paid in the app (ledger charging_collected and
--      charging_refunded); charging paid at the station is not recorded.
--
-- Company owner rights need MFA, like business owner rights.
--
-- Safe to re-run.

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

do $$
begin
  if not exists (select 1 from pg_type where typname = 'company_status' and typnamespace = 'public'::regnamespace) then
    create type public.company_status as enum ('pending_verification', 'active', 'suspended', 'deactivated');
  end if;
end;
$$;

create table if not exists public.companies (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles (id) on delete restrict,
  brand_name text not null check (char_length(trim(brand_name)) between 2 and 80),
  legal_name text not null check (char_length(trim(legal_name)) between 2 and 160),
  owner_full_name text not null check (char_length(trim(owner_full_name)) between 2 and 120),
  contact_phone text not null check (contact_phone ~ '^\+[1-9][0-9]{7,14}$'),
  contact_email text not null check (contact_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  gstin text check (gstin is null or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'),
  website text check (website is null or char_length(website) <= 200),
  city text check (city is null or char_length(trim(city)) between 2 and 80),
  state text check (state is null or char_length(trim(state)) between 2 and 80),
  status public.company_status not null default 'pending_verification',
  status_reason text check (status_reason is null or char_length(status_reason) <= 500),
  status_changed_at timestamptz,
  status_changed_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  archived_at timestamptz
);

-- One company per owner login; brand names are unique (case-insensitive).
create unique index if not exists companies_owner_unique on public.companies (owner_id) where archived_at is null;
create unique index if not exists companies_brand_unique on public.companies (lower(trim(brand_name))) where archived_at is null;
create unique index if not exists companies_gstin_unique on public.companies (gstin) where gstin is not null and archived_at is null;
create index if not exists companies_status_idx on public.companies (status);

drop trigger if exists companies_updated_at on public.companies;
create trigger companies_updated_at before update on public.companies
  for each row execute function private.set_updated_at();
drop trigger if exists companies_audit on public.companies;
create trigger companies_audit after insert or update or delete on public.companies
  for each row execute function private.audit_row_change();

alter table public.companies enable row level security;
revoke all on public.companies from anon, authenticated;

-- The franchise's company. Set only by respond_franchise_link /
-- admin_link_business (no client column grant).
alter table public.businesses
  add column if not exists company_id uuid references public.companies (id) on delete set null,
  add column if not exists company_linked_at timestamptz,
  add column if not exists company_linked_by uuid references public.profiles (id);

create index if not exists businesses_company_idx on public.businesses (company_id) where company_id is not null;

create or replace function private.guard_business_company()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if private.is_client_write()
     and (new.company_id is distinct from old.company_id
          or new.company_linked_at is distinct from old.company_linked_at
          or new.company_linked_by is distinct from old.company_linked_by) then
    perform private.raise_error(403, 'protected_field', 'The company link changes only through the franchise workflow');
  end if;
  return new;
end;
$$;

revoke execute on function private.guard_business_company() from public, anon, authenticated;

drop trigger if exists businesses_company_guard on public.businesses;
create trigger businesses_company_guard before update on public.businesses
  for each row execute function private.guard_business_company();

create table if not exists public.company_link_requests (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete cascade,
  business_id uuid not null references public.businesses (id) on delete cascade,
  invited_email text not null check (char_length(invited_email) <= 254),
  message text check (message is null or char_length(message) <= 500),
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  requested_by uuid not null references public.profiles (id),
  decided_by uuid references public.profiles (id),
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists company_link_requests_one_pending
  on public.company_link_requests (company_id, business_id) where status = 'pending';
create index if not exists company_link_requests_business_idx on public.company_link_requests (business_id, status);
create index if not exists company_link_requests_company_idx on public.company_link_requests (company_id, created_at desc);

drop trigger if exists company_link_requests_updated_at on public.company_link_requests;
create trigger company_link_requests_updated_at before update on public.company_link_requests
  for each row execute function private.set_updated_at();
drop trigger if exists company_link_requests_audit on public.company_link_requests;
create trigger company_link_requests_audit after insert or update or delete on public.company_link_requests
  for each row execute function private.audit_row_change();

alter table public.company_link_requests enable row level security;
revoke all on public.company_link_requests from anon, authenticated;

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- Caller owns this company (with MFA, like business owner rights).
create or replace function private.is_company_owner(p_company uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.companies c
                  where c.id = p_company and c.owner_id = (select auth.uid()) and c.archived_at is null)
     and private.mfa_ok();
$$;

revoke execute on function private.is_company_owner(uuid) from public, anon, authenticated;

create or replace function private.require_company_owner(p_company uuid, p_active boolean default false)
returns public.companies
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c public.companies;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v_c from public.companies where id = p_company and archived_at is null;
  if v_c.id is null or v_c.owner_id <> (select auth.uid()) then
    perform private.raise_error(403, 'forbidden');
  end if;
  if not private.mfa_ok() then
    perform private.raise_error(403, 'mfa_required', 'Verify your authenticator code to continue');
  end if;
  if p_active and v_c.status <> 'active' then
    perform private.raise_error(409, 'company_not_active', 'ChargeKaro has not approved this company yet');
  end if;
  return v_c;
end;
$$;

revoke execute on function private.require_company_owner(uuid, boolean) from public, anon, authenticated;

create or replace function private.company_json(c public.companies)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id,
    'owner_id', c.owner_id,
    'brand_name', c.brand_name,
    'legal_name', c.legal_name,
    'owner_full_name', c.owner_full_name,
    'contact_phone', c.contact_phone,
    'contact_email', c.contact_email,
    'gstin', c.gstin,
    'website', c.website,
    'city', c.city,
    'state', c.state,
    'status', c.status,
    'status_reason', c.status_reason,
    'status_changed_at', c.status_changed_at,
    'created_at', c.created_at,
    'franchise_count', (select count(*) from public.businesses b where b.company_id = c.id and b.archived_at is null),
    'station_count', (select count(*) from public.stations s join public.businesses b on b.id = s.business_id
                       where b.company_id = c.id and b.archived_at is null and s.status = 'active'),
    'pending_requests', (select count(*) from public.company_link_requests r where r.company_id = c.id and r.status = 'pending')
  );
$$;

revoke execute on function private.company_json(public.companies) from public, anon, authenticated;

-- One franchise as the company (or an admin) sees it.
create or replace function private.franchise_json(b public.businesses)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'business_id', b.id,
    'business_name', coalesce(b.display_name, b.legal_name),
    'legal_name', b.legal_name,
    'owner_full_name', b.owner_full_name,
    'contact_phone', b.contact_phone,
    'contact_email', b.contact_email,
    'business_status', b.status,
    'city', coalesce(b.registered_city, (select s.city from public.stations s where s.business_id = b.id order by s.created_at limit 1)),
    'state', coalesce(b.registered_state, (select s.state from public.stations s where s.business_id = b.id order by s.created_at limit 1)),
    'linked_at', b.company_linked_at,
    'stations', (select coalesce(jsonb_agg(jsonb_build_object(
                    'station_id', s.id, 'name', s.name, 'city', s.city, 'state', s.state, 'status', s.status) order by s.name), '[]'::jsonb)
                   from public.stations s where s.business_id = b.id and s.status <> 'draft')
  );
$$;

revoke execute on function private.franchise_json(public.businesses) from public, anon, authenticated;

-------------------------------------------------------------------------------
-- Account kind / MFA: company owners are business-app accounts
-------------------------------------------------------------------------------

create or replace function private.account_kind(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
           when exists (select 1 from public.platform_staff s where s.user_id = p_user and s.is_active) then 'platform'
           when exists (select 1 from public.business_members m where m.user_id = p_user and m.status = 'active') then 'business'
           when exists (select 1 from public.companies c where c.owner_id = p_user and c.archived_at is null) then 'business'
           else 'customer'
         end;
$$;

revoke execute on function private.account_kind(uuid) from public, anon, authenticated;

-- Same as 20261120000300_mfa_rls_devotp.sql; company owners must use an
-- authenticator too (reported as owners so the apps ask them to enrol).
create or replace function public.my_security_requirements()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select (select auth.uid()) as id)
  select jsonb_build_object(
    'is_platform_staff', exists (select 1 from public.platform_staff s, me where s.user_id = me.id and s.is_active),
    'is_business_owner', exists (select 1 from public.business_members m, me
                                  where m.user_id = me.id and m.status = 'active' and m.role = 'owner')
                         or exists (select 1 from public.companies c, me where c.owner_id = me.id and c.archived_at is null),
    'is_company_owner', exists (select 1 from public.companies c, me where c.owner_id = me.id and c.archived_at is null),
    'has_verified_factor', private.has_verified_mfa((select id from me)),
    'aal', coalesce((select auth.jwt()) ->> 'aal', 'aal1'),
    'mfa_required_globally', coalesce((private.setting('security') ->> 'mfa_required')::boolean, false),
    'mfa_satisfied', private.mfa_ok())
  from me
  where (select id from me) is not null;
$$;

revoke execute on function public.my_security_requirements() from public, anon;
grant execute on function public.my_security_requirements() to authenticated;

-- Same as 20261105000200_garages.sql, plus the franchise's company.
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
    'company_id', b.company_id,
    'company_name', (select c.brand_name from public.companies c where c.id = b.company_id)
  ) order by b.created_at), '[]'::jsonb)
  from public.business_members m
  join public.businesses b on b.id = m.business_id
  where m.user_id = (select auth.uid()) and m.status = 'active' and b.archived_at is null;
$$;

-------------------------------------------------------------------------------
-- Company owner: create, read, edit
-------------------------------------------------------------------------------

create or replace function public.create_company(
  p_brand_name text,
  p_legal_name text,
  p_owner_full_name text,
  p_contact_phone text,
  p_contact_email text,
  p_gstin text default null,
  p_website text default null,
  p_city text default null,
  p_state text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_c public.companies;
begin
  if v_uid is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if exists (select 1 from public.platform_staff s where s.user_id = v_uid and s.is_active) then
    perform private.raise_error(403, 'platform_staff_cannot_own_company', 'ChargeKaro admin logins cannot own a company');
  end if;
  if exists (select 1 from public.companies where owner_id = v_uid and archived_at is null) then
    perform private.raise_error(409, 'company_exists', 'This login already has a company');
  end if;
  if exists (select 1 from public.companies where lower(trim(brand_name)) = lower(trim(p_brand_name)) and archived_at is null) then
    perform private.raise_error(409, 'brand_taken', 'A company with this brand name is already registered');
  end if;
  insert into public.companies (owner_id, brand_name, legal_name, owner_full_name, contact_phone, contact_email,
                                gstin, website, city, state)
  values (v_uid, trim(p_brand_name), trim(p_legal_name), trim(p_owner_full_name), trim(p_contact_phone),
          lower(trim(p_contact_email)), nullif(upper(trim(coalesce(p_gstin, ''))), ''), nullif(trim(coalesce(p_website, '')), ''),
          nullif(trim(coalesce(p_city, '')), ''), nullif(trim(coalesce(p_state, '')), ''))
  returning * into v_c;

  perform private.notify_platform_staff('businesses.manage', 'application', 'company.submitted',
    'New company to approve', format('%s (%s) registered as a franchise company.', v_c.brand_name, v_c.legal_name),
    jsonb_build_object('company_id', v_c.id), 'company.submitted:' || v_c.id::text);
  return private.company_json(v_c);
end;
$$;

-- The caller's company, or null.
create or replace function public.my_company()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.company_json(c) from public.companies c
   where c.owner_id = (select auth.uid()) and c.archived_at is null
   limit 1;
$$;

-- Contact details can change any time; brand, legal name and GSTIN only
-- while the company waits for approval.
create or replace function public.update_company(
  p_company_id uuid,
  p_brand_name text,
  p_legal_name text,
  p_owner_full_name text,
  p_contact_phone text,
  p_contact_email text,
  p_gstin text default null,
  p_website text default null,
  p_city text default null,
  p_state text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.companies := private.require_company_owner(p_company_id);
  v_gstin text := nullif(upper(trim(coalesce(p_gstin, ''))), '');
begin
  if v_c.status <> 'pending_verification'
     and (trim(p_brand_name) is distinct from v_c.brand_name or trim(p_legal_name) is distinct from v_c.legal_name
          or v_gstin is distinct from v_c.gstin) then
    perform private.raise_error(403, 'company_identity_locked',
      'Brand name, legal name and GSTIN of an approved company can be changed only by ChargeKaro');
  end if;
  if exists (select 1 from public.companies where id <> v_c.id and archived_at is null
                and lower(trim(brand_name)) = lower(trim(p_brand_name))) then
    perform private.raise_error(409, 'brand_taken', 'A company with this brand name is already registered');
  end if;
  update public.companies
     set brand_name = trim(p_brand_name), legal_name = trim(p_legal_name), owner_full_name = trim(p_owner_full_name),
         contact_phone = trim(p_contact_phone), contact_email = lower(trim(p_contact_email)), gstin = v_gstin,
         website = nullif(trim(coalesce(p_website, '')), ''), city = nullif(trim(coalesce(p_city, '')), ''),
         state = nullif(trim(coalesce(p_state, '')), '')
   where id = v_c.id
  returning * into v_c;
  return private.company_json(v_c);
end;
$$;

-------------------------------------------------------------------------------
-- Franchises
-------------------------------------------------------------------------------

create or replace function public.list_company_franchises(p_company_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (private.is_company_owner(p_company_id) or private.has_platform_permission('businesses.read')) then
    perform private.raise_error(403, 'forbidden');
  end if;
  return (select coalesce(jsonb_agg(private.franchise_json(b) order by coalesce(b.display_name, b.legal_name)), '[]'::jsonb)
            from public.businesses b where b.company_id = p_company_id and b.archived_at is null);
end;
$$;

-- Requests the company sent (pending first, then the latest 100 others).
create or replace function public.list_company_link_requests(p_company_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (private.is_company_owner(p_company_id) or private.has_platform_permission('businesses.read')) then
    perform private.raise_error(403, 'forbidden');
  end if;
  return (select coalesce(jsonb_agg(x order by (x ->> 'status') <> 'pending', x ->> 'created_at' desc), '[]'::jsonb) from (
            select jsonb_build_object(
              'id', r.id, 'invited_email', r.invited_email, 'status', r.status, 'message', r.message,
              'created_at', r.created_at, 'decided_at', r.decided_at,
              -- The franchise's name only once it accepted (no lookup of who has an account).
              'business_name', case when r.status = 'accepted' then (select coalesce(b.display_name, b.legal_name)
                                                                       from public.businesses b where b.id = r.business_id) end
            ) as x
              from public.company_link_requests r
             where r.company_id = p_company_id
             order by r.status <> 'pending', r.created_at desc
             limit 200) y);
end;
$$;

-- Sends a link request to every unlinked active business owned by the
-- login with this email. Always answers the same way, so a company cannot
-- find out who has an account; the owner simply gets the request.
create or replace function public.request_franchise_link(p_company_id uuid, p_owner_email text, p_message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.companies := private.require_company_owner(p_company_id, true);
  v_email text := lower(trim(coalesce(p_owner_email, '')));
  r record;
begin
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    perform private.raise_error(422, 'invalid_email', 'Enter a valid email address');
  end if;
  if (select count(*) from public.company_link_requests
       where company_id = v_c.id and created_at > now() - interval '1 day') >= 50 then
    perform private.raise_error(429, 'too_many_requests', 'You can send up to 50 franchise requests a day');
  end if;
  for r in
    select b.id, b.owner_id from public.businesses b join public.profiles p on p.id = b.owner_id
     where lower(p.email) = v_email and b.archived_at is null and b.company_id is null
       and b.status in ('pending_verification', 'active')
       and b.owner_id <> v_c.owner_id
       and not exists (select 1 from public.company_link_requests q
                        where q.company_id = v_c.id and q.business_id = b.id and q.status = 'pending')
  loop
    insert into public.company_link_requests (company_id, business_id, invited_email, message, requested_by)
    values (v_c.id, r.id, v_email, nullif(trim(coalesce(p_message, '')), ''), (select auth.uid()));
    perform private.notify(r.owner_id, 'system', 'company.link_request',
      format('%s wants to add you as a franchise', v_c.brand_name),
      format('%s will see your bookings, revenue and units. Open More > Brand / company to accept or decline.', v_c.brand_name),
      jsonb_build_object('company_id', v_c.id, 'business_id', r.id));
  end loop;
  -- A company owner who also runs stations can link their own business directly.
  update public.businesses b
     set company_id = v_c.id, company_linked_at = now(), company_linked_by = (select auth.uid())
    from public.profiles p
   where p.id = b.owner_id and lower(p.email) = v_email and b.owner_id = v_c.owner_id
     and b.company_id is null and b.archived_at is null;
  return jsonb_build_object('sent', true, 'email', v_email);
end;
$$;

create or replace function public.cancel_franchise_link_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.company_link_requests;
begin
  select * into v_r from public.company_link_requests where id = p_request_id;
  if v_r.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  perform private.require_company_owner(v_r.company_id);
  if v_r.status <> 'pending' then
    perform private.raise_error(409, 'not_pending', 'This request was already answered or cancelled');
  end if;
  update public.company_link_requests set status = 'cancelled', decided_by = (select auth.uid()), decided_at = now()
   where id = v_r.id;
end;
$$;

-- Franchise owner: requests waiting for the businesses I own, and my links.
create or replace function public.my_company_links()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with mine as (
    select b.* from public.businesses b
     where b.owner_id = (select auth.uid()) and b.archived_at is null
  )
  select jsonb_build_object(
    'requests', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', r.id, 'business_id', r.business_id,
                    'business_name', coalesce(m.display_name, m.legal_name),
                    'company_id', c.id, 'brand_name', c.brand_name, 'legal_name', c.legal_name,
                    'contact_phone', c.contact_phone, 'contact_email', c.contact_email,
                    'message', r.message, 'created_at', r.created_at) order by r.created_at desc), '[]'::jsonb)
                   from public.company_link_requests r
                   join mine m on m.id = r.business_id
                   join public.companies c on c.id = r.company_id
                  where r.status = 'pending' and c.status = 'active'),
    'links', (select coalesce(jsonb_agg(jsonb_build_object(
                 'business_id', m.id, 'business_name', coalesce(m.display_name, m.legal_name),
                 'company_id', c.id, 'brand_name', c.brand_name, 'legal_name', c.legal_name,
                 'contact_phone', c.contact_phone, 'contact_email', c.contact_email,
                 'linked_at', m.company_linked_at) order by m.created_at), '[]'::jsonb)
                from mine m join public.companies c on c.id = m.company_id)
  )
  where (select auth.uid()) is not null;
$$;

create or replace function public.respond_franchise_link(p_request_id uuid, p_accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.company_link_requests;
  v_b public.businesses;
  v_c public.companies;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  select * into v_r from public.company_link_requests where id = p_request_id for update;
  if v_r.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  select * into v_b from public.businesses where id = v_r.business_id for update;
  if v_b.owner_id <> (select auth.uid()) or private.business_role(v_b.id) is distinct from 'owner' then
    if v_b.owner_id = (select auth.uid()) then
      perform private.raise_error(403, 'mfa_required', 'Verify your authenticator code to continue');
    end if;
    perform private.raise_error(403, 'forbidden');
  end if;
  if v_r.status <> 'pending' then
    perform private.raise_error(409, 'not_pending', 'This request was already answered or cancelled');
  end if;
  select * into v_c from public.companies where id = v_r.company_id;
  if p_accept then
    if v_c.status <> 'active' then
      perform private.raise_error(409, 'company_not_active', 'This company is not active on ChargeKaro right now');
    end if;
    if v_b.company_id is not null and v_b.company_id <> v_c.id then
      perform private.raise_error(409, 'already_linked', 'This business is already part of another company');
    end if;
    update public.businesses set company_id = v_c.id, company_linked_at = now(), company_linked_by = (select auth.uid())
     where id = v_b.id;
    -- Other companies' pending requests for this business are closed.
    update public.company_link_requests set status = 'cancelled', decided_at = now()
     where business_id = v_b.id and status = 'pending' and id <> v_r.id;
  end if;
  update public.company_link_requests
     set status = case when p_accept then 'accepted' else 'declined' end,
         decided_by = (select auth.uid()), decided_at = now()
   where id = v_r.id;
  perform private.notify(v_c.owner_id, 'system', case when p_accept then 'company.link_accepted' else 'company.link_declined' end,
    case when p_accept then format('%s joined %s', coalesce(v_b.display_name, v_b.legal_name), v_c.brand_name)
         else format('Franchise request to %s was declined', v_r.invited_email) end,
    case when p_accept then 'Their stations now show in your company dashboard.' else 'You can contact the owner and send it again.' end,
    jsonb_build_object('company_id', v_c.id));
  return jsonb_build_object('status', case when p_accept then 'accepted' else 'declined' end);
end;
$$;

-- The company or a platform admin removes a franchise from the company.
create or replace function public.remove_franchise(p_company_id uuid, p_business_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.businesses;
  v_c public.companies;
  v_admin boolean := private.has_platform_permission('businesses.manage');
begin
  if not v_admin then
    perform private.require_company_owner(p_company_id);
  end if;
  select * into v_b from public.businesses where id = p_business_id for update;
  if v_b.id is null or v_b.company_id is distinct from p_company_id then
    perform private.raise_error(404, 'not_found');
  end if;
  select * into v_c from public.companies where id = p_company_id;
  update public.businesses set company_id = null, company_linked_at = null, company_linked_by = null where id = v_b.id;
  perform private.write_audit('company.franchise_removed', 'businesses', v_b.id::text,
    jsonb_build_object('company_id', p_company_id), null, nullif(trim(coalesce(p_reason, '')), ''));
  perform private.notify(v_b.owner_id, 'system', 'company.link_removed',
    format('You are no longer a %s franchise', v_c.brand_name),
    format('%s no longer sees your bookings or revenue.', v_c.brand_name),
    jsonb_build_object('company_id', p_company_id, 'business_id', v_b.id));
end;
$$;

-------------------------------------------------------------------------------
-- Dashboard report
-------------------------------------------------------------------------------

-- Bookings, revenue and units across the company's franchises for
-- [p_from, p_to] (IST dates, at most 366 days). Optional filters: one
-- franchise (p_business_id) or one station (p_station_id).
create or replace function public.get_company_report(
  p_company_id uuid,
  p_from date,
  p_to date,
  p_business_id uuid default null,
  p_station_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c public.companies;
  v_from timestamptz;
  v_to timestamptz;
  v_stations uuid[];
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if not private.has_platform_permission('businesses.read') then
    v_c := private.require_company_owner(p_company_id);
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    perform private.raise_error(422, 'invalid_range', 'Pick a date range of up to one year');
  end if;
  v_from := p_from::timestamp at time zone 'Asia/Kolkata';
  v_to := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  select coalesce(array_agg(s.id), '{}') into v_stations
    from public.stations s join public.businesses b on b.id = s.business_id
   where b.company_id = p_company_id and b.archived_at is null
     and (p_business_id is null or b.id = p_business_id)
     and (p_station_id is null or s.id = p_station_id);

  return (
    with bk as (
      select x.id, x.station_id, x.customer_id, x.status, x.charge_amount_paise,
             (lower(x.period) at time zone 'Asia/Kolkata')::date as day,
             s.business_id,
             case when x.status = 'completed' and x.charge_amount_paise > 0 then coalesce(x.delivered_kwh, x.charge_kwh) end as kwh,
             coalesce((select sum(l.amount_paise) from public.ledger_entries l
                        where l.booking_id = x.id and l.entry_type::text in ('charging_collected', 'charging_refunded')), 0) as revenue
        from public.bookings x join public.stations s on s.id = x.station_id
       where x.station_id = any (v_stations)
         and lower(x.period) >= v_from and lower(x.period) < v_to
         and x.status not in ('payment_pending', 'expired')
    ),
    fr as (
      select b.* from public.businesses b
       where b.company_id = p_company_id and b.archived_at is null and (p_business_id is null or b.id = p_business_id)
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'totals', jsonb_build_object(
        'bookings', (select count(*) from bk),
        'completed', (select count(*) from bk where status = 'completed'),
        'upcoming', (select count(*) from bk where status in ('confirmed', 'arrived', 'in_progress')),
        'cancelled', (select count(*) from bk where status = 'cancelled'),
        'no_show', (select count(*) from bk where status = 'no_show'),
        'customers', (select count(distinct customer_id) from bk),
        'revenue_paise', (select coalesce(sum(revenue), 0) from bk),
        'kwh', (select coalesce(sum(kwh), 0) from bk),
        'prepaid_bookings', (select count(*) from bk where charge_amount_paise > 0),
        'franchises', (select count(*) from fr),
        'active_stations', (select count(*) from public.stations s where s.id = any (v_stations) and s.status = 'active')
      ),
      'daily', (select coalesce(jsonb_agg(jsonb_build_object('date', d, 'bookings', n, 'revenue_paise', rev, 'kwh', k) order by d), '[]'::jsonb)
                  from (select day d, count(*) n, coalesce(sum(revenue), 0) rev, coalesce(sum(kwh), 0) k from bk group by day) x),
      'by_franchise', (select coalesce(jsonb_agg(x order by (x ->> 'revenue_paise')::bigint desc, (x ->> 'bookings')::int desc, x ->> 'business_name'), '[]'::jsonb) from (
          select jsonb_build_object(
            'business_id', f.id, 'business_name', coalesce(f.display_name, f.legal_name),
            'city', coalesce(f.registered_city, (select s.city from public.stations s where s.business_id = f.id order by s.created_at limit 1)),
            'stations', (select count(*) from public.stations s where s.business_id = f.id and s.status = 'active'),
            'bookings', (select count(*) from bk where bk.business_id = f.id),
            'completed', (select count(*) from bk where bk.business_id = f.id and status = 'completed'),
            'cancelled', (select count(*) from bk where bk.business_id = f.id and status = 'cancelled'),
            'no_show', (select count(*) from bk where bk.business_id = f.id and status = 'no_show'),
            'revenue_paise', (select coalesce(sum(revenue), 0) from bk where bk.business_id = f.id),
            'kwh', (select coalesce(sum(kwh), 0) from bk where bk.business_id = f.id)
          ) as x from fr f) y),
      'by_station', (select coalesce(jsonb_agg(x order by (x ->> 'revenue_paise')::bigint desc, (x ->> 'bookings')::int desc, x ->> 'name'), '[]'::jsonb) from (
          select jsonb_build_object(
            'station_id', s.id, 'name', s.name, 'city', s.city, 'state', s.state, 'status', s.status,
            'business_id', s.business_id,
            'business_name', (select coalesce(b.display_name, b.legal_name) from public.businesses b where b.id = s.business_id),
            'bookings', (select count(*) from bk where bk.station_id = s.id),
            'completed', (select count(*) from bk where bk.station_id = s.id and status = 'completed'),
            'cancelled', (select count(*) from bk where bk.station_id = s.id and status = 'cancelled'),
            'no_show', (select count(*) from bk where bk.station_id = s.id and status = 'no_show'),
            'revenue_paise', (select coalesce(sum(revenue), 0) from bk where bk.station_id = s.id),
            'kwh', (select coalesce(sum(kwh), 0) from bk where bk.station_id = s.id)
          ) as x
          from public.stations s where s.id = any (v_stations) and s.status <> 'draft') y),
      'notes', jsonb_build_array(
        'Revenue and units count prepaid charging paid in the ChargeKaro app, after refunds. Charging paid at the station is not recorded.',
        'Booking fees go to ChargeKaro and are not included.')
    )
  );
end;
$$;

-------------------------------------------------------------------------------
-- Platform admin
-------------------------------------------------------------------------------

create or replace function public.admin_list_companies(p_status public.company_status default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('businesses.read');
  return (select coalesce(jsonb_agg(private.company_json(c) order by c.status <> 'pending_verification', c.created_at desc), '[]'::jsonb)
            from public.companies c
           where c.archived_at is null and (p_status is null or c.status = p_status));
end;
$$;

create or replace function public.admin_get_company(p_company_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c public.companies;
begin
  perform private.require_platform_permission('businesses.read');
  select * into v_c from public.companies where id = p_company_id;
  if v_c.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  return private.company_json(v_c) || jsonb_build_object(
    'owner', (select jsonb_build_object('full_name', p.full_name, 'email', p.email, 'phone', p.phone)
                from public.profiles p where p.id = v_c.owner_id),
    'franchises', public.list_company_franchises(v_c.id),
    'requests', public.list_company_link_requests(v_c.id));
end;
$$;

create or replace function public.admin_set_company_status(p_company_id uuid, p_status public.company_status, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.companies;
  v_old public.company_status;
begin
  perform private.require_platform_permission('businesses.manage');
  select * into v_c from public.companies where id = p_company_id and archived_at is null for update;
  if v_c.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  if p_status = 'pending_verification' then
    perform private.raise_error(422, 'invalid_status');
  end if;
  if p_status in ('suspended', 'deactivated') and char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required', 'Give a reason the company owner will see');
  end if;
  v_old := v_c.status;
  update public.companies
     set status = p_status, status_reason = nullif(trim(coalesce(p_reason, '')), ''),
         status_changed_at = now(), status_changed_by = (select auth.uid())
   where id = v_c.id
  returning * into v_c;
  if p_status = 'deactivated' then
    -- Franchises go back to standing alone; pending requests close.
    update public.businesses set company_id = null, company_linked_at = null, company_linked_by = null where company_id = v_c.id;
    update public.company_link_requests set status = 'cancelled', decided_at = now() where company_id = v_c.id and status = 'pending';
  end if;
  perform private.notify(v_c.owner_id, 'application', 'company.status',
    case p_status when 'active' then format('%s is approved', v_c.brand_name)
                  when 'suspended' then format('%s is suspended', v_c.brand_name)
                  else format('%s is deactivated', v_c.brand_name) end,
    case p_status when 'active' then 'You can now add your franchises from the Franchises tab.'
                  else coalesce(v_c.status_reason, 'Contact ChargeKaro support for details.') end,
    jsonb_build_object('company_id', v_c.id, 'from', v_old, 'to', p_status));
  return private.company_json(v_c);
end;
$$;

-- Businesses an admin can link (not in any company). Empty query = latest 50.
create or replace function public.admin_linkable_businesses(p_query text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_q text := nullif(trim(coalesce(p_query, '')), '');
begin
  perform private.require_platform_permission('businesses.read');
  return (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
            select jsonb_build_object('business_id', b.id, 'business_name', coalesce(b.display_name, b.legal_name),
                     'owner_full_name', b.owner_full_name, 'contact_email', b.contact_email, 'status', b.status,
                     'stations', (select count(*) from public.stations s where s.business_id = b.id and s.status <> 'draft')) as x
              from public.businesses b
             where b.company_id is null and b.archived_at is null
               and (v_q is null or coalesce(b.display_name, '') ilike '%' || v_q || '%' or b.legal_name ilike '%' || v_q || '%'
                    or b.contact_email ilike '%' || v_q || '%' or b.owner_full_name ilike '%' || v_q || '%')
             order by b.created_at desc
             limit 50) y);
end;
$$;

create or replace function public.admin_link_business(p_company_id uuid, p_business_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.businesses;
  v_c public.companies;
begin
  perform private.require_platform_permission('businesses.manage');
  select * into v_c from public.companies where id = p_company_id and archived_at is null;
  if v_c.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  if v_c.status <> 'active' then
    perform private.raise_error(409, 'company_not_active', 'Approve the company first');
  end if;
  select * into v_b from public.businesses where id = p_business_id and archived_at is null for update;
  if v_b.id is null then
    perform private.raise_error(404, 'not_found');
  end if;
  if v_b.company_id is not null then
    perform private.raise_error(409, 'already_linked', 'This business is already part of a company');
  end if;
  update public.businesses set company_id = v_c.id, company_linked_at = now(), company_linked_by = (select auth.uid())
   where id = v_b.id;
  update public.company_link_requests set status = 'cancelled', decided_at = now()
   where business_id = v_b.id and status = 'pending';
  perform private.write_audit('company.franchise_linked', 'businesses', v_b.id::text, null,
    jsonb_build_object('company_id', v_c.id), nullif(trim(coalesce(p_reason, '')), ''));
  perform private.notify(v_b.owner_id, 'system', 'company.linked',
    format('You are now a %s franchise', v_c.brand_name),
    format('ChargeKaro linked your business to %s. %s can see your bookings, revenue and units.', v_c.brand_name, v_c.brand_name),
    jsonb_build_object('company_id', v_c.id, 'business_id', v_b.id));
  perform private.notify(v_c.owner_id, 'system', 'company.link_accepted',
    format('%s joined %s', coalesce(v_b.display_name, v_b.legal_name), v_c.brand_name),
    'Their stations now show in your company dashboard.', jsonb_build_object('company_id', v_c.id));
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

do $$
declare
  f text;
begin
  foreach f in array array[
    'public.create_company(text, text, text, text, text, text, text, text, text)',
    'public.my_company()',
    'public.update_company(uuid, text, text, text, text, text, text, text, text, text)',
    'public.list_company_franchises(uuid)',
    'public.list_company_link_requests(uuid)',
    'public.request_franchise_link(uuid, text, text)',
    'public.cancel_franchise_link_request(uuid)',
    'public.my_company_links()',
    'public.respond_franchise_link(uuid, boolean)',
    'public.remove_franchise(uuid, uuid, text)',
    'public.get_company_report(uuid, date, date, uuid, uuid)',
    'public.admin_list_companies(public.company_status)',
    'public.admin_get_company(uuid)',
    'public.admin_set_company_status(uuid, public.company_status, text)',
    'public.admin_linkable_businesses(text)',
    'public.admin_link_business(uuid, uuid, text)'
  ] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end;
$$;
