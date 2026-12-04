-- Customer support, part 2: tickets, the customer_support role's permissions
-- and the 15-minute "not accepted" escalation.
--
-- Flow
--   1. A signed-in customer raises a ticket in the ChargeKaro app (optionally
--      about one of their bookings). It joins the queue (status 'open').
--   2. Support staff see the queue in the Admin app and accept a ticket. Only
--      one person can accept it (row lock); it is then theirs ('in_progress').
--   3. They reply (customer sees it), add internal notes (customer does not),
--      ask for more information ('waiting_customer'), resolve or close it.
--      A customer reply moves the ticket back to 'in_progress'; replying to a
--      resolved ticket within 7 days reopens it.
--   4. A ticket still unaccepted 15 minutes after it entered the queue
--      (platform_settings.support.accept_sla_minutes) is escalated once: the
--      support-escalations Edge Function emails the support inbox (with CC)
--      and staff who can reassign tickets get an in-app notification.
--
-- Roles (highest first) and what they can do here:
--   platform_admin, super_admin  everything (implicit).
--   admin             read, handle, manage (reassign and act on any ticket).
--   customer_support  read the queue, accept tickets, act on tickets they hold.
--   compliance_reviewer  nothing.
-- All of it is enforced here. Helpers go through has_platform_permission, so
-- the staff 2FA rule (20261120000300: aal2 once a factor is set up, or when
-- security.mfa_required is on) applies to support staff too.
--
-- Customer contact details (phone, email) are shown only to the staff member
-- holding the ticket and to managers, not to everyone reading the queue.
-- Safe to re-run.

-------------------------------------------------------------------------------
-- Permissions and role defaults
-------------------------------------------------------------------------------

insert into public.platform_permissions (code, description) values
  ('support.tickets.read', 'See the customer support ticket queue and tickets'),
  ('support.tickets.handle', 'Accept support tickets, reply to customers and resolve the tickets you hold'),
  ('support.tickets.manage', 'Reassign support tickets and act on any ticket')
on conflict (code) do update set description = excluded.description;

insert into public.platform_role_permissions (role, permission) values
  ('customer_support', 'support.tickets.read'),
  ('customer_support', 'support.tickets.handle'),
  ('admin', 'support.tickets.read'),
  ('admin', 'support.tickets.handle'),
  ('admin', 'support.tickets.manage')
on conflict do nothing;

insert into public.platform_settings (key, description, value)
values ('support', 'Customer support: minutes a ticket may wait in the queue before the escalation email',
        jsonb_build_object('accept_sla_minutes', 15, 'reopen_days', 7))
on conflict (key) do update set value = jsonb_build_object('accept_sla_minutes', 15, 'reopen_days', 7) || public.platform_settings.value;

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique default ('TK' || private.random_code(8)),
  customer_id uuid not null references public.profiles (id) on delete cascade,
  category text not null check (category in ('booking', 'payment', 'refund', 'charging', 'account', 'app', 'other')),
  subject text not null check (char_length(subject) between 3 and 120),
  booking_id uuid references public.bookings (id) on delete set null,
  status text not null default 'open'
    check (status in ('open', 'in_progress', 'waiting_customer', 'resolved', 'closed')),
  assigned_to uuid references public.profiles (id) on delete set null,
  accepted_at timestamptz,
  -- When the ticket (re)entered the queue; the 15-minute clock runs from here.
  queued_at timestamptz not null default now(),
  escalation_claimed_at timestamptz,
  escalated_at timestamptz,
  escalation_email text check (escalation_email is null or escalation_email in ('sent', 'no_provider')),
  resolved_at timestamptz,
  closed_at timestamptz,
  last_message_at timestamptz not null default now(),
  customer_unread boolean not null default false,
  support_unread boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists support_tickets_queue_idx on public.support_tickets (queued_at) where status = 'open';
create index if not exists support_tickets_assignee_idx on public.support_tickets (assigned_to, last_message_at desc);
create index if not exists support_tickets_customer_idx on public.support_tickets (customer_id, created_at desc);
create index if not exists support_tickets_recent_idx on public.support_tickets (last_message_at desc);

drop trigger if exists support_tickets_updated_at on public.support_tickets;
create trigger support_tickets_updated_at before update on public.support_tickets
  for each row execute function private.set_updated_at();

create table if not exists public.support_ticket_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets (id) on delete cascade,
  author_id uuid references public.profiles (id) on delete set null,
  author_kind text not null check (author_kind in ('customer', 'support', 'system')),
  body text not null check (char_length(body) between 1 and 2000),
  -- Internal notes are for staff only; the customer never sees them.
  internal boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists support_ticket_messages_ticket_idx on public.support_ticket_messages (ticket_id, created_at);

comment on table public.support_tickets is
  'Customer support tickets. Written only by the support RPCs; read by the customer who raised it and by staff with support.tickets.read.';

-------------------------------------------------------------------------------
-- RLS: reads only. Every write goes through the RPCs below.
-------------------------------------------------------------------------------

alter table public.support_tickets enable row level security;
alter table public.support_ticket_messages enable row level security;

drop policy if exists support_tickets_select on public.support_tickets;
create policy support_tickets_select on public.support_tickets for select to authenticated using (
  customer_id = (select auth.uid())
  or private.has_platform_permission('support.tickets.read')
);

drop policy if exists support_ticket_messages_select on public.support_ticket_messages;
create policy support_ticket_messages_select on public.support_ticket_messages for select to authenticated using (
  private.has_platform_permission('support.tickets.read')
  or (not internal and exists (select 1 from public.support_tickets t
                                where t.id = ticket_id and t.customer_id = (select auth.uid())))
);

revoke all on public.support_tickets, public.support_ticket_messages from anon, authenticated;
grant select on public.support_tickets, public.support_ticket_messages to authenticated;
grant all on public.support_tickets, public.support_ticket_messages to service_role;

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

create or replace function private.support_setting(p_name text, p_default int)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((private.setting('support') ->> p_name)::int, p_default);
$$;

create or replace function private.support_staff_name(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(nullif(split_part(trim(p.full_name), ' ', 1), ''), 'ChargeKaro support')
    from public.profiles p where p.id = p_user;
$$;

-- The ticket, locked, if the caller may act on it: the holder with
-- support.tickets.handle, or anyone with support.tickets.manage.
create or replace function private.support_ticket_for_action(p_id uuid)
returns public.support_tickets
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
begin
  perform private.require_platform_permission('support.tickets.handle');
  select * into v_t from public.support_tickets where id = p_id for update;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if v_t.assigned_to is distinct from (select auth.uid())
     and not private.has_platform_permission('support.tickets.manage') then
    perform private.raise_error(403, 'not_your_ticket', 'Accept the ticket first, or ask an admin to reassign it');
  end if;
  return v_t;
end;
$$;

create or replace function private.support_ticket_json(p_t public.support_tickets, p_staff boolean)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_t.id,
    'reference', p_t.reference,
    'category', p_t.category,
    'subject', p_t.subject,
    'status', p_t.status,
    'booking_id', p_t.booking_id,
    'booking_reference', (select b.reference from public.bookings b where b.id = p_t.booking_id),
    'created_at', p_t.created_at,
    'accepted_at', p_t.accepted_at,
    'resolved_at', p_t.resolved_at,
    'closed_at', p_t.closed_at,
    'last_message_at', p_t.last_message_at,
    'unread', case when p_staff then p_t.support_unread else p_t.customer_unread end,
    'assignee_name', case when p_t.assigned_to is null then null else private.support_staff_name(p_t.assigned_to) end,
    'last_message', (select left(m.body, 160) from public.support_ticket_messages m
                      where m.ticket_id = p_t.id and (p_staff or not m.internal)
                      order by m.created_at desc limit 1))
  || case when not p_staff then '{}'::jsonb else jsonb_build_object(
    'assigned_to', p_t.assigned_to,
    'assigned_to_me', coalesce(p_t.assigned_to = (select auth.uid()), false),
    'queued_at', p_t.queued_at,
    'waiting_minutes', case when p_t.status = 'open' then floor(extract(epoch from now() - p_t.queued_at) / 60)::int end,
    'overdue', p_t.status = 'open' and p_t.queued_at <= now() - make_interval(mins => private.support_setting('accept_sla_minutes', 15)),
    'escalated_at', p_t.escalated_at,
    'customer_first_name', (select coalesce(nullif(split_part(trim(p.full_name), ' ', 1), ''), 'Customer')
                              from public.profiles p where p.id = p_t.customer_id)) end;
$$;

revoke execute on function
  private.support_setting(text, int),
  private.support_staff_name(uuid),
  private.support_ticket_for_action(uuid),
  private.support_ticket_json(public.support_tickets, boolean)
  from public, anon;

-------------------------------------------------------------------------------
-- Customer RPCs
-------------------------------------------------------------------------------

create or replace function public.create_support_ticket(
  p_category text,
  p_subject text,
  p_message text,
  p_booking_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_subject text := left(trim(coalesce(p_subject, '')), 120);
  v_msg text := left(trim(coalesce(p_message, '')), 2000);
  v_t public.support_tickets;
  v_booking_ref text;
begin
  if v_user is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if p_category is null or p_category not in ('booking', 'payment', 'refund', 'charging', 'account', 'app', 'other') then
    perform private.raise_error(422, 'invalid_category');
  end if;
  if char_length(v_subject) < 3 then
    perform private.raise_error(422, 'subject_required', 'Add a short subject (at least 3 characters)');
  end if;
  if char_length(v_msg) < 10 then
    perform private.raise_error(422, 'message_required', 'Describe the problem (at least 10 characters)');
  end if;
  if p_booking_id is not null then
    select reference into v_booking_ref from public.bookings where id = p_booking_id and customer_id = v_user;
    if not found then
      perform private.raise_error(404, 'booking_not_found');
    end if;
  end if;
  -- Abuse limits: 5 unfinished tickets at a time, 10 new tickets a day.
  if (select count(*) from public.support_tickets
       where customer_id = v_user and status not in ('resolved', 'closed')) >= 5 then
    perform private.raise_error(409, 'too_many_open_tickets', 'You already have 5 open tickets. We will reply to those first.');
  end if;
  if (select count(*) from public.support_tickets
       where customer_id = v_user and created_at > now() - interval '24 hours') >= 10 then
    perform private.raise_error(409, 'rate_limited');
  end if;

  insert into public.support_tickets (customer_id, category, subject, booking_id)
  values (v_user, p_category, v_subject, p_booking_id)
  returning * into v_t;
  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body)
  values (v_t.id, v_user, 'customer', v_msg);

  perform private.notify_platform_staff('support.tickets.handle', 'support', 'support.ticket_new',
    'New support ticket ' || v_t.reference,
    left(format('%s: %s', initcap(p_category), v_subject), 1000),
    jsonb_build_object('ticket_id', v_t.id, 'reference', v_t.reference), 'support_new:' || v_t.id);

  return jsonb_build_object('id', v_t.id, 'reference', v_t.reference, 'booking_reference', v_booking_ref);
end;
$$;

create or replace function public.list_my_support_tickets()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.support_ticket_json(t, false) order by t.last_message_at desc), '[]'::jsonb)
    from public.support_tickets t
   where t.customer_id = (select auth.uid());
$$;

create or replace function public.get_my_support_ticket(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
begin
  select * into v_t from public.support_tickets where id = p_id and customer_id = (select auth.uid());
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if v_t.customer_unread then
    update public.support_tickets set customer_unread = false where id = p_id;
  end if;
  return private.support_ticket_json(v_t, false) || jsonb_build_object(
    'can_reply', v_t.status in ('open', 'in_progress', 'waiting_customer')
                 or (v_t.status = 'resolved' and v_t.resolved_at > now() - make_interval(days => private.support_setting('reopen_days', 7))),
    'messages', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', m.id, 'author_kind', m.author_kind, 'body', m.body, 'created_at', m.created_at,
               'author_name', case m.author_kind when 'support' then private.support_staff_name(m.author_id) end)
             order by m.created_at)
        from public.support_ticket_messages m
       where m.ticket_id = p_id and not m.internal), '[]'::jsonb));
end;
$$;

create or replace function public.reply_my_support_ticket(p_id uuid, p_message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_msg text := left(trim(coalesce(p_message, '')), 2000);
  v_t public.support_tickets;
begin
  select * into v_t from public.support_tickets where id = p_id and customer_id = v_user for update;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if char_length(v_msg) < 1 then
    perform private.raise_error(422, 'message_required');
  end if;
  if v_t.status = 'closed'
     or (v_t.status = 'resolved' and v_t.resolved_at <= now() - make_interval(days => private.support_setting('reopen_days', 7))) then
    perform private.raise_error(409, 'ticket_closed', 'This ticket is closed. Please raise a new one.');
  end if;
  if (select count(*) from public.support_ticket_messages
       where ticket_id = p_id and author_kind = 'customer' and created_at > now() - interval '1 hour') >= 20 then
    perform private.raise_error(409, 'rate_limited');
  end if;

  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body)
  values (p_id, v_user, 'customer', v_msg);
  update public.support_tickets
     set status = case when status = 'open' then 'open' else 'in_progress' end,
         resolved_at = case when status = 'resolved' then null else resolved_at end,
         last_message_at = now(), support_unread = true
   where id = p_id;
  if v_t.assigned_to is not null then
    perform private.notify(v_t.assigned_to, 'support', 'support.customer_reply',
      'Customer replied: ' || v_t.reference, left(v_msg, 300),
      jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
  end if;
end;
$$;

-- "My problem is solved": the customer closes the ticket.
create or replace function public.close_my_support_ticket(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
begin
  select * into v_t from public.support_tickets where id = p_id and customer_id = (select auth.uid()) for update;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if v_t.status = 'closed' then
    return;
  end if;
  insert into public.support_ticket_messages (ticket_id, author_kind, body)
  values (p_id, 'system', 'The customer closed this ticket.');
  update public.support_tickets
     set status = 'closed', closed_at = now(), resolved_at = coalesce(resolved_at, now()),
         last_message_at = now(), support_unread = assigned_to is not null
   where id = p_id;
end;
$$;

-------------------------------------------------------------------------------
-- Staff RPCs (Admin app, Support page)
-------------------------------------------------------------------------------

create or replace function public.admin_support_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_sla interval := make_interval(mins => private.support_setting('accept_sla_minutes', 15));
begin
  perform private.require_platform_permission('support.tickets.read');
  return jsonb_build_object(
    'waiting', (select count(*) from public.support_tickets where status = 'open'),
    'overdue', (select count(*) from public.support_tickets where status = 'open' and queued_at <= now() - v_sla),
    'mine', (select count(*) from public.support_tickets
              where assigned_to = (select auth.uid()) and status in ('in_progress', 'waiting_customer')),
    'mine_unread', (select count(*) from public.support_tickets
                     where assigned_to = (select auth.uid()) and support_unread and status in ('in_progress', 'waiting_customer')),
    'active', (select count(*) from public.support_tickets where status in ('in_progress', 'waiting_customer')),
    'resolved_today', (select count(*) from public.support_tickets
                        where resolved_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'),
    'accept_sla_minutes', private.support_setting('accept_sla_minutes', 15),
    'can_handle', private.has_platform_permission('support.tickets.handle'),
    'can_manage', private.has_platform_permission('support.tickets.manage'));
end;
$$;

-- p_view: queue (waiting to be accepted, oldest first), mine (held by me and
-- not finished), active (all accepted and not finished), done (resolved or
-- closed), all.
create or replace function public.admin_list_support_tickets(
  p_view text default 'queue',
  p_search text default null,
  p_limit int default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s text := nullif(trim(coalesce(p_search, '')), '');
begin
  perform private.require_platform_permission('support.tickets.read');
  if coalesce(p_view, '') not in ('queue', 'mine', 'active', 'done', 'all') then
    perform private.raise_error(422, 'invalid_view');
  end if;
  return coalesce((
    select jsonb_agg(private.support_ticket_json(t, true)
                     order by case when p_view = 'queue' then extract(epoch from t.queued_at)
                                   else -extract(epoch from t.last_message_at) end)
      from (select * from public.support_tickets t
             where case p_view
                     when 'queue' then t.status = 'open'
                     when 'mine' then t.assigned_to = (select auth.uid()) and t.status in ('in_progress', 'waiting_customer')
                     when 'active' then t.status in ('in_progress', 'waiting_customer')
                     when 'done' then t.status in ('resolved', 'closed')
                     else true end
               and (v_s is null or t.reference ilike '%' || v_s || '%' or t.subject ilike '%' || v_s || '%'
                    or exists (select 1 from public.bookings b where b.id = t.booking_id and b.reference ilike '%' || v_s || '%'))
             order by case when p_view = 'queue' then t.queued_at end asc nulls last, t.last_message_at desc
             limit least(greatest(coalesce(p_limit, 100), 1), 500)) t), '[]'::jsonb);
end;
$$;

create or replace function public.admin_get_support_ticket(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
  v_me uuid := (select auth.uid());
  v_contact boolean;
begin
  perform private.require_platform_permission('support.tickets.read');
  select * into v_t from public.support_tickets where id = p_id;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if coalesce(v_t.assigned_to = v_me, false) and v_t.support_unread then
    update public.support_tickets set support_unread = false where id = p_id;
  end if;
  v_contact := coalesce(v_t.assigned_to = v_me, false) or private.has_platform_permission('support.tickets.manage');
  return private.support_ticket_json(v_t, true) || jsonb_build_object(
    'can_accept', v_t.status = 'open' and private.has_platform_permission('support.tickets.handle'),
    'can_act', v_t.status <> 'open' and private.has_platform_permission('support.tickets.handle')
               and (coalesce(v_t.assigned_to = v_me, false) or private.has_platform_permission('support.tickets.manage')),
    'can_reassign', private.has_platform_permission('support.tickets.manage'),
    -- Contact details only for the holder and managers.
    'customer', (select jsonb_build_object(
                   'first_name', coalesce(nullif(split_part(trim(p.full_name), ' ', 1), ''), 'Customer'),
                   'full_name', case when v_contact then p.full_name end,
                   'phone', case when v_contact then p.phone end,
                   'email', case when v_contact then p.email end,
                   'member_since', p.created_at,
                   'bookings_total', (select count(*) from public.bookings b where b.customer_id = p.id),
                   'contact_hidden', not v_contact)
                   from public.profiles p where p.id = v_t.customer_id),
    'booking', (select jsonb_build_object(
                  'id', b.id, 'reference', b.reference, 'status', b.status, 'payment_status', b.payment_status,
                  'fee_paise', b.booking_fee_paise, 'starts_at', lower(b.period), 'ends_at', upper(b.period),
                  'checked_in_at', b.checked_in_at, 'station_name', s.name, 'station_city', s.city)
                  from public.bookings b join public.stations s on s.id = b.station_id
                 where b.id = v_t.booking_id),
    'messages', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', m.id, 'author_kind', m.author_kind, 'body', m.body, 'internal', m.internal, 'created_at', m.created_at,
               'author_name', case m.author_kind when 'support' then private.support_staff_name(m.author_id)
                                                 when 'customer' then 'Customer' end)
             order by m.created_at)
        from public.support_ticket_messages m where m.ticket_id = p_id), '[]'::jsonb));
end;
$$;

create or replace function public.admin_accept_support_ticket(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := (select auth.uid());
  v_t public.support_tickets;
begin
  perform private.require_platform_permission('support.tickets.handle');
  select * into v_t from public.support_tickets where id = p_id for update;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if v_t.status <> 'open' then
    perform private.raise_error(409, 'already_accepted',
      case when v_t.assigned_to is null then 'This ticket is no longer in the queue'
           else format('Already accepted by %s', private.support_staff_name(v_t.assigned_to)) end);
  end if;
  update public.support_tickets
     set status = 'in_progress', assigned_to = v_me, accepted_at = now(), escalation_claimed_at = null,
         customer_unread = true, support_unread = false, last_message_at = now()
   where id = p_id;
  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body)
  values (p_id, v_me, 'system', format('%s from ChargeKaro support is looking into this.', private.support_staff_name(v_me)));
  perform private.notify(v_t.customer_id, 'support', 'support.ticket_accepted',
    'We are on it', format('Your ticket %s is being handled by %s.', v_t.reference, private.support_staff_name(v_me)),
    jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
  perform private.write_audit('support.accept', 'support_tickets', p_id::text, null, jsonb_build_object('assigned_to', v_me));
end;
$$;

-- Reply to the customer (or an internal note), optionally changing status to
-- waiting_customer / resolved / in_progress in the same step.
create or replace function public.admin_reply_support_ticket(
  p_id uuid,
  p_message text,
  p_internal boolean default false,
  p_status text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := (select auth.uid());
  v_msg text := left(trim(coalesce(p_message, '')), 2000);
  v_t public.support_tickets;
  v_new text;
begin
  v_t := private.support_ticket_for_action(p_id);
  if v_t.status = 'open' then
    perform private.raise_error(409, 'not_accepted', 'Accept the ticket first');
  end if;
  if v_t.status = 'closed' then
    perform private.raise_error(409, 'ticket_closed');
  end if;
  if char_length(v_msg) < 1 then
    perform private.raise_error(422, 'message_required');
  end if;
  if p_status is not null and p_status not in ('in_progress', 'waiting_customer', 'resolved') then
    perform private.raise_error(422, 'invalid_status');
  end if;
  if coalesce(p_internal, false) and p_status is not null then
    perform private.raise_error(422, 'invalid_status', 'An internal note cannot change the status');
  end if;

  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body, internal)
  values (p_id, v_me, 'support', v_msg, coalesce(p_internal, false));
  if coalesce(p_internal, false) then
    return;
  end if;
  -- Replying to a resolved ticket without choosing a status reopens it.
  v_new := coalesce(p_status, case when v_t.status = 'resolved' then 'in_progress' else v_t.status end);
  update public.support_tickets
     set status = v_new,
         resolved_at = case when v_new = 'resolved' then now() else null end,
         last_message_at = now(), customer_unread = true
   where id = p_id;
  perform private.notify(v_t.customer_id, 'support', 'support.reply',
    case when p_status = 'resolved' then 'Ticket resolved: ' || v_t.reference else 'Support replied: ' || v_t.reference end,
    left(v_msg, 300), jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
end;
$$;

create or replace function public.admin_set_support_ticket_status(p_id uuid, p_status text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := (select auth.uid());
  v_t public.support_tickets;
  v_note text := nullif(left(trim(coalesce(p_note, '')), 500), '');
begin
  v_t := private.support_ticket_for_action(p_id);
  if p_status is null or p_status not in ('in_progress', 'waiting_customer', 'resolved', 'closed') then
    perform private.raise_error(422, 'invalid_status');
  end if;
  if v_t.status = 'open' then
    perform private.raise_error(409, 'not_accepted', 'Accept the ticket first');
  end if;
  if v_t.status = p_status then
    return;
  end if;
  update public.support_tickets
     set status = p_status,
         resolved_at = case when p_status in ('resolved', 'closed') then coalesce(resolved_at, now()) else null end,
         closed_at = case when p_status = 'closed' then now() else null end,
         last_message_at = now(),
         customer_unread = customer_unread or p_status in ('resolved', 'closed')
   where id = p_id;
  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body)
  values (p_id, v_me, 'system', case p_status
    when 'resolved' then 'Marked as resolved.' when 'closed' then 'Ticket closed.'
    when 'waiting_customer' then 'Waiting for your reply.' else 'Reopened.' end
    || coalesce(' ' || v_note, ''));
  if p_status in ('resolved', 'closed') then
    perform private.notify(v_t.customer_id, 'support', 'support.status',
      format('Ticket %s %s', v_t.reference, p_status), coalesce(v_note, 'Reply in the app if you still need help.'),
      jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
  end if;
  perform private.write_audit('support.status', 'support_tickets', p_id::text,
    jsonb_build_object('status', v_t.status), jsonb_build_object('status', p_status), v_note);
end;
$$;

-- Holder (or a manager) puts the ticket back in the queue. The 15-minute
-- clock starts again.
create or replace function public.admin_release_support_ticket(p_id uuid, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
begin
  v_t := private.support_ticket_for_action(p_id);
  if v_t.status not in ('in_progress', 'waiting_customer') then
    perform private.raise_error(409, 'invalid_status', 'Only an accepted, unfinished ticket can go back to the queue');
  end if;
  update public.support_tickets
     set status = 'open', assigned_to = null, accepted_at = null, queued_at = now(),
         escalated_at = null, escalation_claimed_at = null, escalation_email = null, support_unread = true
   where id = p_id;
  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body, internal)
  values (p_id, (select auth.uid()), 'system', 'Put back in the queue.' || coalesce(' ' || nullif(trim(p_note), ''), ''), true);
  perform private.write_audit('support.release', 'support_tickets', p_id::text,
    jsonb_build_object('assigned_to', v_t.assigned_to), null, p_note);
end;
$$;

-- Managers: who tickets can be assigned to.
create or replace function public.admin_list_support_agents()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('support.tickets.manage');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'user_id', s.user_id, 'name', coalesce(p.full_name, p.email), 'role', s.role,
             'active_tickets', (select count(*) from public.support_tickets t
                                 where t.assigned_to = s.user_id and t.status in ('in_progress', 'waiting_customer')))
           order by coalesce(p.full_name, p.email))
      from public.platform_staff s join public.profiles p on p.id = s.user_id
     where s.is_active and private.has_platform_permission_for(s.user_id, 'support.tickets.handle')), '[]'::jsonb);
end;
$$;

-- Managers: give a ticket (queued or accepted) to a support agent.
create or replace function public.admin_assign_support_ticket(p_id uuid, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_t public.support_tickets;
begin
  perform private.require_platform_permission('support.tickets.manage');
  if p_user is null or not exists (select 1 from public.platform_staff s where s.user_id = p_user and s.is_active)
     or not private.has_platform_permission_for(p_user, 'support.tickets.handle') then
    perform private.raise_error(422, 'invalid_assignee', 'That person cannot handle support tickets');
  end if;
  select * into v_t from public.support_tickets where id = p_id for update;
  if not found then
    perform private.raise_error(404, 'ticket_not_found');
  end if;
  if v_t.status in ('resolved', 'closed') then
    perform private.raise_error(409, 'ticket_closed');
  end if;
  if v_t.assigned_to = p_user then
    return;
  end if;
  update public.support_tickets
     set assigned_to = p_user, accepted_at = coalesce(accepted_at, now()),
         status = case when status = 'open' then 'in_progress' else status end,
         escalation_claimed_at = null, support_unread = true
   where id = p_id;
  insert into public.support_ticket_messages (ticket_id, author_id, author_kind, body, internal)
  values (p_id, (select auth.uid()), 'system', format('Assigned to %s.', private.support_staff_name(p_user)), true);
  if v_t.status = 'open' then
    perform private.notify(v_t.customer_id, 'support', 'support.ticket_accepted',
      'We are on it', format('Your ticket %s is being handled by %s.', v_t.reference, private.support_staff_name(p_user)),
      jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
  end if;
  perform private.notify(p_user, 'support', 'support.assigned', 'Ticket assigned to you: ' || v_t.reference,
    v_t.subject, jsonb_build_object('ticket_id', p_id, 'reference', v_t.reference));
  perform private.write_audit('support.assign', 'support_tickets', p_id::text,
    jsonb_build_object('assigned_to', v_t.assigned_to), jsonb_build_object('assigned_to', p_user));
end;
$$;

-------------------------------------------------------------------------------
-- 15-minute escalation (service role: support-escalations Edge Function)
-------------------------------------------------------------------------------

-- Claims the tickets that have waited in the queue longer than the SLA and
-- were not escalated yet for this stay in the queue. A claim expires after 10
-- minutes, so a run that dies mid-way is retried.
create or replace function public.support_claim_escalations()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sla interval := make_interval(mins => private.support_setting('accept_sla_minutes', 15));
  v_out jsonb;
begin
  with due as (
    select t.id from public.support_tickets t
     where t.status = 'open' and t.assigned_to is null and t.escalated_at is null
       and t.queued_at <= now() - v_sla
       and (t.escalation_claimed_at is null or t.escalation_claimed_at < now() - interval '10 minutes')
     order by t.queued_at
     limit 50
     for update skip locked
  ), claimed as (
    update public.support_tickets t set escalation_claimed_at = now()
      from due where t.id = due.id
    returning t.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', c.id, 'reference', c.reference, 'category', c.category, 'subject', c.subject,
           'created_at', c.created_at, 'queued_at', c.queued_at,
           'waiting_minutes', floor(extract(epoch from now() - c.queued_at) / 60)::int,
           'booking_reference', (select b.reference from public.bookings b where b.id = c.booking_id),
           'first_message', (select left(m.body, 300) from public.support_ticket_messages m
                              where m.ticket_id = c.id and m.author_kind = 'customer' order by m.created_at limit 1))
         order by c.queued_at), '[]'::jsonb)
    into v_out from claimed c;
  return jsonb_build_object('sla_minutes', private.support_setting('accept_sla_minutes', 15), 'tickets', v_out);
end;
$$;

-- p_outcome: 'sent' (email went out), 'no_provider' (no email secrets: the
-- in-app alert still goes out), 'failed' (temporary: claim released, retried
-- on a later run).
create or replace function public.support_mark_escalated(p_ids uuid[], p_outcome text)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_n int := 0;
begin
  if p_outcome is null or p_outcome not in ('sent', 'no_provider', 'failed') then
    perform private.raise_error(422, 'invalid_outcome');
  end if;
  if p_outcome = 'failed' then
    update public.support_tickets set escalation_claimed_at = null
     where id = any (coalesce(p_ids, '{}')) and escalated_at is null;
    return 0;
  end if;
  for r in
    update public.support_tickets
       set escalated_at = now(), escalation_email = p_outcome
     where id = any (coalesce(p_ids, '{}')) and escalated_at is null and status = 'open'
    returning id, reference, subject
  loop
    v_n := v_n + 1;
    insert into public.support_ticket_messages (ticket_id, author_kind, body, internal)
    values (r.id, 'system', case p_outcome when 'sent' then 'Not accepted in time: escalation email sent.'
                                           else 'Not accepted in time: escalation email NOT sent (no email provider set up).' end, true);
    perform private.notify_platform_staff('support.tickets.manage', 'support', 'support.escalated',
      'Ticket waiting too long: ' || r.reference, r.subject,
      jsonb_build_object('ticket_id', r.id, 'reference', r.reference), 'support_escalated:' || r.id || ':' || extract(epoch from now())::bigint);
  end loop;
  return v_n;
end;
$$;

-- Per-minute cron: when something is due, wake the Edge Function (same Vault
-- secrets as the push dispatcher: functions_base_url and cron_secret). Without
-- them, or without pg_net, nothing is sent and the cron still runs.
create or replace function public.run_support_escalations()
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_url text;
  v_secret text;
begin
  if not exists (
    select 1 from public.support_tickets t
     where t.status = 'open' and t.escalated_at is null
       and t.queued_at <= now() - make_interval(mins => private.support_setting('accept_sla_minutes', 15))
       and (t.escalation_claimed_at is null or t.escalation_claimed_at < now() - interval '10 minutes')) then
    return false;
  end if;
  begin
    if to_regclass('vault.decrypted_secrets') is null or to_regproc('net.http_post') is null then
      return false;
    end if;
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1' into v_url using 'functions_base_url';
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1' into v_secret using 'cron_secret';
    if v_url is null or v_secret is null then
      return false;
    end if;
    execute 'select net.http_post(url := $1, headers := $2, body := $3)'
      using rtrim(v_url, '/') || '/support-escalations',
            jsonb_build_object('x-cron-secret', v_secret, 'Content-Type', 'application/json'),
            '{}'::jsonb;
    return true;
  exception when others then
    return false;
  end;
end;
$$;

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    begin
      perform cron.unschedule('chargekaro-support-escalations');
    exception when others then null;
    end;
    perform cron.schedule('chargekaro-support-escalations', '* * * * *', 'select public.run_support_escalations()');
  end if;
exception when others then
  raise notice 'pg_cron schedule skipped: %', sqlerrm;
end;
$$;

-------------------------------------------------------------------------------
-- Account deletion: a deleted customer's tickets go with them
-------------------------------------------------------------------------------

create or replace function private.support_delete_customer_tickets()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.support_tickets where customer_id = new.id;
  return null;
end;
$$;

revoke execute on function private.support_delete_customer_tickets() from public, anon, authenticated;

drop trigger if exists profiles_support_tickets_on_delete on public.profiles;
create trigger profiles_support_tickets_on_delete
  after update of deleted_at on public.profiles
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function private.support_delete_customer_tickets();

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function
  public.create_support_ticket(text, text, text, uuid),
  public.list_my_support_tickets(),
  public.get_my_support_ticket(uuid),
  public.reply_my_support_ticket(uuid, text),
  public.close_my_support_ticket(uuid),
  public.admin_support_overview(),
  public.admin_list_support_tickets(text, text, int),
  public.admin_get_support_ticket(uuid),
  public.admin_accept_support_ticket(uuid),
  public.admin_reply_support_ticket(uuid, text, boolean, text),
  public.admin_set_support_ticket_status(uuid, text, text),
  public.admin_release_support_ticket(uuid, text),
  public.admin_list_support_agents(),
  public.admin_assign_support_ticket(uuid, uuid),
  public.support_claim_escalations(),
  public.support_mark_escalated(uuid[], text),
  public.run_support_escalations()
  from public, anon;

grant execute on function
  public.create_support_ticket(text, text, text, uuid),
  public.list_my_support_tickets(),
  public.get_my_support_ticket(uuid),
  public.reply_my_support_ticket(uuid, text),
  public.close_my_support_ticket(uuid),
  public.admin_support_overview(),
  public.admin_list_support_tickets(text, text, int),
  public.admin_get_support_ticket(uuid),
  public.admin_accept_support_ticket(uuid),
  public.admin_reply_support_ticket(uuid, text, boolean, text),
  public.admin_set_support_ticket_status(uuid, text, text),
  public.admin_release_support_ticket(uuid, text),
  public.admin_list_support_agents(),
  public.admin_assign_support_ticket(uuid, uuid)
  to authenticated;

revoke execute on function
  public.support_claim_escalations(),
  public.support_mark_escalated(uuid[], text),
  public.run_support_escalations()
  from authenticated;
grant execute on function
  public.support_claim_escalations(),
  public.support_mark_escalated(uuid[], text),
  public.run_support_escalations()
  to service_role;
