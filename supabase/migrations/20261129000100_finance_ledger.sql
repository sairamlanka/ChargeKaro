-- Finance ledger: one money ledger for every revenue stream.
--
--   fin_streams        registry of revenue streams (booking fee, walk-in prepaid,
--                      food pre-order, roadside, Partner Pro, data API, later ones)
--   fin_tax_rules      GST per stream and line kind (applied only after GST
--                      registration, see fin_settings.gst_from)
--   fin_accounts       chart of accounts
--   fin_orders         one row per sale (a booking, a food order, ...)
--   fin_order_lines    what the sale is made of (our fee, partner amount, discount)
--   fin_journal        one entry per money event, append-only
--   fin_journal_lines  balanced debit / credit lines of each entry
--
-- The old ledger_entries table keeps working for the existing reports. Every
-- new ledger_entries row is copied into the journal by a trigger, and every
-- existing row is copied once at the end of this migration. Food orders post
-- straight into the journal. Reports for the admin Finance pages read only the
-- journal, grouped by stream, so a new stream needs no report changes.

-------------------------------------------------------------------------------
-- Registry and settings
-------------------------------------------------------------------------------

create table if not exists public.fin_streams (
  code text primary key check (code ~ '^[a-z][a-z0-9_]{1,39}$'),
  name text not null check (char_length(trim(name)) between 2 and 60),
  description text check (description is null or char_length(description) <= 300),
  color text not null default '#6B7280' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  payer text not null default 'customer' check (payer in ('customer', 'business', 'b2b_client')),
  -- Who else gets money from this stream; null = only ChargeKaro.
  payee_type text check (payee_type is null or payee_type ~ '^[a-z][a-z_]{1,29}$'),
  fee_note text check (fee_note is null or char_length(fee_note) <= 80),
  refund_rule text not null default 'Set later' check (char_length(refund_rule) <= 120),
  -- Word for one order of this stream in reports: bookings, sessions, orders.
  unit_label text not null default 'orders' check (char_length(unit_label) between 2 and 20),
  is_active boolean not null default true,
  -- Built-in streams have posting code in the database; they cannot be renamed by code.
  is_builtin boolean not null default false,
  sort_order int not null default 100,
  updated_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

drop trigger if exists fin_streams_updated_at on public.fin_streams;
create trigger fin_streams_updated_at before update on public.fin_streams
  for each row execute function private.set_updated_at();

insert into public.fin_streams (code, name, description, color, payer, payee_type, fee_note, refund_rule, unit_label, is_builtin, sort_order) values
  ('booking_fee', 'Charging bookings', 'Booking fee on slot bookings', '#2563EB', 'customer', null, '₹12 per booking', 'Never refunded', 'bookings', true, 10),
  ('prepaid_charging', 'Walk-in prepaid', 'Prepaid charging bill collected for the station, plus our booking fee', '#0F9F9A', 'customer', 'station', '₹12 per session', 'Unused charge refunded, fee kept', 'sessions', true, 20),
  ('food_order', 'Food pre-order', 'Platform fee on food orders; food money belongs to the restaurant', '#D97706', 'customer', 'restaurant', '₹14.99 per order', 'Full refund on reject or auto-cancel', 'orders', true, 30),
  ('roadside', 'Roadside', 'Roadside assistance jobs; customers pay the garage directly today', '#6B7280', 'customer', 'garage', 'No fee yet', 'Set later', 'jobs', true, 40),
  ('partner_pro', 'Partner Pro', 'Monthly subscription for station businesses', '#7C3AED', 'business', null, '₹149 per month', 'No refund after billing', 'subscriptions', true, 50),
  ('data_api', 'Data API', 'B2B data access, invoiced', '#DB2777', 'b2b_client', null, 'Per invoice', 'Credit note', 'invoices', true, 60)
on conflict (code) do nothing;

-- One row: GST registration. Until gst_from is set, fees are kept gross
-- (no GST split), as decided in the finance plan.
create table if not exists public.fin_settings (
  id boolean primary key default true check (id),
  gst_from date,
  gstin text check (gstin is null or gstin ~ '^[0-9A-Z]{15}$'),
  updated_by uuid references public.profiles (id),
  updated_at timestamptz not null default now()
);
insert into public.fin_settings (id) values (true) on conflict (id) do nothing;

create table if not exists public.fin_tax_rules (
  id uuid primary key default gen_random_uuid(),
  stream_code text not null references public.fin_streams (code) on delete cascade,
  line_kind text not null check (line_kind in ('platform_fee', 'partner_amount')),
  rate_bp int not null check (rate_bp between 0 and 5000),          -- 1800 = 18%
  inclusive boolean not null default true,                         -- GST inside the price
  sac text check (sac is null or sac ~ '^[0-9]{4,8}$'),
  valid_from date not null default date '2026-01-01',
  valid_to date,
  note text,
  created_at timestamptz not null default now(),
  check (valid_to is null or valid_to > valid_from)
);

insert into public.fin_tax_rules (stream_code, line_kind, rate_bp, inclusive, note)
select s, 'platform_fee', 1800, true, 'Our fee includes 18% GST'
  from unnest(array['booking_fee', 'prepaid_charging', 'food_order', 'roadside', 'partner_pro', 'data_api']) s
 where not exists (select 1 from public.fin_tax_rules t where t.stream_code = s and t.line_kind = 'platform_fee');

create table if not exists public.fin_accounts (
  code text primary key,
  name text not null,
  kind text not null check (kind in ('asset', 'liability', 'income', 'expense')),
  description text not null,
  sort_order int not null
);

insert into public.fin_accounts (code, name, kind, description, sort_order) values
  ('razorpay_clearing', 'Razorpay clearing', 'asset', 'Collected by Razorpay, not yet in our bank', 10),
  ('bank', 'Bank', 'asset', 'Our bank account', 20),
  ('accounts_receivable', 'Accounts receivable', 'asset', 'Invoiced, not yet paid', 30),
  ('revenue', 'Revenue: platform fees', 'income', 'What ChargeKaro earned', 40),
  ('partner_payable', 'Partner payable', 'liability', 'Money we hold for stations, restaurants, garages', 50),
  ('customer_refunds_payable', 'Customer refunds payable', 'liability', 'Refunds approved, not yet sent', 60),
  ('gst_output', 'GST output payable', 'liability', 'GST to pay the government', 70),
  ('tcs_payable', 'TCS payable', 'liability', 'GST TCS held back from partner payouts', 80),
  ('tds_payable', 'TDS payable', 'liability', 'Income tax TDS held back from partner payouts', 90),
  ('gateway_fees', 'Gateway fees', 'expense', 'Razorpay fees and their GST', 100),
  ('discounts_funded', 'Discounts we fund', 'expense', 'Promotions paid by ChargeKaro', 110),
  ('operating_expenses', 'Operating expenses', 'expense', 'Approved platform expenses', 120)
on conflict (code) do nothing;

-------------------------------------------------------------------------------
-- Orders, journal
-------------------------------------------------------------------------------

create table if not exists public.fin_orders (
  id uuid primary key default gen_random_uuid(),
  stream_code text not null references public.fin_streams (code),
  source_type text not null check (source_type ~ '^[a-z_]{2,30}$'),   -- booking, food_order, ...
  source_id uuid not null,
  reference text not null,
  customer_id uuid references public.profiles (id),
  payer_business_id uuid references public.businesses (id),
  payee_type text,
  payee_id uuid,
  payee_name text,
  station_id uuid references public.stations (id),
  city text,
  status text,
  occurred_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (source_type, source_id)
);

create index if not exists fin_orders_stream_idx on public.fin_orders (stream_code, occurred_at desc);
create index if not exists fin_orders_payee_idx on public.fin_orders (payee_id);
create index if not exists fin_orders_reference_idx on public.fin_orders (lower(reference));
drop trigger if exists fin_orders_updated_at on public.fin_orders;
create trigger fin_orders_updated_at before update on public.fin_orders
  for each row execute function private.set_updated_at();

create table if not exists public.fin_order_lines (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.fin_orders (id) on delete cascade,
  kind text not null check (kind in ('platform_fee', 'platform_fee_gst', 'partner_amount', 'partner_gst', 'discount', 'tcs', 'tds')),
  amount_paise bigint not null check (amount_paise >= 0),
  -- For discounts: who pays for it.
  funded_by text check (funded_by is null or funded_by in ('chargekaro', 'partner')),
  note text,
  created_at timestamptz not null default now(),
  unique (order_id, kind)
);

create table if not exists public.fin_journal (
  id bigint generated always as identity primary key,
  -- One per money event: a repeated webhook posts nothing twice.
  entry_key text not null unique,
  event text not null check (event in ('payment', 'refund', 'gateway_fee', 'payout', 'expense', 'expense_void', 'settlement', 'adjustment')),
  occurred_at timestamptz not null,
  order_id uuid references public.fin_orders (id),
  stream_code text references public.fin_streams (code),
  memo text,
  legacy_ledger_id bigint unique references public.ledger_entries (id),
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);

create index if not exists fin_journal_occurred_idx on public.fin_journal (occurred_at);
create index if not exists fin_journal_order_idx on public.fin_journal (order_id);

create table if not exists public.fin_journal_lines (
  id bigint generated always as identity primary key,
  journal_id bigint not null references public.fin_journal (id),
  account_code text not null references public.fin_accounts (code),
  debit_paise bigint not null default 0 check (debit_paise >= 0),
  credit_paise bigint not null default 0 check (credit_paise >= 0),
  -- Copied from the entry / order so reports group without joins.
  occurred_at timestamptz not null,
  event text not null,
  stream_code text references public.fin_streams (code),
  order_id uuid references public.fin_orders (id),
  payee_type text,
  payee_id uuid,
  city text,
  expense_id uuid,
  check ((debit_paise > 0) <> (credit_paise > 0))
);

create index if not exists fin_journal_lines_journal_idx on public.fin_journal_lines (journal_id);
create index if not exists fin_journal_lines_report_idx on public.fin_journal_lines (occurred_at, stream_code, account_code);
create index if not exists fin_journal_lines_order_idx on public.fin_journal_lines (order_id);
create index if not exists fin_journal_lines_payee_idx on public.fin_journal_lines (payee_id) where payee_id is not null;

-- Append-only, like ledger_entries.
drop trigger if exists fin_journal_immutable on public.fin_journal;
create trigger fin_journal_immutable before update or delete on public.fin_journal
  for each row execute function private.prevent_mutation();
drop trigger if exists fin_journal_lines_immutable on public.fin_journal_lines;
create trigger fin_journal_lines_immutable before update or delete on public.fin_journal_lines
  for each row execute function private.prevent_mutation();
drop trigger if exists fin_journal_no_truncate on public.fin_journal;
create trigger fin_journal_no_truncate before truncate on public.fin_journal
  for each statement execute function private.prevent_mutation();
drop trigger if exists fin_journal_lines_no_truncate on public.fin_journal_lines;
create trigger fin_journal_lines_no_truncate before truncate on public.fin_journal_lines
  for each statement execute function private.prevent_mutation();

-- Every entry must balance (checked at commit, so lines can be added one by one).
create or replace function private.fin_check_balance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_diff bigint;
  v_n int;
begin
  select coalesce(sum(debit_paise - credit_paise), 0), count(*) into v_diff, v_n
    from public.fin_journal_lines where journal_id = new.journal_id;
  if v_diff <> 0 or v_n < 2 then
    raise exception using errcode = 'PT422', message = 'unbalanced_entry',
      detail = format('Journal entry %s is off by %s paise (%s lines)', new.journal_id, v_diff, v_n);
  end if;
  return null;
end;
$$;

drop trigger if exists fin_journal_lines_balanced on public.fin_journal_lines;
create constraint trigger fin_journal_lines_balanced after insert on public.fin_journal_lines
  deferrable initially deferred
  for each row execute function private.fin_check_balance();

-- Postings that failed (bad data); payments never fail because of the ledger.
create table if not exists public.fin_posting_errors (
  id bigint generated always as identity primary key,
  source text not null,
  error text not null,
  resolved_at timestamptz,
  created_at timestamptz not null default now()
);

alter table public.fin_streams enable row level security;
alter table public.fin_settings enable row level security;
alter table public.fin_tax_rules enable row level security;
alter table public.fin_accounts enable row level security;
alter table public.fin_orders enable row level security;
alter table public.fin_order_lines enable row level security;
alter table public.fin_journal enable row level security;
alter table public.fin_journal_lines enable row level security;
alter table public.fin_posting_errors enable row level security;
-- No policies: all access goes through the security-definer functions below.

insert into public.platform_permissions (code, description) values
  ('finance.settings.manage', 'Change revenue streams, tax rules and GST registration')
on conflict (code) do nothing;

-------------------------------------------------------------------------------
-- Posting helpers
-------------------------------------------------------------------------------

-- Splits a gross fee into (net, gst) when GST applies on that date.
create or replace function private.fin_split(p_stream text, p_kind text, p_amount bigint, p_at timestamptz)
returns table (net bigint, gst bigint)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from date;
  v_rule public.fin_tax_rules;
  v_day date := (p_at at time zone 'Asia/Kolkata')::date;
begin
  select gst_from into v_from from public.fin_settings where id;
  if v_from is null or v_day < v_from or p_amount = 0 then
    return query select p_amount, 0::bigint;
    return;
  end if;
  select * into v_rule from public.fin_tax_rules
   where stream_code = p_stream and line_kind = p_kind and valid_from <= v_day and (valid_to is null or valid_to > v_day)
   order by valid_from desc limit 1;
  if not found or v_rule.rate_bp = 0 or not v_rule.inclusive then
    return query select p_amount, 0::bigint;
    return;
  end if;
  -- Gross includes GST: net = gross / (1 + rate), GST takes the rounding.
  return query select round(p_amount * 10000.0 / (10000 + v_rule.rate_bp))::bigint,
                      p_amount - round(p_amount * 10000.0 / (10000 + v_rule.rate_bp))::bigint;
end;
$$;

-- Posts one balanced entry. p_lines: [{"a": account, "d": paise, "c": paise,
-- "payee_type"?, "payee_id"?, "expense_id"?}]. Zero lines are skipped.
-- Returns the entry id; an entry_key already posted returns the existing id.
create or replace function private.fin_post(
  p_key text,
  p_event text,
  p_at timestamptz,
  p_order uuid,
  p_stream text,
  p_memo text,
  p_lines jsonb,
  p_legacy bigint default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id bigint;
  v_o public.fin_orders;
  v_l jsonb;
  v_d bigint;
  v_c bigint;
  v_sum bigint := 0;
  v_n int := 0;
begin
  select id into v_id from public.fin_journal where entry_key = p_key;
  if found then
    return v_id;
  end if;
  if p_order is not null then
    select * into v_o from public.fin_orders where id = p_order;
  end if;
  for v_l in select * from jsonb_array_elements(p_lines) loop
    v_d := coalesce((v_l ->> 'd')::bigint, 0);
    v_c := coalesce((v_l ->> 'c')::bigint, 0);
    if v_d < 0 or v_c < 0 then
      perform private.raise_error(422, 'negative_line', p_key);
    end if;
    v_sum := v_sum + v_d - v_c;
    if v_d > 0 or v_c > 0 then v_n := v_n + 1; end if;
  end loop;
  if v_sum <> 0 then
    perform private.raise_error(422, 'unbalanced_entry', format('%s is off by %s paise', p_key, v_sum));
  end if;
  if v_n < 2 then
    return null;   -- nothing to post (all amounts zero)
  end if;
  insert into public.fin_journal (entry_key, event, occurred_at, order_id, stream_code, memo, legacy_ledger_id, created_by)
  values (p_key, p_event, p_at, p_order, coalesce(p_stream, v_o.stream_code), p_memo, p_legacy, (select auth.uid()))
  returning id into v_id;
  for v_l in select * from jsonb_array_elements(p_lines) loop
    v_d := coalesce((v_l ->> 'd')::bigint, 0);
    v_c := coalesce((v_l ->> 'c')::bigint, 0);
    continue when v_d = 0 and v_c = 0;
    insert into public.fin_journal_lines (journal_id, account_code, debit_paise, credit_paise, occurred_at, event,
                                          stream_code, order_id, payee_type, payee_id, city, expense_id)
    values (v_id, v_l ->> 'a', v_d, v_c, p_at, p_event, coalesce(p_stream, v_o.stream_code), p_order,
            coalesce(v_l ->> 'payee_type', case when v_l ->> 'a' = 'partner_payable' then v_o.payee_type end),
            coalesce((v_l ->> 'payee_id')::uuid, case when v_l ->> 'a' = 'partner_payable' then v_o.payee_id end),
            v_o.city, (v_l ->> 'expense_id')::uuid);
  end loop;
  return v_id;
end;
$$;

-- The finance order of a booking (created on first use).
create or replace function private.fin_booking_order(p_booking uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_b public.bookings;
  v_s public.stations;
  v_name text;
  v_stream text;
begin
  select id into v_id from public.fin_orders where source_type = 'booking' and source_id = p_booking;
  if found then
    return v_id;
  end if;
  select * into v_b from public.bookings where id = p_booking;
  if not found then
    return null;
  end if;
  select * into v_s from public.stations where id = v_b.station_id;
  v_stream := case when coalesce(v_b.charge_amount_paise, 0) > 0 then 'prepaid_charging' else 'booking_fee' end;
  if v_stream = 'prepaid_charging' then
    select coalesce(display_name, legal_name) into v_name from public.businesses where id = v_s.business_id;
  end if;
  insert into public.fin_orders (stream_code, source_type, source_id, reference, customer_id, payee_type, payee_id, payee_name,
                                 station_id, city, status, occurred_at)
  values (v_stream, 'booking', v_b.id, v_b.reference, v_b.customer_id,
          case when v_stream = 'prepaid_charging' then 'station' end,
          case when v_stream = 'prepaid_charging' then v_s.business_id end,
          case when v_stream = 'prepaid_charging' then coalesce(v_name, v_s.name) end,
          v_s.id, initcap(trim(v_s.city)), v_b.status::text, v_b.created_at)
  on conflict (source_type, source_id) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.fin_orders where source_type = 'booking' and source_id = p_booking;
  end if;
  insert into public.fin_order_lines (order_id, kind, amount_paise)
  values (v_id, 'platform_fee', coalesce(v_b.booking_fee_paise, 0))
  on conflict do nothing;
  if coalesce(v_b.charge_amount_paise, 0) > 0 then
    insert into public.fin_order_lines (order_id, kind, amount_paise, note)
    values (v_id, 'partner_amount', v_b.charge_amount_paise,
            format('Charging %s kWh', coalesce(v_b.charge_kwh::text, '?')))
    on conflict do nothing;
  end if;
  return v_id;
end;
$$;

-- Copies one old ledger_entries row into the journal.
create or replace function private.fin_mirror_ledger(p_le public.ledger_entries)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order uuid;
  v_stream text;
  v_a bigint := abs(p_le.amount_paise);
  v_net bigint;
  v_gst bigint;
  v_key text := 'ledger:' || p_le.id;
  v_mode text;
begin
  if p_le.booking_id is not null then
    v_order := private.fin_booking_order(p_le.booking_id);
    select stream_code into v_stream from public.fin_orders where id = v_order;
  end if;
  v_stream := coalesce(v_stream, 'booking_fee');

  case p_le.entry_type
    when 'booking_fee_collected' then
      select s.net, s.gst into v_net, v_gst from private.fin_split(v_stream, 'platform_fee', v_a, p_le.occurred_at) s;
      return private.fin_post(v_key, 'payment', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'razorpay_clearing', 'd', v_a),
        jsonb_build_object('a', 'revenue', 'c', v_net),
        jsonb_build_object('a', 'gst_output', 'c', v_gst)), p_le.id);
    when 'booking_fee_refunded' then
      select s.net, s.gst into v_net, v_gst from private.fin_split(v_stream, 'platform_fee', v_a, p_le.occurred_at) s;
      return private.fin_post(v_key, 'refund', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'revenue', 'd', v_net),
        jsonb_build_object('a', 'gst_output', 'd', v_gst),
        jsonb_build_object('a', 'razorpay_clearing', 'c', v_a)), p_le.id);
    when 'gateway_fee', 'gateway_fee_tax' then
      return private.fin_post(v_key, 'gateway_fee', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'gateway_fees', 'd', v_a),
        jsonb_build_object('a', 'razorpay_clearing', 'c', v_a)), p_le.id);
    when 'charging_collected' then
      return private.fin_post(v_key, 'payment', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'razorpay_clearing', 'd', v_a),
        jsonb_build_object('a', 'partner_payable', 'c', v_a)), p_le.id);
    when 'charging_refunded' then
      return private.fin_post(v_key, 'refund', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'partner_payable', 'd', v_a),
        jsonb_build_object('a', 'razorpay_clearing', 'c', v_a)), p_le.id);
    when 'charging_paid_to_partner' then
      -- Route transfers leave from the Razorpay balance; manual payouts from the bank.
      select mode into v_mode from public.charge_settlements where booking_id = p_le.booking_id;
      return private.fin_post(v_key, 'payout', p_le.occurred_at, v_order, v_stream, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'partner_payable', 'd', v_a),
        jsonb_build_object('a', case when v_mode = 'manual' then 'bank' else 'razorpay_clearing' end, 'c', v_a)), p_le.id);
    when 'operating_expense' then
      return private.fin_post(v_key, 'expense', p_le.occurred_at, null, null, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'operating_expenses', 'd', v_a, 'expense_id', p_le.expense_id),
        jsonb_build_object('a', 'bank', 'c', v_a, 'expense_id', p_le.expense_id)), p_le.id);
    when 'operating_expense_reversal' then
      return private.fin_post(v_key, 'expense_void', p_le.occurred_at, null, null, p_le.memo, jsonb_build_array(
        jsonb_build_object('a', 'bank', 'd', v_a, 'expense_id', p_le.expense_id),
        jsonb_build_object('a', 'operating_expenses', 'c', v_a, 'expense_id', p_le.expense_id)), p_le.id);
    else
      insert into public.fin_posting_errors (source, error) values (v_key, 'Unknown ledger type ' || p_le.entry_type::text);
      return null;
  end case;
end;
$$;

create or replace function private.fin_on_ledger_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    perform private.fin_mirror_ledger(new);
  exception when others then
    -- Never block a payment because of the finance copy; admins see it on Attention.
    insert into public.fin_posting_errors (source, error) values ('ledger:' || new.id, sqlerrm);
  end;
  return null;
end;
$$;

drop trigger if exists ledger_entries_to_journal on public.ledger_entries;
create trigger ledger_entries_to_journal after insert on public.ledger_entries
  for each row execute function private.fin_on_ledger_entry();

-- Keep the order status in step with the booking.
create or replace function private.fin_on_booking_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.fin_orders set status = new.status::text
   where source_type = 'booking' and source_id = new.id and status is distinct from new.status::text;
  return null;
end;
$$;

drop trigger if exists bookings_fin_status on public.bookings;
create trigger bookings_fin_status after update of status on public.bookings
  for each row execute function private.fin_on_booking_status();

-------------------------------------------------------------------------------
-- Food orders: posting recipe
--
-- A food order is created only once it is paid (status 'placed'), so:
--   placed               customer paid: clearing / restaurant payable + our fee
--   rejected, auto-cancelled   full refund: the payment entry reversed
--   paid_out_at set      restaurant paid from the bank
-------------------------------------------------------------------------------

create or replace function private.fin_food_sync(p_food uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_f public.food_orders;
  v_r public.restaurants;
  v_order uuid;
  v_net bigint;
  v_gst bigint;
  v_ref text;
begin
  select * into v_f from public.food_orders where id = p_food;
  if not found then
    return null;
  end if;
  select * into v_r from public.restaurants where id = v_f.restaurant_id;
  v_ref := 'FO-' || upper(left(replace(v_f.id::text, '-', ''), 6));

  insert into public.fin_orders (stream_code, source_type, source_id, reference, customer_id, payee_type, payee_id, payee_name,
                                 station_id, city, status, occurred_at)
  values ('food_order', 'food_order', v_f.id, v_ref, v_f.customer_id, 'restaurant', v_r.id, v_r.name,
          null, initcap(trim(v_r.city)), v_f.status::text, v_f.created_at)
  on conflict (source_type, source_id) do update set status = excluded.status
  returning id into v_order;

  insert into public.fin_order_lines (order_id, kind, amount_paise, funded_by, note) values
    (v_order, 'platform_fee', v_f.platform_fee_paise, null, null),
    (v_order, 'partner_amount', v_f.restaurant_payout_paise, null, 'Food after discount, with food GST'),
    (v_order, 'discount', v_f.discount_paise, 'partner', format('%s%% restaurant discount', v_f.discount_percent))
  on conflict do nothing;

  select s.net, s.gst into v_net, v_gst from private.fin_split('food_order', 'platform_fee', v_f.platform_fee_paise, v_f.created_at) s;
  perform private.fin_post('food:' || v_f.id || ':paid', 'payment', v_f.created_at, v_order, 'food_order', 'Food order paid',
    jsonb_build_array(
      jsonb_build_object('a', 'razorpay_clearing', 'd', v_f.total_paise),
      jsonb_build_object('a', 'partner_payable', 'c', v_f.restaurant_payout_paise),
      jsonb_build_object('a', 'revenue', 'c', v_net),
      jsonb_build_object('a', 'gst_output', 'c', v_gst)));

  if v_f.status::text in ('rejected', 'auto_cancelled') then
    perform private.fin_post('food:' || v_f.id || ':refund', 'refund', coalesce(v_f.closed_at, v_f.updated_at), v_order, 'food_order',
      case when v_f.status::text = 'rejected' then 'Rejected by restaurant: full refund' else 'Not accepted in time: full refund' end,
      jsonb_build_array(
        jsonb_build_object('a', 'partner_payable', 'd', v_f.restaurant_payout_paise),
        jsonb_build_object('a', 'revenue', 'd', v_net),
        jsonb_build_object('a', 'gst_output', 'd', v_gst),
        jsonb_build_object('a', 'razorpay_clearing', 'c', v_f.total_paise)));
  end if;

  if v_f.paid_out_at is not null and v_f.status::text in ('picked_up', 'no_show') then
    perform private.fin_post('food:' || v_f.id || ':payout', 'payout', v_f.paid_out_at, v_order, 'food_order', 'Paid to restaurant',
      jsonb_build_array(
        jsonb_build_object('a', 'partner_payable', 'd', v_f.restaurant_payout_paise),
        jsonb_build_object('a', 'bank', 'c', v_f.restaurant_payout_paise)));
  end if;
  return v_order;
end;
$$;

create or replace function private.fin_on_food_order()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    perform private.fin_food_sync(new.id);
  exception when others then
    insert into public.fin_posting_errors (source, error) values ('food:' || new.id, sqlerrm);
  end;
  return null;
end;
$$;

drop trigger if exists food_orders_to_journal on public.food_orders;
create trigger food_orders_to_journal after insert or update of status, paid_out_at on public.food_orders
  for each row execute function private.fin_on_food_order();

-------------------------------------------------------------------------------
-- Reports (finance.read)
-------------------------------------------------------------------------------

-- Per-stream totals over journal lines already filtered by the caller.
create or replace function private.fin_bucket(p_from date, p_to date)
returns text
language sql
immutable
as $$
  select case when p_to - p_from <= 31 then 'day' when p_to - p_from <= 186 then 'week' else 'month' end;
$$;

-- Journal lines in [p_start, p_end), optionally one city (lower-case).
create or replace function private.fin_lines(p_start timestamptz, p_end timestamptz, p_city text)
returns setof public.fin_journal_lines
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.fin_journal_lines l
   where l.occurred_at >= p_start and l.occurred_at < p_end
     and (p_city is null or lower(l.city) = p_city);
$$;

-- Overview for the dates (IST days) and optional city: one row per stream from
-- the registry, totals, the revenue series by stream, and partner money held.
create or replace function public.fin_overview(p_from date, p_to date, p_city text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_city text := nullif(lower(trim(coalesce(p_city, ''))), '');
  v_start timestamptz;
  v_end timestamptz;
  v_bucket text;
  v_streams jsonb;
  v_totals jsonb;
  v_series jsonb;
  v_opex bigint;
  v_held bigint;
begin
  perform private.require_platform_permission('finance.read');
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  v_bucket := private.fin_bucket(p_from, p_to);

  with agg as (
    select stream_code,
           count(distinct order_id) filter (where event = 'payment') as orders,
           coalesce(sum(debit_paise) filter (where event = 'payment' and account_code in ('razorpay_clearing', 'accounts_receivable')), 0) as paid,
           coalesce(sum(credit_paise) filter (where event = 'refund' and account_code = 'razorpay_clearing'), 0) as refunded,
           coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'revenue'), 0) as revenue,
           coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'gst_output'), 0) as gst,
           coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'partner_payable' and event in ('payment', 'refund')), 0) as partner,
           coalesce(sum(debit_paise - credit_paise) filter (where account_code = 'gateway_fees'), 0) as fees
      from private.fin_lines(v_start, v_end, v_city)
     where stream_code is not null
     group by stream_code
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', s.code, 'name', s.name, 'color', s.color, 'unit_label', s.unit_label, 'fee_note', s.fee_note,
           'payee_type', s.payee_type, 'is_active', s.is_active,
           'orders', coalesce(a.orders, 0), 'customer_paid_paise', coalesce(a.paid, 0),
           'refunded_paise', coalesce(a.refunded, 0), 'revenue_paise', coalesce(a.revenue, 0),
           'gst_paise', coalesce(a.gst, 0), 'partner_paise', coalesce(a.partner, 0),
           'gateway_fees_paise', coalesce(a.fees, 0), 'net_paise', coalesce(a.revenue, 0) - coalesce(a.fees, 0))
           order by s.sort_order, s.name), '[]'::jsonb),
         jsonb_build_object(
           'orders', coalesce(sum(a.orders), 0), 'customer_paid_paise', coalesce(sum(a.paid), 0),
           'refunded_paise', coalesce(sum(a.refunded), 0), 'revenue_paise', coalesce(sum(a.revenue), 0),
           'gst_paise', coalesce(sum(a.gst), 0), 'partner_paise', coalesce(sum(a.partner), 0),
           'gateway_fees_paise', coalesce(sum(a.fees), 0), 'net_paise', coalesce(sum(a.revenue - a.fees), 0))
    into v_streams, v_totals
    from public.fin_streams s
    left join agg a on a.stream_code = s.code
   where s.is_active or a.stream_code is not null;

  -- Expenses are company-wide: not split by city.
  select coalesce(sum(debit_paise - credit_paise), 0) into v_opex
    from public.fin_journal_lines
   where account_code = 'operating_expenses' and occurred_at >= v_start and occurred_at < v_end;

  select coalesce(sum(credit_paise - debit_paise), 0) into v_held
    from public.fin_journal_lines
   where account_code = 'partner_payable' and occurred_at < v_end
     and (v_city is null or lower(city) = v_city);

  with days as (
    select d::date as day from generate_series(p_from, p_to, interval '1 day') d
  ), buckets as (
    select distinct case v_bucket when 'day' then day when 'week' then date_trunc('week', day)::date
                    else date_trunc('month', day)::date end as start
      from days
  ), rev as (
    select case v_bucket when 'day' then d when 'week' then date_trunc('week', d)::date else date_trunc('month', d)::date end as start,
           stream_code, sum(credit_paise - debit_paise) as paise
      from (select (occurred_at at time zone 'Asia/Kolkata')::date as d, * from private.fin_lines(v_start, v_end, v_city) where account_code = 'revenue' and stream_code is not null) x
     group by 1, 2
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'start', b.start,
           'values', coalesce((select jsonb_object_agg(r.stream_code, r.paise) from rev r where r.start = b.start), '{}'::jsonb))
           order by b.start), '[]'::jsonb)
    into v_series
    from buckets b;

  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'city', p_city, 'bucket', v_bucket,
    'streams', v_streams,
    'totals', v_totals || jsonb_build_object('expenses_paise', v_opex,
                                             'profit_paise', (v_totals ->> 'net_paise')::bigint - v_opex,
                                             'partner_held_paise', v_held),
    'series', v_series,
    'gst_from', (select gst_from from public.fin_settings where id),
    'posting_errors', (select count(*) from public.fin_posting_errors where resolved_at is null),
    'cities', coalesce((select jsonb_agg(c order by c) from (select distinct city as c from public.fin_orders where city is not null and city <> '') x), '[]'::jsonb));
end;
$$;

-- One stream's page: totals, its orders (newest first) and top partners.
create or replace function public.fin_stream_orders(
  p_stream text,
  p_from date,
  p_to date,
  p_city text default null,
  p_search text default null,
  p_status text default null,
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
  v_city text := nullif(lower(trim(coalesce(p_city, ''))), '');
  v_q text := nullif(lower(trim(coalesce(p_search, ''))), '');
  v_status text := nullif(trim(coalesce(p_status, '')), '');
  v_start timestamptz;
  v_end timestamptz;
  v_s public.fin_streams;
  v_result jsonb;
begin
  perform private.require_platform_permission('finance.read');
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  select * into v_s from public.fin_streams where code = p_stream;
  if not found then
    perform private.raise_error(404, 'stream_not_found');
  end if;
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';

  with o as (
    select o.*
      from public.fin_orders o
     where o.stream_code = p_stream and o.occurred_at >= v_start and o.occurred_at < v_end
       and (v_city is null or lower(o.city) = v_city)
  ), money as (
    select l.order_id,
           coalesce(sum(l.debit_paise) filter (where l.event = 'payment' and l.account_code in ('razorpay_clearing', 'accounts_receivable')), 0) as paid,
           coalesce(sum(l.credit_paise) filter (where l.event = 'refund' and l.account_code = 'razorpay_clearing'), 0) as refunded,
           coalesce(sum(l.credit_paise - l.debit_paise) filter (where l.account_code in ('revenue', 'gst_output')), 0) as fee,
           coalesce(sum(l.credit_paise - l.debit_paise) filter (where l.account_code = 'partner_payable' and l.event in ('payment', 'refund')), 0) as partner,
           coalesce(sum(l.debit_paise) filter (where l.account_code = 'partner_payable' and l.event = 'payout'), 0) as paid_out,
           coalesce(sum(l.debit_paise - l.credit_paise) filter (where l.account_code = 'gateway_fees'), 0) as fees
      from public.fin_journal_lines l
     where l.order_id in (select id from o)
     group by l.order_id
  ), rows as (
    select o.*, coalesce(m.paid, 0) as paid, coalesce(m.refunded, 0) as refunded, coalesce(m.fee, 0) as fee,
           coalesce(m.partner, 0) as partner, coalesce(m.paid_out, 0) as paid_out, coalesce(m.fees, 0) as fees,
           coalesce((select amount_paise from public.fin_order_lines ol where ol.order_id = o.id and ol.kind = 'discount'), 0) as discount
      from o left join money m on m.order_id = o.id
  ), filtered as (
    select * from rows r
     where (v_status is null or r.status = v_status)
       and (v_q is null or lower(r.reference) like '%' || v_q || '%' or lower(coalesce(r.payee_name, '')) like '%' || v_q || '%'
            or lower(coalesce(r.city, '')) like '%' || v_q || '%')
  )
  select jsonb_build_object(
    'stream', to_jsonb(v_s) - 'updated_by' - 'created_at' - 'updated_at',
    'summary', (select jsonb_build_object(
        'orders', count(*), 'customer_paid_paise', coalesce(sum(paid), 0), 'refunded_paise', coalesce(sum(refunded), 0),
        'refunded_orders', count(*) filter (where refunded > 0),
        'fee_paise', coalesce(sum(fee), 0), 'partner_paise', coalesce(sum(partner), 0),
        'partner_owed_paise', coalesce(sum(partner - paid_out), 0),
        'discount_paise', coalesce(sum(discount), 0), 'gateway_fees_paise', coalesce(sum(fees), 0),
        'net_paise', coalesce(sum(fee), 0) - coalesce(sum(fees), 0)) from rows),
    'statuses', coalesce((select jsonb_agg(distinct status) from rows where status is not null), '[]'::jsonb),
    'total', (select count(*) from filtered),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', f.id, 'reference', f.reference, 'occurred_at', f.occurred_at, 'status', f.status,
        'payee_name', f.payee_name, 'city', f.city, 'customer_paid_paise', f.paid, 'refunded_paise', f.refunded,
        'fee_paise', f.fee, 'partner_paise', f.partner, 'discount_paise', f.discount) order by f.occurred_at desc)
        from (select * from filtered order by occurred_at desc limit greatest(1, least(coalesce(p_limit, 50), 200)) offset greatest(coalesce(p_offset, 0), 0)) f),
        '[]'::jsonb),
    'top_payees', coalesce((select jsonb_agg(t order by (t ->> 'fee_paise')::bigint desc) from (
        select jsonb_build_object('payee_id', payee_id, 'name', max(payee_name), 'city', max(city), 'orders', count(*),
                                  'fee_paise', sum(fee), 'partner_paise', sum(partner)) as t
          from rows where payee_id is not null group by payee_id
          order by sum(fee) desc limit 5) x), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$$;

-- Everything about one order: what it is made of and every money entry.
create or replace function public.fin_order_trail(p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_o public.fin_orders;
begin
  perform private.require_platform_permission('finance.read');
  select * into v_o from public.fin_orders where id = p_order;
  if not found then
    perform private.raise_error(404, 'order_not_found');
  end if;
  return jsonb_build_object(
    'order', to_jsonb(v_o) || jsonb_build_object(
      'stream_name', (select name from public.fin_streams where code = v_o.stream_code),
      'stream_color', (select color from public.fin_streams where code = v_o.stream_code),
      'customer_name', (select full_name from public.profiles where id = v_o.customer_id),
      'station_name', (select name from public.stations where id = v_o.station_id)),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'amount_paise', amount_paise, 'funded_by', funded_by, 'note', note)
                                        order by array_position(array['partner_amount', 'partner_gst', 'discount', 'platform_fee', 'platform_fee_gst', 'tcs', 'tds'], kind))
                         from public.fin_order_lines where order_id = p_order), '[]'::jsonb),
    'entries', coalesce((select jsonb_agg(jsonb_build_object(
        'id', j.id, 'event', j.event, 'occurred_at', j.occurred_at, 'memo', j.memo,
        'lines', (select jsonb_agg(jsonb_build_object('account', l.account_code, 'account_name', a.name,
                                                      'debit_paise', l.debit_paise, 'credit_paise', l.credit_paise) order by l.id)
                    from public.fin_journal_lines l join public.fin_accounts a on a.code = l.account_code
                   where l.journal_id = j.id)) order by j.occurred_at, j.id)
        from public.fin_journal j where j.order_id = p_order), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'customer_paid_paise', coalesce(sum(debit_paise) filter (where event = 'payment' and account_code = 'razorpay_clearing'), 0),
        'refunded_paise', coalesce(sum(credit_paise) filter (where event = 'refund' and account_code = 'razorpay_clearing'), 0),
        'revenue_paise', coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'revenue'), 0),
        'gst_paise', coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'gst_output'), 0),
        'partner_paise', coalesce(sum(credit_paise - debit_paise) filter (where account_code = 'partner_payable' and event in ('payment', 'refund')), 0),
        'paid_out_paise', coalesce(sum(debit_paise) filter (where account_code = 'partner_payable' and event = 'payout'), 0),
        'gateway_fees_paise', coalesce(sum(debit_paise - credit_paise) filter (where account_code = 'gateway_fees'), 0))
        from public.fin_journal_lines where order_id = p_order));
end;
$$;

-- Finds orders by reference (BK-1042, FO-1A2B3C) across all streams.
create or replace function public.fin_find_orders(p_query text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_q text := lower(trim(coalesce(p_query, '')));
begin
  perform private.require_platform_permission('finance.read');
  if char_length(v_q) < 3 then
    return '[]'::jsonb;
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'reference', o.reference, 'stream_code', o.stream_code,
                                                       'stream_name', s.name, 'occurred_at', o.occurred_at, 'status', o.status))
                     from (select * from public.fin_orders where lower(reference) like '%' || v_q || '%'
                            order by occurred_at desc limit 20) o
                     join public.fin_streams s on s.code = o.stream_code), '[]'::jsonb);
end;
$$;

-- Profit and loss by IST month: revenue per stream, gateway fees, expenses per
-- category, operating profit.
create or replace function public.fin_profit_and_loss(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_from date := date_trunc('month', p_from)::date;
  v_to date := date_trunc('month', p_to)::date;
  v_start timestamptz;
  v_end timestamptz;
begin
  perform private.require_platform_permission('finance.read');
  if p_from is null or p_to is null or p_to < p_from or v_to - v_from > 731 then
    perform private.raise_error(422, 'invalid_range');
  end if;
  v_start := v_from::timestamp at time zone 'Asia/Kolkata';
  v_end := (v_to + interval '1 month')::timestamp at time zone 'Asia/Kolkata';
  return (
    with months as (
      select m::date as month from generate_series(v_from, v_to, interval '1 month') m
    ), l as (
      select date_trunc('month', (occurred_at at time zone 'Asia/Kolkata'))::date as month, *
        from public.fin_journal_lines
       where occurred_at >= v_start and occurred_at < v_end
    ), rev as (
      select s.code, s.name, s.color, s.sort_order,
             jsonb_agg(coalesce((select sum(credit_paise - debit_paise) from l where l.month = m.month and l.stream_code = s.code
                                    and l.account_code = 'revenue'), 0) order by m.month) as vals
        from public.fin_streams s cross join months m
       where s.is_active or exists (select 1 from l where l.stream_code = s.code and l.account_code = 'revenue')
       group by s.code, s.name, s.color, s.sort_order
    ), exp as (
      select coalesce(c.name, 'Other') as name,
             jsonb_agg(x.paise order by x.month) as vals
        from (select m.month, e.category_id,
                     coalesce((select sum(debit_paise - credit_paise) from l
                                join public.platform_expenses pe on pe.id = l.expense_id
                               where l.month = m.month and l.account_code = 'operating_expenses' and pe.category_id = e.category_id), 0) as paise
                from months m
                cross join (select distinct pe.category_id from l join public.platform_expenses pe on pe.id = l.expense_id
                             where l.account_code = 'operating_expenses') e) x
        left join public.expense_categories c on c.id = x.category_id
       group by c.name
    )
    select jsonb_build_object(
      'months', (select jsonb_agg(month order by month) from months),
      'revenue', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'name', name, 'color', color, 'values', vals) order by sort_order, name) from rev), '[]'::jsonb),
      'gateway_fees', (select jsonb_agg(coalesce((select sum(debit_paise - credit_paise) from l where l.month = m.month and l.account_code = 'gateway_fees'), 0) order by m.month) from months m),
      'expenses', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'values', vals) order by name) from exp), '[]'::jsonb),
      'expenses_total', (select jsonb_agg(coalesce((select sum(debit_paise - credit_paise) from l where l.month = m.month and l.account_code = 'operating_expenses'), 0) order by m.month) from months m))
  );
end;
$$;

-------------------------------------------------------------------------------
-- Settings: revenue streams, tax rules, GST registration
-------------------------------------------------------------------------------

create or replace function public.fin_settings_get()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('finance.read');
  return jsonb_build_object(
    'can_edit', private.has_platform_permission('finance.settings.manage'),
    'streams', coalesce((select jsonb_agg(to_jsonb(s) - 'updated_by' order by s.sort_order, s.name) from public.fin_streams s), '[]'::jsonb),
    'tax_rules', coalesce((select jsonb_agg(to_jsonb(t) order by t.stream_code, t.valid_from) from public.fin_tax_rules t), '[]'::jsonb),
    'accounts', coalesce((select jsonb_agg(to_jsonb(a) order by a.sort_order) from public.fin_accounts a), '[]'::jsonb),
    'gst_from', (select gst_from from public.fin_settings where id),
    'gstin', (select gstin from public.fin_settings where id));
end;
$$;

-- Adds a stream (new code) or edits one. Built-in streams keep their code.
create or replace function public.fin_save_stream(
  p_code text,
  p_name text,
  p_description text,
  p_color text,
  p_payer text,
  p_payee_type text,
  p_fee_note text,
  p_refund_rule text,
  p_unit_label text,
  p_is_active boolean,
  p_sort_order int default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text := lower(trim(coalesce(p_code, '')));
  v_before public.fin_streams;
  v_after public.fin_streams;
begin
  perform private.require_platform_permission('finance.settings.manage');
  if v_code !~ '^[a-z][a-z0-9_]{1,39}$' then
    perform private.raise_error(422, 'invalid_code', 'Use lower-case letters, digits and _ (like ev_insurance)');
  end if;
  select * into v_before from public.fin_streams where code = v_code;
  insert into public.fin_streams as s (code, name, description, color, payer, payee_type, fee_note, refund_rule, unit_label,
                                       is_active, sort_order, updated_by)
  values (v_code, trim(p_name), nullif(trim(coalesce(p_description, '')), ''), upper(coalesce(p_color, '#6B7280')),
          coalesce(p_payer, 'customer'), nullif(lower(trim(coalesce(p_payee_type, ''))), ''),
          nullif(trim(coalesce(p_fee_note, '')), ''), coalesce(nullif(trim(coalesce(p_refund_rule, '')), ''), 'Set later'),
          coalesce(nullif(trim(coalesce(p_unit_label, '')), ''), 'orders'), coalesce(p_is_active, true),
          coalesce(p_sort_order, (select coalesce(max(sort_order), 0) + 10 from public.fin_streams)), (select auth.uid()))
  on conflict (code) do update set
    name = excluded.name, description = excluded.description, color = excluded.color, payer = excluded.payer,
    payee_type = excluded.payee_type, fee_note = excluded.fee_note, refund_rule = excluded.refund_rule,
    unit_label = excluded.unit_label, is_active = excluded.is_active,
    sort_order = coalesce(p_sort_order, s.sort_order), updated_by = excluded.updated_by
  returning * into v_after;
  perform private.write_audit(case when v_before.code is null then 'fin_stream.created' else 'fin_stream.updated' end,
    'fin_streams', v_code, to_jsonb(v_before), to_jsonb(v_after));
  return to_jsonb(v_after) - 'updated_by';
end;
$$;

-- GST registration date: from this IST day our fees are split into revenue +
-- GST using fin_tax_rules. Null turns the split off again for later postings.
create or replace function public.fin_set_gst_registration(p_gst_from date, p_gstin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before public.fin_settings;
  v_after public.fin_settings;
begin
  perform private.require_platform_permission('finance.settings.manage');
  select * into v_before from public.fin_settings where id;
  update public.fin_settings
     set gst_from = p_gst_from, gstin = nullif(upper(trim(coalesce(p_gstin, ''))), ''),
         updated_by = (select auth.uid()), updated_at = now()
   where id
  returning * into v_after;
  perform private.write_audit('fin_settings.gst', 'fin_settings', 'gst', to_jsonb(v_before), to_jsonb(v_after));
  return jsonb_build_object('gst_from', v_after.gst_from, 'gstin', v_after.gstin);
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke all on public.fin_streams, public.fin_settings, public.fin_tax_rules, public.fin_accounts, public.fin_orders,
  public.fin_order_lines, public.fin_journal, public.fin_journal_lines, public.fin_posting_errors from public, anon, authenticated;

revoke execute on function private.fin_check_balance() from public;
revoke execute on function private.fin_split(text, text, bigint, timestamptz) from public;
revoke execute on function private.fin_post(text, text, timestamptz, uuid, text, text, jsonb, bigint) from public;
revoke execute on function private.fin_booking_order(uuid) from public;
revoke execute on function private.fin_mirror_ledger(public.ledger_entries) from public;
revoke execute on function private.fin_on_ledger_entry() from public;
revoke execute on function private.fin_on_booking_status() from public;
revoke execute on function private.fin_food_sync(uuid) from public;
revoke execute on function private.fin_on_food_order() from public;
revoke execute on function private.fin_bucket(date, date) from public;
revoke execute on function private.fin_lines(timestamptz, timestamptz, text) from public;

revoke execute on function public.fin_overview(date, date, text) from public, anon;
revoke execute on function public.fin_stream_orders(text, date, date, text, text, text, int, int) from public, anon;
revoke execute on function public.fin_order_trail(uuid) from public, anon;
revoke execute on function public.fin_find_orders(text) from public, anon;
revoke execute on function public.fin_profit_and_loss(date, date) from public, anon;
revoke execute on function public.fin_settings_get() from public, anon;
revoke execute on function public.fin_save_stream(text, text, text, text, text, text, text, text, text, boolean, int) from public, anon;
revoke execute on function public.fin_set_gst_registration(date, text) from public, anon;

grant execute on function public.fin_overview(date, date, text) to authenticated;
grant execute on function public.fin_stream_orders(text, date, date, text, text, text, int, int) to authenticated;
grant execute on function public.fin_order_trail(uuid) to authenticated;
grant execute on function public.fin_find_orders(text) to authenticated;
grant execute on function public.fin_profit_and_loss(date, date) to authenticated;
grant execute on function public.fin_settings_get() to authenticated;
grant execute on function public.fin_save_stream(text, text, text, text, text, text, text, text, text, boolean, int) to authenticated;
grant execute on function public.fin_set_gst_registration(date, text) to authenticated;

-------------------------------------------------------------------------------
-- Copy the existing ledger and food orders into the journal (once; safe to re-run)
-------------------------------------------------------------------------------

do $$
declare
  v_le public.ledger_entries;
  v_f uuid;
begin
  for v_le in select * from public.ledger_entries order by id loop
    perform private.fin_mirror_ledger(v_le);
  end loop;
  for v_f in select id from public.food_orders order by created_at loop
    perform private.fin_food_sync(v_f);
  end loop;
end;
$$;
