-- "Offline until" for roadside garages, like an out-of-office: the owner
-- closes for an emergency or a holiday and picks when to come back. The
-- garage gets no requests until then and is switched back online by the
-- per-minute job. Turning online by hand ends it early. Outside that, a
-- garage that is online gets requests only during its opening hours
-- (unchanged: private.eligible_garages checks garage_open_now).

alter table public.garages add column offline_until timestamptz;


create or replace function private.garage_json(g public.garages)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', g.id,
    'business_id', g.business_id,
    'business_name', (select coalesce(b.display_name, b.legal_name) from public.businesses b where b.id = g.business_id),
    'name', g.name,
    'description', g.description,
    'address_line1', g.address_line1,
    'address_line2', g.address_line2,
    'city', g.city,
    'district', g.district,
    'state', g.state,
    'postal_code', g.postal_code,
    'latitude', g.latitude,
    'longitude', g.longitude,
    'contact_phone', g.contact_phone,
    'services', to_jsonb(g.services),
    'vehicle_types', to_jsonb(g.vehicle_types),
    'max_active_jobs', g.max_active_jobs,
    'opens_at', to_char(g.opens_at, 'HH24:MI'),
    'closes_at', to_char(g.closes_at, 'HH24:MI'),
    'is_online', g.is_online,
    'open_now', private.garage_open_now(g.opens_at, g.closes_at),
    'auto_paused_at', g.auto_paused_at,
    'offline_until', g.offline_until,
    'status', g.status,
    'status_reason', g.status_reason,
    'submitted_at', g.submitted_at,
    'verified_at', g.verified_at,
    'avg_rating', g.avg_rating,
    'rating_count', g.rating_count,
    'created_at', g.created_at,
    'documents', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', d.id, 'doc_type', d.doc_type, 'storage_path', d.storage_path, 'file_name', d.file_name,
                    'review_status', d.review_status, 'review_note', d.review_note, 'created_at', d.created_at)
                    order by d.created_at), '[]'::jsonb)
                    from public.garage_documents d where d.garage_id = g.id)
  );
$$;


create or replace function public.set_garage_online(p_garage_id uuid, p_online boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  perform private.require_garage_permission(p_garage_id, 'assist.respond');
  select * into v_garage from public.garages where id = p_garage_id for update;
  if p_online and v_garage.status <> 'active' then
    perform private.raise_error(409, 'garage_not_verified', 'The garage can go online after it is verified');
  end if;
  update public.garages
     set is_online = coalesce(p_online, false),
         online_changed_at = case when is_online is distinct from coalesce(p_online, false) then now() else online_changed_at end,
         last_seen_at = now(),
         consecutive_ignored = case when p_online then 0 else consecutive_ignored end,
         auto_paused_at = case when p_online then null else auto_paused_at end,
         -- Either way the owner decided now: any "offline until" ends.
         offline_until = null
   where id = p_garage_id
  returning * into v_garage;
  return private.garage_json(v_garage);
end;
$$;

-- Offline until p_until (at most 30 days ahead), then back online on its own.
create or replace function public.set_garage_offline_until(p_garage_id uuid, p_until timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  perform private.require_garage_permission(p_garage_id, 'assist.respond');
  if p_until is null or p_until <= now() + interval '1 minute' or p_until > now() + interval '30 days' then
    perform private.raise_error(422, 'invalid_offline_until', 'Pick a time between now and 30 days ahead');
  end if;
  select * into v_garage from public.garages where id = p_garage_id for update;
  if v_garage.status <> 'active' then
    perform private.raise_error(409, 'garage_not_verified', 'The garage can go online after it is verified');
  end if;
  update public.garages
     set is_online = false,
         online_changed_at = case when is_online then now() else online_changed_at end,
         offline_until = p_until,
         auto_paused_at = null,
         consecutive_ignored = 0
   where id = p_garage_id
  returning * into v_garage;
  return private.garage_json(v_garage);
end;
$$;

-- Garages whose "offline until" has passed go back online.
create or replace function private.resume_offline_garages()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_count int := 0;
begin
  for r in
    update public.garages
       set is_online = true, offline_until = null, online_changed_at = now(), consecutive_ignored = 0
     where offline_until is not null and offline_until <= now() and status = 'active'
    returning id
  loop
    perform private.notify_garage(r.id, 'assistance.back_online', 'Back online',
      'Your garage is receiving roadside requests again during opening hours.',
      jsonb_build_object('route', '/garages/' || r.id::text),
      'assistance.back_online:' || r.id::text || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
    v_count := v_count + 1;
  end loop;
  -- A garage suspended while away stays offline; just clear the date.
  update public.garages set offline_until = null where offline_until is not null and offline_until <= now();
  return v_count;
end;
$$;

create or replace function public.run_assistance_jobs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_rounds int := 0;
  v_closed int := 0;
  v_idle int := private.assistance_setting_int('assistance_idle_close_minutes', 30, 5, 1440);
  v_resumed int;
begin
  v_resumed := private.resume_offline_garages();
  for r in select id from public.assistance_requests where status = 'searching' and round_expires_at <= now() loop
    perform private.lock_assistance_request(r.id);
    v_rounds := v_rounds + 1;
  end loop;
  for r in
    select id, status, customer_id from public.assistance_requests
     where status in ('no_response', 'garage_cancelled') and updated_at < now() - make_interval(mins => v_idle)
     for update skip locked
  loop
    update public.assistance_requests set status = 'expired', closed_at = now() where id = r.id;
    insert into public.assistance_cancellations (request_id, cancelled_by, reason_code, note, stage)
    values (r.id, 'system', 'timed_out', 'No garage was found in time', r.status);
    perform private.log_assistance_event(r.id, r.status, 'expired', 'system', null, 'Closed after waiting');
    perform private.notify(r.customer_id, 'assistance', 'assistance.expired', 'Roadside request closed',
      'We could not find a garage in time. You can ask again any time.',
      jsonb_build_object('request_id', r.id, 'route', '/assistance/' || r.id::text));
    v_closed := v_closed + 1;
  end loop;
  return jsonb_build_object('rounds_closed', v_rounds, 'requests_expired', v_closed, 'garages_resumed', v_resumed);
end;
$$;

revoke all on function public.set_garage_offline_until(uuid, timestamptz) from public, anon;
grant execute on function public.set_garage_offline_until(uuid, timestamptz) to authenticated;
revoke all on function private.resume_offline_garages() from public, anon, authenticated;
