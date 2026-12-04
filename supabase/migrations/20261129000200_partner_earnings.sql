-- Partner earnings in the Business app, read from the finance journal
-- (20261129000100_finance_ledger.sql).
--
-- A partner sees only orders where its own money moves:
--   * walk-in prepaid charging (payee: the station's business),
--   * food orders (payee: one of its restaurants),
--   * roadside jobs (payee: one of its garages, once that stream has money),
--   * anything it pays us for (payer_business_id, e.g. Partner Pro).
-- Booking fees are ChargeKaro's own money and are not listed.
--
-- Who sees what:
--   * business owner: everything of the business;
--   * station manager / staff holding reports.view: prepaid charging at the
--     stations they are assigned to;
--   * nobody else (restaurant staff and mechanics never see money).
-- Amounts are what the partner gets ("partner_payable"), what ChargeKaro
-- kept ("revenue" + "gst_output") and what was paid out. Accounts and
-- other partners' figures never leave the database.

-- The finance orders the caller may see for one business.
create or replace function private.fin_partner_orders(p_business uuid)
returns table (order_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := private.business_role(p_business)::text;
begin
  if v_role is null then
    perform private.raise_error(403, 'not_a_member');
  end if;
  if v_role = 'owner' then
    return query
      select o.id from public.fin_orders o
       where (o.payee_type = 'station' and o.payee_id = p_business)
          or (o.payee_type = 'restaurant' and o.payee_id in (select r.id from public.restaurants r where r.business_id = p_business))
          or (o.payee_type = 'garage' and o.payee_id in (select g.id from public.garages g where g.business_id = p_business))
          or o.payer_business_id = p_business;
    return;
  end if;
  if v_role in ('restaurant_staff', 'mechanic') then
    perform private.raise_error(403, 'forbidden');
  end if;
  return query
    select o.id from public.fin_orders o
     where o.payee_type = 'station' and o.payee_id = p_business
       and o.station_id is not null
       and private.has_station_permission(o.station_id, 'reports.view');
end;
$$;

-- Partner money per order (all time; callers filter by date).
create or replace function private.fin_partner_money(p_business uuid)
returns table (
  order_id uuid,
  customer_paid bigint,
  refunded bigint,
  our_fee bigint,
  earned bigint,
  paid_out bigint,
  partner_pays bigint,
  last_payout_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select l.order_id,
         coalesce(sum(l.debit_paise) filter (where l.event = 'payment' and l.account_code in ('razorpay_clearing', 'accounts_receivable')), 0),
         coalesce(sum(l.credit_paise) filter (where l.event = 'refund' and l.account_code = 'razorpay_clearing'), 0),
         coalesce(sum(l.credit_paise - l.debit_paise) filter (where l.account_code in ('revenue', 'gst_output')), 0),
         coalesce(sum(l.credit_paise - l.debit_paise) filter (where l.account_code = 'partner_payable' and l.event in ('payment', 'refund', 'adjustment')), 0),
         coalesce(sum(l.debit_paise) filter (where l.account_code = 'partner_payable' and l.event = 'payout'), 0),
         coalesce(sum(l.debit_paise) filter (where l.event = 'payment' and l.account_code = 'accounts_receivable'), 0),
         max(l.occurred_at) filter (where l.account_code = 'partner_payable' and l.event = 'payout')
    from public.fin_journal_lines l
   where l.order_id in (select p.order_id from private.fin_partner_orders(p_business) p)
   group by l.order_id;
$$;

-- Earnings summary for the Business app.
create or replace function public.fin_partner_earnings(p_business uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_end timestamptz;
  v_result jsonb;
begin
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';

  with m as (
    select * from private.fin_partner_money(p_business)
  ), o as (
    select o.*, m.customer_paid, m.refunded, m.our_fee, m.earned, m.paid_out
      from public.fin_orders o join m on m.order_id = o.id
  ), period as (
    select * from o where o.occurred_at >= v_start and o.occurred_at < v_end
  ), payouts as (
    select j.id, j.occurred_at, j.memo, o.reference, o.stream_code, o.source_type, o.source_id,
           sum(l.debit_paise) filter (where l.account_code = 'partner_payable') as amount,
           bool_or(l.account_code = 'razorpay_clearing' and l.credit_paise > 0) as via_route
      from public.fin_journal j
      join public.fin_journal_lines l on l.journal_id = j.id
      join o on o.id = j.order_id
     where j.event = 'payout'
     group by j.id, o.reference, o.stream_code, o.source_type, o.source_id
  ), months as (
    select generate_series(date_trunc('month', (now() at time zone 'Asia/Kolkata'))::date - interval '5 months',
                           date_trunc('month', (now() at time zone 'Asia/Kolkata'))::date, interval '1 month')::date as month
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to,
    'is_owner', private.business_role(p_business)::text = 'owner',
    'streams', coalesce((
      select jsonb_agg(jsonb_build_object(
               'code', s.code, 'name', s.name, 'color', s.color, 'unit_label', s.unit_label, 'fee_note', s.fee_note,
               'orders', x.orders, 'customer_paid_paise', x.customer_paid, 'refunded_paise', x.refunded,
               'our_fee_paise', x.our_fee, 'earned_paise', x.earned, 'paid_out_paise', x.paid_out,
               'waiting_paise', x.earned - x.paid_out)
             order by s.sort_order, s.code)
        from public.fin_streams s
        join (select stream_code, count(*) as orders, sum(customer_paid) as customer_paid, sum(refunded) as refunded,
                     sum(our_fee) as our_fee, sum(earned) as earned, sum(paid_out) as paid_out
                from period group by stream_code) x on x.stream_code = s.code), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'orders', count(*), 'customer_paid_paise', coalesce(sum(customer_paid), 0),
        'refunded_paise', coalesce(sum(refunded), 0), 'our_fee_paise', coalesce(sum(our_fee), 0),
        'earned_paise', coalesce(sum(earned), 0), 'paid_out_paise', coalesce(sum(paid_out), 0)) from period),
    -- Owed now, whatever the dates on screen.
    'waiting_paise', (select coalesce(sum(earned - paid_out), 0) from o),
    'paid_in_period_paise', (select coalesce(sum(amount), 0) from payouts where occurred_at >= v_start and occurred_at < v_end),
    'payouts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'paid_at', p.occurred_at, 'amount_paise', p.amount, 'reference', p.reference,
               'stream_code', p.stream_code, 'stream_name', s.name, 'color', s.color,
               'method', case when p.via_route then 'Razorpay Route' else 'Bank transfer' end,
               'transfer_ref', case when p.source_type = 'booking'
                                    then (select coalesce(cs.transfer_id, cs.paid_reference) from public.charge_settlements cs
                                           where cs.booking_id = p.source_id) end)
             order by p.occurred_at desc)
        from (select * from payouts order by occurred_at desc limit 20) p
        join public.fin_streams s on s.code = p.stream_code), '[]'::jsonb),
    -- Monthly statement, last six months: earned by order date, paid by payout date.
    'statement', (
      select jsonb_agg(jsonb_build_object(
               'month', mo.month,
               'orders', (select count(*) from o where (o.occurred_at at time zone 'Asia/Kolkata')::date >= mo.month
                                                    and (o.occurred_at at time zone 'Asia/Kolkata')::date < (mo.month + interval '1 month')::date),
               'earned_paise', (select coalesce(sum(earned), 0) from o where (o.occurred_at at time zone 'Asia/Kolkata')::date >= mo.month
                                                    and (o.occurred_at at time zone 'Asia/Kolkata')::date < (mo.month + interval '1 month')::date),
               'our_fee_paise', (select coalesce(sum(our_fee), 0) from o where (o.occurred_at at time zone 'Asia/Kolkata')::date >= mo.month
                                                    and (o.occurred_at at time zone 'Asia/Kolkata')::date < (mo.month + interval '1 month')::date),
               'paid_out_paise', (select coalesce(sum(amount), 0) from payouts p where (p.occurred_at at time zone 'Asia/Kolkata')::date >= mo.month
                                                    and (p.occurred_at at time zone 'Asia/Kolkata')::date < (mo.month + interval '1 month')::date))
             order by mo.month desc)
        from months mo)
  ) into v_result;
  return v_result;
end;
$$;

-- The partner's orders, newest first.
create or replace function public.fin_partner_order_list(
  p_business uuid,
  p_from date,
  p_to date,
  p_stream text default null,
  p_search text default null,
  p_limit int default 50,
  p_offset int default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_end timestamptz;
  v_q text := nullif(lower(trim(coalesce(p_search, ''))), '');
  v_stream text := nullif(trim(coalesce(p_stream, '')), '');
  v_result jsonb;
begin
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';

  with rows as (
    select o.id, o.reference, o.stream_code, o.status, o.occurred_at, o.payee_name,
           st.name as station_name, s.name as stream_name, s.color,
           m.customer_paid, m.refunded, m.our_fee, m.earned, m.paid_out, m.last_payout_at
      from private.fin_partner_money(p_business) m
      join public.fin_orders o on o.id = m.order_id
      join public.fin_streams s on s.code = o.stream_code
      left join public.stations st on st.id = o.station_id
     where o.occurred_at >= v_start and o.occurred_at < v_end
       and (v_stream is null or o.stream_code = v_stream)
       and (v_q is null or lower(o.reference) like '%' || v_q || '%' or lower(coalesce(o.payee_name, '')) like '%' || v_q || '%'
            or lower(coalesce(st.name, '')) like '%' || v_q || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from rows),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'reference', r.reference, 'stream_code', r.stream_code, 'stream_name', r.stream_name, 'color', r.color,
        'status', r.status, 'occurred_at', r.occurred_at, 'place', coalesce(r.station_name, r.payee_name),
        'customer_paid_paise', r.customer_paid, 'refunded_paise', r.refunded, 'our_fee_paise', r.our_fee,
        'earned_paise', r.earned, 'paid_out_paise', r.paid_out, 'paid_out_at', r.last_payout_at,
        'payout_state', case when r.earned <= 0 and r.refunded > 0 then 'refunded'
                             when r.earned <= 0 then 'none'
                             when r.paid_out >= r.earned then 'paid'
                             else 'waiting' end) order by r.occurred_at desc)
      from (select * from rows order by occurred_at desc
             limit greatest(1, least(coalesce(p_limit, 50), 200)) offset greatest(coalesce(p_offset, 0), 0)) r), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;

-- One order, in the partner's words: what the customer paid, what we kept,
-- what the partner gets, and each money event.
create or replace function public.fin_partner_order(p_business uuid, p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_o public.fin_orders;
begin
  if not exists (select 1 from private.fin_partner_orders(p_business) p where p.order_id = p_order) then
    perform private.raise_error(404, 'order_not_found');
  end if;
  select * into v_o from public.fin_orders where id = p_order;
  return jsonb_build_object(
    'order', jsonb_build_object(
      'id', v_o.id, 'reference', v_o.reference, 'stream_code', v_o.stream_code, 'status', v_o.status,
      'occurred_at', v_o.occurred_at, 'place', coalesce((select name from public.stations where id = v_o.station_id), v_o.payee_name),
      'stream_name', (select name from public.fin_streams where code = v_o.stream_code),
      'color', (select color from public.fin_streams where code = v_o.stream_code)),
    'money', (select jsonb_build_object(
        'customer_paid_paise', m.customer_paid, 'refunded_paise', m.refunded, 'our_fee_paise', m.our_fee,
        'earned_paise', m.earned, 'paid_out_paise', m.paid_out, 'waiting_paise', m.earned - m.paid_out)
        from private.fin_partner_money(p_business) m where m.order_id = p_order),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('kind', l.kind, 'amount_paise', l.amount_paise, 'note', l.note,
                                                           'funded_by', l.funded_by) order by l.kind)
                         from public.fin_order_lines l where l.order_id = p_order), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(e order by e ->> 'at') from (
        select jsonb_build_object(
                 'event', j.event, 'at', j.occurred_at, 'memo', max(j.memo),
                 'customer_paise', coalesce(sum(l.debit_paise) filter (where j.event = 'payment' and l.account_code in ('razorpay_clearing', 'accounts_receivable')), 0)
                                 - coalesce(sum(l.credit_paise) filter (where j.event = 'refund' and l.account_code = 'razorpay_clearing'), 0),
                 'to_you_paise', case when j.event = 'payout'
                                      then coalesce(sum(l.debit_paise) filter (where l.account_code = 'partner_payable'), 0)
                                      else coalesce(sum(l.credit_paise - l.debit_paise) filter (where l.account_code = 'partner_payable'), 0) end) as e
          from public.fin_journal j join public.fin_journal_lines l on l.journal_id = j.id
         where j.order_id = p_order and j.event in ('payment', 'refund', 'payout', 'adjustment')
         -- Entries of one moment (e.g. our fee and the charging money) read as one.
         group by j.event, j.occurred_at) x), '[]'::jsonb));
end;
$$;

revoke execute on function private.fin_partner_orders(uuid) from public;
revoke execute on function private.fin_partner_money(uuid) from public;
revoke execute on function public.fin_partner_earnings(uuid, date, date) from public, anon;
revoke execute on function public.fin_partner_order_list(uuid, date, date, text, text, int, int) from public, anon;
revoke execute on function public.fin_partner_order(uuid, uuid) from public, anon;
grant execute on function public.fin_partner_earnings(uuid, date, date) to authenticated;
grant execute on function public.fin_partner_order_list(uuid, date, date, text, text, int, int) to authenticated;
grant execute on function public.fin_partner_order(uuid, uuid) to authenticated;
