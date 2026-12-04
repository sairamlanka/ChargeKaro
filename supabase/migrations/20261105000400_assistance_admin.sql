-- Roadside assistance, part 4: admin panel RPCs to verify and manage garages
-- and to follow and cancel roadside requests.

create or replace function private.garage_stats_json(p_garage uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'offers', count(*),
    'accepted', count(*) filter (where o.status in ('accepted', 'cancelled')),
    'rejected', count(*) filter (where o.status = 'rejected'),
    'ignored', count(*) filter (where o.status = 'expired'),
    'garage_cancellations', (select count(*) from public.assistance_cancellations c
                              where c.garage_id = p_garage and c.cancelled_by = 'garage'),
    'completed', (select count(*) from public.assistance_requests r
                   where r.assigned_garage_id = p_garage and r.status = 'completed'),
    'active_jobs', private.garage_active_jobs(p_garage),
    'avg_accept_seconds', round(avg(extract(epoch from o.responded_at - o.sent_at))
                                filter (where o.status in ('accepted', 'cancelled')))::int
  )
  from public.assistance_offers o where o.garage_id = p_garage;
$$;

create or replace function public.admin_list_garages(p_status text default null, p_search text default null, p_limit int default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(lower(trim(coalesce(p_search, ''))), '');
begin
  perform private.require_platform_permission('garages.manage');
  return coalesce((
    select jsonb_agg(x order by x ->> 'sort_key' desc)
      from (
        select private.garage_json(g) - 'documents'
               || jsonb_build_object(
                    'business_status', b.status,
                    'owner_email', b.contact_email,
                    'document_count', (select count(*) from public.garage_documents d where d.garage_id = g.id),
                    'stats', private.garage_stats_json(g.id),
                    'sort_key', to_char(coalesce(g.submitted_at, g.created_at), 'YYYYMMDDHH24MISS')) as x
          from public.garages g
          join public.businesses b on b.id = g.business_id
         where (p_status is null or p_status = '' or g.status::text = p_status)
           and (v_search is null
                or lower(g.name) like '%' || v_search || '%'
                or lower(g.city) like '%' || v_search || '%'
                or lower(coalesce(b.display_name, b.legal_name)) like '%' || v_search || '%'
                or g.contact_phone like '%' || v_search || '%')
         order by coalesce(g.submitted_at, g.created_at) desc
         limit least(greatest(coalesce(p_limit, 200), 1), 500)
      ) s), '[]'::jsonb);
end;
$$;

create or replace function public.admin_get_garage(p_garage_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
begin
  perform private.require_platform_permission('garages.manage');
  select * into v_garage from public.garages where id = p_garage_id;
  if not found then
    perform private.raise_error(404, 'garage_not_found');
  end if;
  return private.garage_json(v_garage) || jsonb_build_object(
    'business', (select jsonb_build_object('id', b.id, 'name', coalesce(b.display_name, b.legal_name),
                                           'legal_name', b.legal_name, 'status', b.status,
                                           'contact_email', b.contact_email, 'contact_phone', b.contact_phone,
                                           'capabilities', to_jsonb(b.capabilities))
                   from public.businesses b where b.id = v_garage.business_id),
    'stats', private.garage_stats_json(v_garage.id),
    'members', (select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'full_name', p.full_name, 'email', p.email)), '[]'::jsonb)
                  from public.business_members m join public.profiles p on p.id = m.user_id
                 where m.business_id = v_garage.business_id and m.status = 'active'
                   and (m.role = 'owner' or exists (select 1 from public.garage_assignments a
                                                     where a.member_id = m.id and a.garage_id = v_garage.id))),
    'recent_reviews', (select coalesce(jsonb_agg(jsonb_build_object('rating', v.rating, 'comment', v.comment,
                                                                    'created_at', v.created_at) order by v.created_at desc), '[]'::jsonb)
                         from (select * from public.assistance_reviews where garage_id = v_garage.id
                                order by created_at desc limit 20) v),
    'recent_cancellations', (select coalesce(jsonb_agg(jsonb_build_object('reason_code', c.reason_code, 'note', c.note,
                                                                          'stage', c.stage, 'created_at', c.created_at)
                                                       order by c.created_at desc), '[]'::jsonb)
                               from (select * from public.assistance_cancellations
                                      where garage_id = v_garage.id and cancelled_by = 'garage'
                                      order by created_at desc limit 20) c)
  );
end;
$$;

-- verify | reject | suspend | reactivate. Verifying also approves the
-- submitted documents and activates a business that was still pending.
create or replace function public.admin_set_garage_status(p_garage_id uuid, p_action text, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_garage public.garages;
  v_before public.garage_status;
  v_to public.garage_status;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
  v_title text;
  v_body text;
begin
  perform private.require_platform_permission('garages.manage');
  select * into v_garage from public.garages where id = p_garage_id for update;
  if not found then
    perform private.raise_error(404, 'garage_not_found');
  end if;
  v_before := v_garage.status;
  case p_action
    when 'verify' then
      if v_garage.status not in ('pending_verification', 'rejected') then
        perform private.raise_error(409, 'invalid_status', 'Only submitted garages can be verified');
      end if;
      v_to := 'active';
    when 'reject' then
      if v_garage.status <> 'pending_verification' then
        perform private.raise_error(409, 'invalid_status', 'Only submitted garages can be rejected');
      end if;
      v_to := 'rejected';
    when 'suspend' then
      if v_garage.status <> 'active' then
        perform private.raise_error(409, 'invalid_status', 'Only active garages can be suspended');
      end if;
      v_to := 'suspended';
    when 'reactivate' then
      if v_garage.status <> 'suspended' then
        perform private.raise_error(409, 'invalid_status', 'Only suspended garages can be reactivated');
      end if;
      v_to := 'active';
    else
      perform private.raise_error(422, 'invalid_action');
  end case;
  if p_action in ('reject', 'suspend') and v_reason is null then
    perform private.raise_error(422, 'reason_required', 'Give a reason the business will see');
  end if;

  update public.garages
     set status = v_to, status_reason = v_reason, status_changed_at = now(), status_changed_by = (select auth.uid()),
         verified_at = case when p_action = 'verify' then now() else verified_at end,
         verified_by = case when p_action = 'verify' then (select auth.uid()) else verified_by end,
         is_online = case when v_to = 'active' then is_online else false end
   where id = p_garage_id
  returning * into v_garage;

  if p_action = 'verify' then
    update public.garage_documents
       set review_status = 'approved', reviewed_by = (select auth.uid()), reviewed_at = now()
     where garage_id = p_garage_id and review_status = 'pending';
    update public.businesses
       set status = 'active', status_changed_at = now(), status_changed_by = (select auth.uid())
     where id = v_garage.business_id and status = 'pending_verification';
    update public.businesses
       set capabilities = (select array_agg(distinct c order by c) from unnest(capabilities || array['garage']) c)
     where id = v_garage.business_id and not ('garage' = any (capabilities));
  end if;

  perform private.write_audit('garage.' || p_action, 'garages', p_garage_id::text,
    jsonb_build_object('status', v_before), jsonb_build_object('status', v_to), v_reason);

  v_title := case p_action
    when 'verify' then 'Garage verified'
    when 'reject' then 'Garage needs changes'
    when 'suspend' then 'Garage suspended'
    else 'Garage reactivated' end;
  v_body := case p_action
    when 'verify' then v_garage.name || ' is verified. Switch it online to start receiving roadside requests.'
    when 'reactivate' then v_garage.name || ' can receive roadside requests again.'
    else v_garage.name || ': ' || v_reason end;
  perform private.notify_business(v_garage.business_id, null, null, 'assistance', 'garage.' || p_action, v_title, v_body,
    jsonb_build_object('garage_id', p_garage_id, 'route', '/garages/' || p_garage_id::text));
  return private.garage_json(v_garage);
end;
$$;

create or replace function public.admin_review_garage_document(p_document_id uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('garages.manage');
  if not p_approve and nullif(trim(coalesce(p_note, '')), '') is null then
    perform private.raise_error(422, 'reason_required');
  end if;
  update public.garage_documents
     set review_status = case when p_approve then 'approved' else 'rejected' end,
         review_note = nullif(left(trim(coalesce(p_note, '')), 500), ''),
         reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_document_id;
  if not found then
    perform private.raise_error(404, 'document_not_found');
  end if;
end;
$$;

create or replace function private.assistance_admin_row(r public.assistance_requests)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id,
    'reference', r.reference,
    'status', r.status,
    'breakdown_type', r.breakdown_type,
    'vehicle_type', r.vehicle_type,
    'vehicle_make_model', r.vehicle_make_model,
    'address_text', r.address_text,
    'latitude', r.latitude,
    'longitude', r.longitude,
    'search_radius_km', r.search_radius_km,
    'round', r.round,
    'customer_name', coalesce(r.contact_name, p.full_name),
    'customer_phone', r.contact_phone,
    'garage_id', coalesce(r.assigned_garage_id,
                          (select c.garage_id from public.assistance_cancellations c
                            where c.request_id = r.id and c.garage_id is not null order by c.created_at desc limit 1)),
    'garage_name', (select g.name from public.garages g
                     where g.id = coalesce(r.assigned_garage_id,
                                           (select c.garage_id from public.assistance_cancellations c
                                             where c.request_id = r.id and c.garage_id is not null
                                             order by c.created_at desc limit 1))),
    'garages_notified', (select count(distinct o.garage_id) from public.assistance_offers o where o.request_id = r.id),
    'accept_seconds', case when r.accepted_at is not null
                        then round(extract(epoch from r.accepted_at - r.created_at))::int end,
    'eta_minutes', r.eta_minutes,
    'estimate_amount_paise', r.estimate_amount_paise,
    'final_amount_paise', r.final_amount_paise,
    'rating', (select v.rating from public.assistance_reviews v where v.request_id = r.id),
    'created_at', r.created_at,
    'updated_at', r.updated_at,
    'closed_at', r.closed_at
  )
  from public.profiles p where p.id = r.customer_id;
$$;

create or replace function public.admin_list_assistance_requests(
  p_status text default null, p_from timestamptz default null, p_to timestamptz default null,
  p_search text default null, p_limit int default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(lower(trim(coalesce(p_search, ''))), '');
begin
  perform private.require_platform_permission('assistance.read_all');
  return coalesce((
    select jsonb_agg(private.assistance_admin_row(r) order by r.created_at desc)
      from (select q.* from public.assistance_requests q
             where (p_status is null or p_status = ''
                    or (p_status = 'open' and q.status in ('searching', 'no_response', 'accepted', 'on_the_way', 'arrived',
                                                           'inspection_started', 'estimate_shared', 'service_in_progress',
                                                           'garage_cancelled'))
                    or (p_status = 'cancelled' and q.status in ('cancelled_by_customer', 'cancelled_by_admin', 'garage_cancelled', 'expired'))
                    or q.status::text = p_status)
               and (p_from is null or q.created_at >= p_from)
               and (p_to is null or q.created_at < p_to)
               and (v_search is null
                    or lower(q.reference) like '%' || v_search || '%'
                    or q.contact_phone like '%' || v_search || '%'
                    or lower(coalesce(q.address_text, '')) like '%' || v_search || '%'
                    or exists (select 1 from public.garages g where g.id = q.assigned_garage_id
                                and lower(g.name) like '%' || v_search || '%'))
             order by q.created_at desc
             limit least(greatest(coalesce(p_limit, 200), 1), 1000)) r), '[]'::jsonb);
end;
$$;

create or replace function public.admin_get_assistance_request(p_request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
begin
  perform private.require_platform_permission('assistance.read_all');
  select * into v from public.assistance_requests where id = p_request_id;
  if not found then
    perform private.raise_error(404, 'request_not_found');
  end if;
  return private.assistance_admin_row(v) || jsonb_build_object(
    'description', v.description,
    'vehicle_number', v.vehicle_number,
    'landmark', v.landmark,
    'location_source', v.location_source,
    'location_accuracy_m', v.location_accuracy_m,
    'estimate_note', v.estimate_note,
    'estimate_status', v.estimate_status,
    'review', (select jsonb_build_object('rating', x.rating, 'comment', x.comment, 'created_at', x.created_at)
                 from public.assistance_reviews x where x.request_id = v.id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object(
                  'from_status', e.from_status, 'to_status', e.to_status, 'actor_kind', e.actor_kind, 'note', e.note,
                  'garage_name', (select g.name from public.garages g where g.id = e.garage_id),
                  'created_at', e.created_at) order by e.id), '[]'::jsonb)
                 from public.assistance_events e where e.request_id = v.id),
    'offers', (select coalesce(jsonb_agg(jsonb_build_object(
                  'garage_id', o.garage_id, 'garage_name', g.name, 'round', o.round, 'distance_km', o.distance_km,
                  'status', o.status, 'sent_at', o.sent_at, 'responded_at', o.responded_at,
                  'reject_reason', o.reject_reason) order by o.round, o.distance_km), '[]'::jsonb)
                 from public.assistance_offers o join public.garages g on g.id = o.garage_id
                where o.request_id = v.id),
    'cancellations', (select coalesce(jsonb_agg(jsonb_build_object(
                         'cancelled_by', c.cancelled_by, 'reason_code', c.reason_code, 'note', c.note, 'stage', c.stage,
                         'garage_name', (select g.name from public.garages g where g.id = c.garage_id),
                         'created_at', c.created_at) order by c.created_at), '[]'::jsonb)
                        from public.assistance_cancellations c where c.request_id = v.id)
  );
end;
$$;

create or replace function public.admin_cancel_assistance_request(p_request_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.assistance_requests;
  r record;
begin
  perform private.require_platform_permission('assistance.override');
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    perform private.raise_error(422, 'reason_required');
  end if;
  v := private.lock_assistance_request(p_request_id);
  if not (v.status = any (private.assistance_open_statuses())) then
    perform private.raise_error(409, 'invalid_status', 'This request is already closed');
  end if;
  insert into public.assistance_cancellations (request_id, garage_id, cancelled_by, actor_id, reason_code, note, stage)
  values (v.id, v.assigned_garage_id, 'admin', (select auth.uid()), 'admin', left(trim(p_reason), 500), v.status);
  for r in
    update public.assistance_offers set status = 'withdrawn'
     where request_id = v.id and status = 'pending' returning garage_id
  loop
    perform private.notify_garage(r.garage_id, 'assistance.offer_withdrawn', 'Request cancelled',
      'This roadside request was closed by ChargeKaro support.', jsonb_build_object('request_id', v.id, 'route', '/requests'));
  end loop;
  if v.assigned_garage_id is not null then
    perform private.notify_garage(v.assigned_garage_id, 'assistance.cancelled', 'Job cancelled by support',
      'Job ' || v.reference || ': ' || trim(p_reason), jsonb_build_object('request_id', v.id, 'route', '/requests'));
  end if;
  update public.assistance_requests
     set status = 'cancelled_by_admin', closed_at = now(), assigned_garage_id = null
   where id = v.id;
  delete from public.garage_live_locations where request_id = v.id;
  perform private.log_assistance_event(v.id, v.status, 'cancelled_by_admin', 'admin', v.assigned_garage_id, trim(p_reason));
  perform private.notify(v.customer_id, 'assistance', 'assistance.cancelled_by_admin', 'Roadside request closed',
    trim(p_reason), jsonb_build_object('request_id', v.id, 'route', '/assistance/' || v.id::text));
  perform private.write_audit('assistance.cancel', 'assistance_requests', v.id::text,
    jsonb_build_object('status', v.status), jsonb_build_object('status', 'cancelled_by_admin'), trim(p_reason));
  select * into v from public.assistance_requests where id = p_request_id;
  return private.assistance_admin_row(v);
end;
$$;

create or replace function public.admin_assistance_stats(p_from timestamptz default null, p_to timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('assistance.read_all');
  return (
    with q as (
      select * from public.assistance_requests
       where (p_from is null or created_at >= p_from) and (p_to is null or created_at < p_to)
    )
    select jsonb_build_object(
      'total', (select count(*) from q),
      'open', (select count(*) from q where status in ('searching', 'no_response', 'accepted', 'on_the_way', 'arrived',
                                                        'inspection_started', 'estimate_shared', 'service_in_progress',
                                                        'garage_cancelled')),
      'searching', (select count(*) from q where status = 'searching'),
      'completed', (select count(*) from q where status = 'completed'),
      'cancelled_by_customer', (select count(*) from q where status = 'cancelled_by_customer'),
      'cancelled_by_admin', (select count(*) from q where status = 'cancelled_by_admin'),
      'expired', (select count(*) from q where status = 'expired'),
      'garage_cancellations', (select count(*) from public.assistance_cancellations c
                                where c.cancelled_by = 'garage' and c.request_id in (select id from q)),
      'accepted_share', (select round(100.0 * count(*) filter (where accepted_at is not null or status = 'completed')
                                      / nullif(count(*), 0), 1) from q),
      'avg_accept_seconds', (select round(avg(extract(epoch from accepted_at - created_at)))::int
                               from q where accepted_at is not null),
      'avg_rating', (select round(avg(v.rating)::numeric, 2) from public.assistance_reviews v
                      where v.request_id in (select id from q)),
      'garages_active', (select count(*) from public.garages where status = 'active'),
      'garages_online', (select count(*) from public.garages where status = 'active' and is_online),
      'garages_pending', (select count(*) from public.garages where status = 'pending_verification')
    ));
end;
$$;

revoke execute on function
  private.garage_stats_json(uuid),
  private.assistance_admin_row(public.assistance_requests)
from public, anon, authenticated;

revoke execute on function
  public.admin_list_garages(text, text, int),
  public.admin_get_garage(uuid),
  public.admin_set_garage_status(uuid, text, text),
  public.admin_review_garage_document(uuid, boolean, text),
  public.admin_list_assistance_requests(text, timestamptz, timestamptz, text, int),
  public.admin_get_assistance_request(uuid),
  public.admin_cancel_assistance_request(uuid, text),
  public.admin_assistance_stats(timestamptz, timestamptz)
from public, anon;

grant execute on function
  public.admin_list_garages(text, text, int),
  public.admin_get_garage(uuid),
  public.admin_set_garage_status(uuid, text, text),
  public.admin_review_garage_document(uuid, boolean, text),
  public.admin_list_assistance_requests(text, timestamptz, timestamptz, text, int),
  public.admin_get_assistance_request(uuid),
  public.admin_cancel_assistance_request(uuid, text),
  public.admin_assistance_stats(timestamptz, timestamptz)
to authenticated;
