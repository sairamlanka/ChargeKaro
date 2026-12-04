-- Customer app: "Payments and refunds" and a receipt per order, read from the
-- finance journal (20261129000100_finance_ledger.sql) plus refunds that are
-- still on their way (public.refunds; the journal records a refund only once
-- Razorpay has processed it).
--
-- A customer sees only orders where fin_orders.customer_id is them, and only
-- customer-facing amounts: what they paid, what came back, and the bill lines.
-- Our fee split, GST split, partner amounts and gateway fees never leave the
-- database.

-- Refunds per order that are not processed yet (bookings only; food refunds
-- post as soon as the order is rejected).
create or replace function private.fin_customer_refunds(p_order uuid)
returns table (pending bigint, failed bigint, latest_status text)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(r.amount_paise) filter (where r.status in ('requested', 'processing')), 0),
         coalesce(sum(r.amount_paise) filter (where r.status = 'failed'), 0),
         (array_agg(r.status::text order by r.created_at desc))[1]
    from public.fin_orders o
    join public.refunds r on o.source_type = 'booking' and r.booking_id = o.source_id
   where o.id = p_order;
$$;

create or replace function private.fin_customer_money(p_customer uuid)
returns table (order_id uuid, paid bigint, refunded bigint, first_paid_at timestamptz, last_refund_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select l.order_id,
         coalesce(sum(l.debit_paise) filter (where l.event = 'payment' and l.account_code in ('razorpay_clearing', 'accounts_receivable')), 0),
         coalesce(sum(l.credit_paise) filter (where l.event = 'refund' and l.account_code = 'razorpay_clearing'), 0),
         min(l.occurred_at) filter (where l.event = 'payment'),
         max(l.occurred_at) filter (where l.event = 'refund')
    from public.fin_journal_lines l
    join public.fin_orders o on o.id = l.order_id
   where o.customer_id = p_customer
   group by l.order_id;
$$;

-- The place an order belongs to, for the customer.
create or replace function private.fin_customer_place(p_order public.fin_orders)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select s.name from public.stations s where s.id = p_order.station_id), p_order.payee_name);
$$;

-- All my payments, newest first.
create or replace function public.my_payments(p_limit int default 50, p_offset int default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid := (select auth.uid());
  v_result jsonb;
begin
  if v_me is null then
    perform private.raise_error(401, 'sign_in_required');
  end if;
  with rows as (
    select o.id, o.reference, o.stream_code, o.source_type, o.source_id, o.status, o.occurred_at,
           private.fin_customer_place(o) as place, m.paid, m.refunded, m.first_paid_at,
           r.pending, r.failed
      from private.fin_customer_money(v_me) m
      join public.fin_orders o on o.id = m.order_id
      left join lateral private.fin_customer_refunds(o.id) r on true
     where m.paid > 0
  )
  select jsonb_build_object(
    'totals', (select jsonb_build_object(
        'orders', count(*), 'paid_paise', coalesce(sum(paid), 0), 'refunded_paise', coalesce(sum(refunded), 0),
        'refund_pending_paise', coalesce(sum(pending), 0)) from rows),
    'total', (select count(*) from rows),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', x.id, 'reference', x.reference, 'kind', x.stream_code, 'status', x.status,
        'booking_id', case when x.source_type = 'booking' then x.source_id end,
        'paid_at', coalesce(x.first_paid_at, x.occurred_at), 'place', x.place,
        'paid_paise', x.paid, 'refunded_paise', x.refunded, 'refund_pending_paise', coalesce(x.pending, 0),
        'refund_state', case when coalesce(x.failed, 0) > 0 then 'failed'
                             when coalesce(x.pending, 0) > 0 then 'pending'
                             when x.refunded >= x.paid then 'full'
                             when x.refunded > 0 then 'part'
                             else 'none' end) order by coalesce(x.first_paid_at, x.occurred_at) desc)
      from (select * from rows order by coalesce(first_paid_at, occurred_at) desc
             limit greatest(1, least(coalesce(p_limit, 50), 200)) offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;

-- One receipt: bill lines, what was paid and every refund with its status.
create or replace function public.my_payment(p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid := (select auth.uid());
  v_o public.fin_orders;
  v_m record;
  v_r record;
begin
  if v_me is null then
    perform private.raise_error(401, 'sign_in_required');
  end if;
  select * into v_o from public.fin_orders where id = p_order and customer_id = v_me;
  if not found then
    perform private.raise_error(404, 'payment_not_found');
  end if;
  select * into v_m from private.fin_customer_money(v_me) m where m.order_id = p_order;
  select * into v_r from private.fin_customer_refunds(p_order);
  return jsonb_build_object(
    'order', jsonb_build_object(
      'id', v_o.id, 'reference', v_o.reference, 'kind', v_o.stream_code, 'status', v_o.status,
      'booking_id', case when v_o.source_type = 'booking' then v_o.source_id end,
      'place', private.fin_customer_place(v_o), 'city', v_o.city,
      'paid_at', coalesce(v_m.first_paid_at, v_o.occurred_at)),
    'paid_paise', coalesce(v_m.paid, 0),
    'refunded_paise', coalesce(v_m.refunded, 0),
    'refund_pending_paise', coalesce(v_r.pending, 0),
    'refund_failed_paise', coalesce(v_r.failed, 0),
    -- Bill lines as the customer saw them; the discount is already taken off
    -- the food line and is shown as a saving.
    'lines', coalesce((select jsonb_agg(jsonb_build_object('kind', l.kind, 'amount_paise', l.amount_paise, 'note', l.note)
                                        order by case l.kind when 'partner_amount' then 1 when 'platform_fee' then 2 else 3 end)
                         from public.fin_order_lines l
                        where l.order_id = p_order and l.amount_paise > 0
                          and l.kind in ('partner_amount', 'platform_fee', 'discount')), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(e order by e ->> 'at') from (
        select jsonb_build_object('event', 'paid', 'at', min(j.occurred_at),
                                  'amount_paise', sum(l.debit_paise), 'status', 'done') as e
          from public.fin_journal j join public.fin_journal_lines l on l.journal_id = j.id
         where j.order_id = p_order and j.event = 'payment' and l.account_code in ('razorpay_clearing', 'accounts_receivable')
        having count(*) > 0
        union all
        -- Refunds still with Razorpay, or failed (support follows up).
        select jsonb_build_object('event', 'refund', 'at', r.created_at, 'amount_paise', r.amount_paise,
                                  'status', case when r.status::text = 'failed' then 'failed' else 'pending' end,
                                  'reason', r.reason)
          from public.refunds r
         where v_o.source_type = 'booking' and r.booking_id = v_o.source_id and r.status::text in ('requested', 'processing', 'failed')
        union all
        -- One line per refund: a booking refund covering our fee and the
        -- charging money is two old-ledger rows with the same refund_id.
        select jsonb_build_object('event', 'refund', 'at', min(j.occurred_at), 'amount_paise', sum(l.credit_paise), 'status', 'done',
                                  -- Booking refunds carry the refund's reason; food memos are
                                  -- written for people; other booking memos are internal.
                                  'reason', coalesce(max(rf.reason), case when v_o.source_type = 'food_order' then max(j.memo) end))
          from public.fin_journal j
          join public.fin_journal_lines l on l.journal_id = j.id
          left join public.ledger_entries le on le.id = j.legacy_ledger_id
          left join public.refunds rf on rf.id = le.refund_id
         where j.order_id = p_order and j.event = 'refund' and l.account_code = 'razorpay_clearing'
         group by coalesce(le.refund_id::text, j.id::text)
        having sum(l.credit_paise) > 0) x), '[]'::jsonb));
end;
$$;

revoke execute on function private.fin_customer_refunds(uuid) from public;
revoke execute on function private.fin_customer_money(uuid) from public;
revoke execute on function private.fin_customer_place(public.fin_orders) from public;
revoke execute on function public.my_payments(int, int) from public, anon;
revoke execute on function public.my_payment(uuid) from public, anon;
grant execute on function public.my_payments(int, int) to authenticated;
grant execute on function public.my_payment(uuid) to authenticated;
