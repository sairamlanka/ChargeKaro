-- Security hardening, part 2 (2026-11-20): the "Suspicious activity" centre.
--
-- * security_events: one row per suspicious thing (OTP bombing, signup
--   bombing, failed logins, lockouts, new devices, scraping, replayed
--   requests, bad payment signatures, price tampering, rooted devices,
--   Play Integrity verdicts ...). Repeats of the same kind from the same
--   source within 10 minutes are folded into one row (occurrences++).
-- * security_blocks: what is blocked (ip, phone, email, user, device) and
--   until when. Automatic blocks expire; admins can block and unblock.
-- * login_attempts / known_devices: for the 5-tries lockout and new-device
--   alerts done by the secure-login Edge Function.
-- * Rate limits and one-time request nonces used by Edge Functions and by
--   the public search RPCs (scraping limits).
-- * Admin RPCs for the Suspicious activity page (security.read /
--   security.manage).
-- * custom_access_token_hook: refuses tokens for blocked users, and
--   password sign-in for an email that is locked out. Turn it on in the
--   dashboard (Authentication > Hooks > Customize Access Token).
--
-- Safe to re-run.

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

create table if not exists public.security_events (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind ~ '^[a-z][a-z0-9_.]{1,60}$'),
  severity text not null default 'warning' check (severity in ('info', 'warning', 'critical')),
  action_taken text not null default 'logged' check (action_taken in ('logged', 'blocked', 'locked', 'captcha', 'alerted')),
  user_id uuid,
  subject text,              -- masked email / phone / reference, never a secret
  ip text,
  device_id text,
  app text,
  details jsonb not null default '{}'::jsonb,
  occurrences int not null default 1,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists security_events_seen_idx on public.security_events (last_seen_at desc);
create index if not exists security_events_kind_idx on public.security_events (kind, last_seen_at desc);
create index if not exists security_events_fold_idx on public.security_events (kind, coalesce(ip, ''), coalesce(subject, ''), last_seen_at desc);

create table if not exists public.security_blocks (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('ip', 'phone', 'email', 'user', 'device')),
  value text not null check (char_length(value) between 1 and 200),
  reason text not null check (char_length(reason) between 1 and 300),
  automatic boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now(),
  expires_at timestamptz,    -- null = until lifted
  lifted_at timestamptz,
  lifted_by uuid
);
create index if not exists security_blocks_lookup_idx on public.security_blocks (kind, value) where lifted_at is null;

create table if not exists public.login_attempts (
  id bigint generated always as identity primary key,
  email text not null,
  user_id uuid,
  app text,
  ip text,
  device_id text,
  success boolean not null,
  reason text,
  created_at timestamptz not null default now()
);
create index if not exists login_attempts_email_idx on public.login_attempts (email, created_at desc);
create index if not exists login_attempts_ip_idx on public.login_attempts (ip, created_at desc);

create table if not exists public.known_devices (
  user_id uuid not null,
  device_id text not null check (char_length(device_id) between 4 and 100),
  device_name text,
  app text,
  first_ip text,
  last_ip text,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (user_id, device_id)
);

create unlogged table if not exists private.rate_counters (
  bucket text not null,
  key text not null,
  window_start timestamptz not null,
  hits int not null default 0,
  primary key (bucket, key, window_start)
);

create table if not exists private.request_nonces (
  nonce text primary key,
  scope text not null,
  created_at timestamptz not null default now()
);
create index if not exists request_nonces_created_idx on private.request_nonces (created_at);

alter table public.security_events enable row level security;
alter table public.security_blocks enable row level security;
alter table public.login_attempts enable row level security;
alter table public.known_devices enable row level security;
revoke all on public.security_events, public.security_blocks, public.login_attempts, public.known_devices from anon, authenticated;
-- No client policies: everything goes through the RPCs below.

-------------------------------------------------------------------------------
-- Permissions
-------------------------------------------------------------------------------

insert into public.platform_permissions (code, description) values
  ('security.read', 'See the Suspicious activity page (events, blocks, login attempts)'),
  ('security.manage', 'Block and unblock IPs, phones, emails, users and devices; mark events reviewed')
on conflict do nothing;

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- Caller IP as seen by PostgREST (Cloudflare header first).
create or replace function private.request_ip()
returns text
language sql
stable
set search_path = ''
as $$
  select nullif(left(trim(coalesce(
           h ->> 'cf-connecting-ip',
           split_part(h ->> 'x-forwarded-for', ',', 1),
           h ->> 'x-real-ip', '')), 64), '')
    from (select coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb as h) x;
$$;

create or replace function private.mask_subject(p_value text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_value is null or p_value = '' then null
    when position('@' in p_value) > 1 then left(p_value, 2) || '***@' || split_part(p_value, '@', 2)
    when p_value ~ '^\+?[0-9 ]{6,}$' then left(regexp_replace(p_value, '\s', '', 'g'), 3) || '******'
                                         || right(regexp_replace(p_value, '\s', '', 'g'), 4)
    else left(p_value, 60)
  end;
$$;

-- Fixed-window counter: hits so far in the current window, this one included.
-- (A call that is refused raises an error, which rolls its own hit back, so
-- the count stops at p_max + 1 and the caller stays refused until the
-- window ends.)
create or replace function private.rate_limit_count(p_bucket text, p_key text, p_window interval)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_start timestamptz := to_timestamp(floor(extract(epoch from now()) / extract(epoch from p_window)) * extract(epoch from p_window));
  v_hits int;
begin
  if p_key is null or p_key = '' then
    return 0;
  end if;
  insert into private.rate_counters as c (bucket, key, window_start, hits)
  values (p_bucket, p_key, v_start, 1)
  on conflict (bucket, key, window_start) do update set hits = c.hits + 1
  returning hits into v_hits;
  return v_hits;
end;
$$;

-- True while the caller is within p_max hits per window.
create or replace function private.rate_limit_hit(p_bucket text, p_key text, p_max int, p_window interval)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select private.rate_limit_count(p_bucket, p_key, p_window) <= p_max;
$$;

create or replace function private.log_security_event(
  p_kind text,
  p_severity text default 'warning',
  p_user uuid default null,
  p_subject text default null,
  p_ip text default null,
  p_device text default null,
  p_app text default null,
  p_details jsonb default '{}'::jsonb,
  p_action text default 'logged'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_subject text := private.mask_subject(p_subject);
begin
  update public.security_events e
     set occurrences = e.occurrences + 1,
         last_seen_at = now(),
         severity = case when p_severity = 'critical' or e.severity = 'critical' then 'critical'
                         when p_severity = 'warning' or e.severity = 'warning' then 'warning' else 'info' end,
         action_taken = case when p_action <> 'logged' then p_action else e.action_taken end,
         details = e.details || coalesce(p_details, '{}'::jsonb)
   where e.id = (select x.id from public.security_events x
                  where x.kind = p_kind
                    and coalesce(x.ip, '') = coalesce(p_ip, '')
                    and coalesce(x.subject, '') = coalesce(v_subject, '')
                    and coalesce(x.user_id::text, '') = coalesce(p_user::text, '')
                    and x.last_seen_at > now() - interval '10 minutes'
                    and x.reviewed_at is null
                  order by x.last_seen_at desc
                  limit 1)
  returning e.id into v_id;
  if v_id is null then
    insert into public.security_events (kind, severity, action_taken, user_id, subject, ip, device_id, app, details)
    values (p_kind, coalesce(p_severity, 'warning'), coalesce(p_action, 'logged'), p_user, v_subject,
            left(p_ip, 64), left(p_device, 100), left(p_app, 20), coalesce(p_details, '{}'::jsonb))
    returning id into v_id;
  end if;
  return v_id;
end;
$$;

-- The active block for any of the given values, or null.
create or replace function private.active_block(p_kind text, p_value text)
returns public.security_blocks
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.security_blocks
   where kind = p_kind and value = lower(trim(p_value)) and lifted_at is null
     and (expires_at is null or expires_at > now())
   order by coalesce(expires_at, 'infinity'::timestamptz) desc
   limit 1;
$$;

create or replace function private.add_block(p_kind text, p_value text, p_reason text, p_until timestamptz, p_auto boolean)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  select id into v_id from private.active_block(p_kind, p_value) where id is not null;
  if v_id is not null then
    update public.security_blocks
       set expires_at = case when p_until is null or expires_at is null then null else greatest(expires_at, p_until) end
     where id = v_id;
    return v_id;
  end if;
  insert into public.security_blocks (kind, value, reason, automatic, created_by, expires_at)
  values (p_kind, lower(trim(p_value)), left(p_reason, 300), p_auto, (select auth.uid()), p_until)
  returning id into v_id;
  return v_id;
end;
$$;

-------------------------------------------------------------------------------
-- Service-role RPCs used by Edge Functions
-------------------------------------------------------------------------------

create or replace function public.security_record_event(
  p_kind text,
  p_severity text default 'warning',
  p_user uuid default null,
  p_subject text default null,
  p_ip text default null,
  p_device text default null,
  p_app text default null,
  p_details jsonb default '{}'::jsonb,
  p_action text default 'logged'
)
returns uuid
language sql
security definer
set search_path = ''
as $$
  select private.log_security_event(p_kind, p_severity, p_user, p_subject, p_ip, p_device, p_app, p_details, p_action);
$$;

-- {blocked, kind, until, reason} for the first active block among the inputs.
create or replace function public.security_check_blocks(
  p_ip text default null, p_email text default null, p_phone text default null,
  p_user uuid default null, p_device text default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object('blocked', true, 'kind', b.kind, 'until', b.expires_at, 'reason', b.reason)
      from (values ('ip', p_ip), ('email', p_email), ('phone', p_phone), ('user', p_user::text), ('device', p_device)) v(k, val)
      cross join lateral private.active_block(v.k, v.val) b
     where v.val is not null and b.id is not null
     limit 1), jsonb_build_object('blocked', false));
$$;

create or replace function public.security_rate_limit(p_bucket text, p_key text, p_max int, p_window_seconds int)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select private.rate_limit_hit(left(p_bucket, 60), left(p_key, 200), greatest(p_max, 1),
                                make_interval(secs => least(greatest(p_window_seconds, 1), 86400)));
$$;

-- One-time nonce. False when seen before (a replayed request).
create or replace function public.security_claim_nonce(p_nonce text, p_scope text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_nonce is null or p_nonce !~ '^[A-Za-z0-9_-]{16,100}$' then
    return false;
  end if;
  insert into private.request_nonces (nonce, scope) values (p_nonce, left(p_scope, 60));
  return true;
exception when unique_violation then
  return false;
end;
$$;

-- Lockout state before a password sign-in.
create or replace function public.security_login_precheck(p_email text, p_ip text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.security_check_blocks(p_ip => p_ip, p_email => lower(trim(p_email)));
$$;

-- Records a sign-in attempt and applies the rules:
-- * 5 failures for an email within 15 minutes: the email is locked for 15 minutes.
-- * 20 failures from one IP within an hour (any emails): the IP is blocked for an hour.
-- * A success from a device the user has not used before: new_device = true.
-- Returns what the caller should do (alert, locked ...).
create or replace function public.security_login_attempt(
  p_email text, p_success boolean, p_user uuid default null, p_ip text default null,
  p_device text default null, p_device_name text default null, p_app text default null, p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(trim(p_email));
  v_fails int;
  v_ip_fails int;
  v_locked boolean := false;
  v_ip_blocked boolean := false;
  v_new_device boolean := false;
  v_until timestamptz;
begin
  insert into public.login_attempts (email, user_id, app, ip, device_id, success, reason)
  values (left(v_email, 200), p_user, left(p_app, 20), left(p_ip, 64), left(p_device, 100), p_success, left(p_reason, 60));

  if not p_success then
    select count(*) into v_fails from public.login_attempts
     where email = v_email and not success and created_at > now() - interval '15 minutes';
    if p_ip is not null then
      select count(*) into v_ip_fails from public.login_attempts
       where ip = p_ip and not success and created_at > now() - interval '1 hour';
    end if;
    if v_fails >= 5 then
      v_until := now() + interval '15 minutes';
      perform private.add_block('email', v_email, 'Locked after 5 failed sign-ins', v_until, true);
      perform private.log_security_event('login.lockout', 'critical', p_user, v_email, p_ip, p_device, p_app,
        jsonb_build_object('failures', v_fails, 'locked_until', v_until), 'locked');
      v_locked := true;
    else
      perform private.log_security_event('login.failed', case when v_fails >= 3 then 'warning' else 'info' end,
        p_user, v_email, p_ip, p_device, p_app, jsonb_build_object('failures', v_fails), 'logged');
    end if;
    if coalesce(v_ip_fails, 0) >= 20 then
      perform private.add_block('ip', p_ip, 'Many failed sign-ins from this IP', now() + interval '1 hour', true);
      perform private.log_security_event('login.credential_stuffing', 'critical', null, null, p_ip, p_device, p_app,
        jsonb_build_object('failures_last_hour', v_ip_fails), 'blocked');
      v_ip_blocked := true;
    end if;
    return jsonb_build_object('locked', v_locked, 'locked_until', v_until, 'failures', v_fails,
                              'ip_blocked', v_ip_blocked, 'alert', v_locked or v_ip_blocked);
  end if;

  if p_user is not null and p_device is not null then
    insert into public.known_devices (user_id, device_id, device_name, app, first_ip, last_ip)
    values (p_user, left(p_device, 100), left(p_device_name, 100), left(p_app, 20), left(p_ip, 64), left(p_ip, 64))
    on conflict (user_id, device_id) do update
      set last_seen_at = now(), last_ip = excluded.last_ip, device_name = coalesce(excluded.device_name, known_devices.device_name)
    returning (xmax = 0) into v_new_device;
    -- The very first device of an account is not "new".
    if v_new_device and (select count(*) from public.known_devices where user_id = p_user) = 1 then
      v_new_device := false;
    end if;
    if v_new_device then
      perform private.log_security_event('login.new_device', 'warning', p_user, v_email, p_ip, p_device, p_app,
        jsonb_build_object('device_name', left(p_device_name, 100)), 'alerted');
    end if;
  end if;
  return jsonb_build_object('locked', false, 'new_device', v_new_device, 'alert', v_new_device);
end;
$$;

-------------------------------------------------------------------------------
-- Scraping limits on public (anon) read RPCs
-------------------------------------------------------------------------------

-- Called first by every public read RPC: blocked IPs get 403; more than
-- 120 calls a minute (or 2,000 an hour) from one IP or user get 429 and a
-- "scraping" event.
create or replace function private.guard_public_read(p_fn text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ip text := private.request_ip();
  v_key text := coalesce((select auth.uid())::text, v_ip);
  v_per_min int := coalesce((private.setting('security') ->> 'public_reads_per_minute')::int, 120);
  v_per_hour int := coalesce((private.setting('security') ->> 'public_reads_per_hour')::int, 2000);
  v_min int;
  v_hour int;
begin
  if coalesce((select auth.role()), '') = 'service_role' then
    return;  -- Edge Functions apply their own limits
  end if;
  if v_ip is not null and (select id from private.active_block('ip', v_ip)) is not null then
    perform private.raise_error(403, 'blocked', 'Access from this network is blocked. Contact support.');
  end if;
  if v_key is null then
    return;
  end if;
  v_min := private.rate_limit_count('public_read_m', v_key, interval '1 minute');
  v_hour := private.rate_limit_count('public_read_h', v_key, interval '1 hour');
  if v_min = v_per_min or v_hour = v_per_hour then
    -- The last call allowed in this window: record it now, because the
    -- refused calls that follow roll back whatever they write.
    perform private.log_security_event('scraping', 'warning', (select auth.uid()), null, v_ip, null, null,
      jsonb_build_object('fn', p_fn, 'limit', case when v_min = v_per_min then 'minute' else 'hour' end), 'blocked');
  end if;
  if v_min > v_per_min or v_hour > v_per_hour then
    perform private.raise_error(409, 'rate_limited', 'Too many requests. Please wait a minute.');
  end if;
end;
$$;

-- platform_settings.security (merged, so a re-run keeps edited values).
insert into public.platform_settings (key, description, value)
values ('security', 'Security limits and switches (scraping limits, admin/owner MFA requirement)', jsonb_build_object(
  'public_reads_per_minute', 120,
  'public_reads_per_hour', 2000,
  'mfa_required', false))
on conflict (key) do update set value = jsonb_build_object(
  'public_reads_per_minute', 120, 'public_reads_per_hour', 2000, 'mfa_required', false) || public.platform_settings.value;

-- Moves each public read RPC to private.<name>__impl and puts a wrapper
-- with the same signature in its place that runs guard_public_read first.
-- Grants stay as they were (anon/authenticated). Re-running skips wrappers
-- that already exist.
do $$
declare
  r record;
  v_args text;
  v_call text;
  v_ret text;
  v_setof boolean;
  v_impl text;
  v_grants text;
begin
  for r in
    select p.oid, p.proname
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('search_stations', 'search_stations_along_route', 'map_stations', 'get_public_station',
                         'get_station_slots', 'search_areas', 'get_station_reviews', 'check_station_availability',
                         'check_slot_availability', 'find_nearby_garages', 'get_booking_terms', 'list_connector_types',
                         'list_ev_models')
       and p.prosecdef  -- an invoker function relies on RLS; it must not gain definer rights
       and pg_get_functiondef(p.oid) !~ 'guard_public_read'
  loop
    v_impl := r.proname || '__impl';
    v_args := pg_get_function_arguments(r.oid);
    v_ret := pg_get_function_result(r.oid);
    v_setof := v_ret ~* '^(setof|table)';
    select string_agg(format('%I => %I', a.name, a.name), ', ' order by a.ord)
      into v_call
      from unnest((select proargnames from pg_proc where oid = r.oid), (select proargmodes from pg_proc where oid = r.oid))
           with ordinality as a(name, mode, ord)
     where coalesce(a.mode, 'i') in ('i', 'b', 'v');
    if v_call is null then
      -- proargmodes is null when every argument is IN.
      select string_agg(format('%I => %I', a.name, a.name), ', ' order by a.ord)
        into v_call
        from unnest((select proargnames from pg_proc where oid = r.oid)) with ordinality as a(name, ord);
    end if;
    select string_agg(distinct g.grantee, ', ')
      into v_grants
      from information_schema.routine_privileges g
     where g.specific_schema = 'public' and g.routine_name = r.proname and g.privilege_type = 'EXECUTE'
       and g.grantee in ('anon', 'authenticated', 'service_role');

    execute format('drop function if exists private.%I(%s)', v_impl, pg_get_function_identity_arguments(r.oid));
    execute format('alter function public.%I(%s) set schema private', r.proname, pg_get_function_identity_arguments(r.oid));
    execute format('alter function private.%I(%s) rename to %I', r.proname, pg_get_function_identity_arguments(r.oid), v_impl);
    execute format(
      'create function public.%I(%s) returns %s language plpgsql volatile security definer set search_path = '''' as $f$ '
      || 'begin perform private.guard_public_read(%L); %s end; $f$',
      r.proname, v_args, v_ret, r.proname,
      case when v_setof then format('return query select * from private.%I(%s);', v_impl, coalesce(v_call, ''))
           else format('return private.%I(%s);', v_impl, coalesce(v_call, '')) end);
    execute format('revoke all on function public.%I(%s) from public', r.proname, pg_get_function_identity_arguments(r.oid));
    if v_grants is not null then
      execute format('grant execute on function public.%I(%s) to %s', r.proname, pg_get_function_identity_arguments(r.oid), v_grants);
    end if;
  end loop;
end;
$$;

-------------------------------------------------------------------------------
-- Admin RPCs (Suspicious activity page)
-------------------------------------------------------------------------------

create or replace function public.admin_security_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.read');
  return jsonb_build_object(
    'last_24h', coalesce((select jsonb_object_agg(kind, n) from (
        select kind, sum(occurrences)::int n from public.security_events
         where last_seen_at > now() - interval '24 hours' group by kind) x), '{}'::jsonb),
    'critical_open', (select count(*) from public.security_events where severity = 'critical' and reviewed_at is null),
    'unreviewed', (select count(*) from public.security_events where reviewed_at is null),
    'active_blocks', (select count(*) from public.security_blocks where lifted_at is null and (expires_at is null or expires_at > now())),
    'failed_logins_24h', (select count(*) from public.login_attempts where not success and created_at > now() - interval '24 hours'));
end;
$$;

create or replace function public.admin_list_security_events(
  p_kind text default null, p_severity text default null, p_unreviewed_only boolean default false,
  p_limit int default 100, p_offset int default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.read');
  return coalesce((
    select jsonb_agg(to_jsonb(e) || jsonb_build_object('user_name', p.full_name) order by e.last_seen_at desc)
      from (select * from public.security_events
             where (p_kind is null or kind = p_kind or kind like p_kind || '.%')
               and (p_severity is null or severity = p_severity)
               and (not coalesce(p_unreviewed_only, false) or reviewed_at is null)
             order by last_seen_at desc
             limit least(greatest(coalesce(p_limit, 100), 1), 500) offset greatest(coalesce(p_offset, 0), 0)) e
      left join public.profiles p on p.id = e.user_id), '[]'::jsonb);
end;
$$;

create or replace function public.admin_review_security_event(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.manage');
  update public.security_events set reviewed_at = now(), reviewed_by = (select auth.uid()) where id = p_id;
  if not found then
    perform private.raise_error(404, 'event_not_found');
  end if;
  perform private.write_audit('security.event_reviewed', 'security_events', p_id::text, null, null, null);
end;
$$;

create or replace function public.admin_list_security_blocks(p_active_only boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.read');
  return coalesce((
    select jsonb_agg(to_jsonb(b) || jsonb_build_object(
             'active', b.lifted_at is null and (b.expires_at is null or b.expires_at > now()),
             'created_by_name', p.full_name) order by b.created_at desc)
      from (select * from public.security_blocks
             where not coalesce(p_active_only, true)
                or (lifted_at is null and (expires_at is null or expires_at > now()))
             order by created_at desc limit 500) b
      left join public.profiles p on p.id = b.created_by), '[]'::jsonb);
end;
$$;

create or replace function public.admin_block(p_kind text, p_value text, p_reason text, p_hours int default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_value text := lower(trim(coalesce(p_value, '')));
begin
  perform private.require_platform_permission('security.manage');
  if p_kind not in ('ip', 'phone', 'email', 'user', 'device') then
    perform private.raise_error(422, 'invalid_kind');
  end if;
  if v_value = '' or char_length(v_value) > 200
     or (p_kind = 'ip' and v_value !~ '^[0-9a-f.:]{3,64}$')
     or (p_kind = 'email' and v_value !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')
     or (p_kind = 'phone' and v_value !~ '^\+?[0-9]{8,15}$')
     or (p_kind = 'user' and v_value !~ '^[0-9a-f-]{36}$') then
    perform private.raise_error(422, 'invalid_value', 'That value does not look right for this type');
  end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required');
  end if;
  if p_kind = 'user' and exists (select 1 from public.platform_staff where user_id = v_value::uuid and is_active)
     and v_value::uuid = (select auth.uid()) then
    perform private.raise_error(422, 'cannot_block_self');
  end if;
  v_id := private.add_block(p_kind, v_value, trim(p_reason),
                            case when p_hours is null or p_hours <= 0 then null else now() + make_interval(hours => least(p_hours, 24 * 365)) end,
                            false);
  perform private.write_audit('security.block', 'security_blocks', v_id::text, null,
    jsonb_build_object('kind', p_kind, 'value', private.mask_subject(v_value), 'hours', p_hours), p_reason);
  return v_id;
end;
$$;

create or replace function public.admin_unblock(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.manage');
  update public.security_blocks set lifted_at = now(), lifted_by = (select auth.uid())
   where id = p_id and lifted_at is null;
  if not found then
    perform private.raise_error(404, 'block_not_found');
  end if;
  perform private.write_audit('security.unblock', 'security_blocks', p_id::text, null, null, null);
end;
$$;

create or replace function public.admin_list_login_attempts(p_email text default null, p_failed_only boolean default false, p_limit int default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('security.read');
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'email', a.email, 'app', a.app, 'ip', a.ip, 'device_id', a.device_id,
                                        'success', a.success, 'reason', a.reason, 'created_at', a.created_at)
                     order by a.created_at desc)
      from (select * from public.login_attempts
             where (p_email is null or email = lower(trim(p_email)))
               and (not coalesce(p_failed_only, false) or not success)
             order by created_at desc
             limit least(greatest(coalesce(p_limit, 100), 1), 500)) a), '[]'::jsonb);
end;
$$;

-------------------------------------------------------------------------------
-- Clean-up (runs with the other daily jobs)
-------------------------------------------------------------------------------

create or replace function public.security_cleanup()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_counters int;
  v_nonces int;
  v_attempts int;
  v_events int;
begin
  delete from private.rate_counters where window_start < now() - interval '2 days';
  get diagnostics v_counters = row_count;
  delete from private.request_nonces where created_at < now() - interval '1 day';
  get diagnostics v_nonces = row_count;
  delete from public.login_attempts where created_at < now() - interval '90 days';
  get diagnostics v_attempts = row_count;
  delete from public.security_events where last_seen_at < now() - interval '180 days';
  get diagnostics v_events = row_count;
  return jsonb_build_object('counters', v_counters, 'nonces', v_nonces, 'login_attempts', v_attempts, 'events', v_events);
end;
$$;

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'chargekaro-security-cleanup';
    perform cron.schedule('chargekaro-security-cleanup', '17 3 * * *', 'select public.security_cleanup()');
  end if;
exception when others then
  raise notice 'security cleanup cron not scheduled: %', sqlerrm;
end;
$$;

-------------------------------------------------------------------------------
-- Access token hook (enable in the dashboard)
-------------------------------------------------------------------------------

-- Refuses a token when the user is blocked, or when an email that is
-- locked out signs in with a password (even straight against Supabase Auth,
-- bypassing the secure-login function).
create or replace function public.custom_access_token_hook(event jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := nullif(event ->> 'user_id', '')::uuid;
  v_email text;
begin
  if v_user is not null and (select id from private.active_block('user', v_user::text)) is not null then
    return jsonb_build_object('error', jsonb_build_object('http_code', 403,
      'message', 'This account is blocked. Contact ChargeKaro support.'));
  end if;
  if coalesce(event ->> 'authentication_method', '') = 'password' then
    select lower(email) into v_email from auth.users where id = v_user;
    if v_email is not null and (select id from private.active_block('email', v_email)) is not null then
      return jsonb_build_object('error', jsonb_build_object('http_code', 429,
        'message', 'Too many failed sign-ins. Try again in 15 minutes.'));
    end if;
  end if;
  return jsonb_build_object('claims', event -> 'claims');
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated, service_role;

revoke execute on function
  public.security_record_event(text, text, uuid, text, text, text, text, jsonb, text),
  public.security_check_blocks(text, text, text, uuid, text),
  public.security_rate_limit(text, text, int, int),
  public.security_claim_nonce(text, text),
  public.security_login_precheck(text, text),
  public.security_login_attempt(text, boolean, uuid, text, text, text, text, text),
  public.security_cleanup(),
  public.custom_access_token_hook(jsonb)
  from public, anon, authenticated;
grant execute on function
  public.security_record_event(text, text, uuid, text, text, text, text, jsonb, text),
  public.security_check_blocks(text, text, text, uuid, text),
  public.security_rate_limit(text, text, int, int),
  public.security_claim_nonce(text, text),
  public.security_login_precheck(text, text),
  public.security_login_attempt(text, boolean, uuid, text, text, text, text, text),
  public.security_cleanup()
  to service_role;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    execute 'grant execute on function public.custom_access_token_hook(jsonb) to supabase_auth_admin';
    execute 'grant usage on schema private to supabase_auth_admin';
    execute 'grant execute on function private.active_block(text, text) to supabase_auth_admin';
  end if;
end;
$$;

revoke execute on function
  public.admin_security_overview(), public.admin_list_security_events(text, text, boolean, int, int),
  public.admin_review_security_event(uuid), public.admin_list_security_blocks(boolean),
  public.admin_block(text, text, text, int), public.admin_unblock(uuid),
  public.admin_list_login_attempts(text, boolean, int)
  from public, anon;
grant execute on function
  public.admin_security_overview(), public.admin_list_security_events(text, text, boolean, int, int),
  public.admin_review_security_event(uuid), public.admin_list_security_blocks(boolean),
  public.admin_block(text, text, text, int), public.admin_unblock(uuid),
  public.admin_list_login_attempts(text, boolean, int)
  to authenticated;
