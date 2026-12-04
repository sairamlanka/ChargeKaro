-- Prepaid walk-in charging.
--
-- The customer picks how much to charge (percentage, units or amount), the
-- server turns it into a bill (units x the point's price per kWh), the
-- customer pays the bill plus the booking fee in one Razorpay payment, and
-- only then can the station start charging.
--
-- Money flow (Razorpay Route when the business has a linked account):
--   * The order carries a transfer of the charging part to the business's
--     linked account, ON HOLD. The booking fee stays with ChargeKaro.
--   * Charging completed: any unused units are refunded to the customer
--     (that part of the transfer is reversed first), then the hold is
--     released and the business is paid.
--   * Station can't start / no-show / cancelled: the whole charging part is
--     reversed and refunded. The booking fee follows the refund policy.
--   * No linked account yet: the charging part stays in ChargeKaro's account
--     and shows as owed in Admin > Partner payouts until marked paid.
--
-- Every step is idempotent and retried by process-refunds (every few
-- minutes); nothing is lost if a call times out or a worker crashes.

-------------------------------------------------------------------------------
-- Ledger: charging money is tracked apart from booking-fee income
-------------------------------------------------------------------------------

alter type public.ledger_entry_type add value if not exists 'charging_collected';        -- + charging part captured
alter type public.ledger_entry_type add value if not exists 'charging_refunded';         -- - charging part refunded
alter type public.ledger_entry_type add value if not exists 'charging_paid_to_partner';  -- - paid out to the station's business

alter table public.ledger_entries drop constraint ledger_entries_sign;
alter table public.ledger_entries add constraint ledger_entries_sign check (
  (entry_type::text in ('booking_fee_collected', 'operating_expense_reversal', 'charging_collected') and amount_paise > 0)
  or (entry_type::text in ('booking_fee_refunded', 'gateway_fee', 'gateway_fee_tax', 'operating_expense',
                           'charging_refunded', 'charging_paid_to_partner') and amount_paise < 0));

comment on table public.ledger_entries is
  'Append-only platform ledger. Corrections are new reversal entries. Booking-fee income, platform costs, and '
  'charging money passing through to station businesses (charging_* types; nets to zero once paid out or refunded).';

-------------------------------------------------------------------------------
-- Where a business is paid: its Razorpay Route linked account
-------------------------------------------------------------------------------

alter table public.businesses
  add column if not exists razorpay_account_id text
    check (razorpay_account_id is null or razorpay_account_id ~ '^acc_[A-Za-z0-9]{6,40}$');

comment on column public.businesses.razorpay_account_id is
  'Razorpay Route linked account (acc_...) that receives prepaid charging money. Null = paid manually by ChargeKaro.';

-------------------------------------------------------------------------------
-- The bill on the booking
-------------------------------------------------------------------------------

alter table public.bookings
  add column if not exists charge_kwh numeric(7, 2) check (charge_kwh is null or charge_kwh > 0),
  add column if not exists charge_price_per_kwh_paise int check (charge_price_per_kwh_paise is null or charge_price_per_kwh_paise > 0),
  add column if not exists charge_amount_paise bigint not null default 0 check (charge_amount_paise >= 0),
  add column if not exists delivered_kwh numeric(7, 2) check (delivered_kwh is null or delivered_kwh >= 0);

comment on column public.bookings.charge_amount_paise is
  'Prepaid charging bill (paid with the booking fee). 0 = charging paid at the station.';
comment on column public.bookings.delivered_kwh is
  'Units the station reported when completing a prepaid charge. Unused units are refunded.';

-- Same as 20261104000100_customer_improvements.sql, plus the bill is immutable.
create or replace function private.booking_before_write()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_reschedule boolean := coalesce(current_setting('app.booking_reschedule', true) = 'on', false);
begin
  if tg_op = 'UPDATE' then
    if (new.charging_point_id is distinct from old.charging_point_id
          and current_setting('app.booking_reassign', true) is distinct from 'on'
          and not v_reschedule)
       or new.station_id is distinct from old.station_id
       or new.customer_id is distinct from old.customer_id
       or new.reference is distinct from old.reference
       or new.qr_token is distinct from old.qr_token
       or new.booking_fee_paise is distinct from old.booking_fee_paise
       or new.charge_amount_paise is distinct from old.charge_amount_paise
       or new.charge_kwh is distinct from old.charge_kwh
       or new.charge_price_per_kwh_paise is distinct from old.charge_price_per_kwh_paise
       or new.created_at is distinct from old.created_at then
      perform private.raise_error(403, 'protected_field', 'Booking identity, point, fee and bill are immutable');
    end if;
    if new.status is distinct from old.status
       and not private.is_valid_booking_transition(old.status, new.status)
       and not (current_setting('app.booking_override', true) = 'on'
                and private.is_valid_override_transition(old.status, new.status)) then
      perform private.raise_error(409, 'invalid_status_transition',
        format('Booking cannot move from %s to %s', old.status, new.status));
    end if;
    if new.period is distinct from old.period and old.status <> 'payment_pending'
       and not (v_reschedule and old.status = 'confirmed') then
      perform private.raise_error(409, 'booking_time_locked', 'Only unpaid holds can change time');
    end if;
    if new.charge_amount_paise > 0 and new.period is distinct from old.period and v_reschedule then
      perform private.raise_error(409, 'booking_time_locked', 'A prepaid charge cannot be rescheduled');
    end if;
  end if;
  new.occupancy := tstzrange(lower(new.period), upper(new.period) + make_interval(mins => new.buffer_minutes), '[)');
  return new;
end;
$$;

-- Total the customer pays for a booking.
create or replace function private.booking_total_paise(p_b public.bookings)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select p_b.booking_fee_paise + p_b.charge_amount_paise;
$$;

-- The charging part of an amount paid or refunded for a booking: whatever is
-- above the booking fee, up to the bill.
create or replace function private.charge_part(p_b public.bookings, p_amount bigint)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select greatest(0, least(p_amount - p_b.booking_fee_paise, p_b.charge_amount_paise));
$$;

-------------------------------------------------------------------------------
-- Refunds: how much of each refund is charging money
-------------------------------------------------------------------------------

alter table public.refunds
  add column if not exists charge_paise bigint not null default 0 check (charge_paise >= 0),
  add column if not exists gateway_reversal_id text;

comment on column public.refunds.charge_paise is
  'Part of this refund that is charging money. With Route it is first reversed from the business''s transfer.';

-------------------------------------------------------------------------------
-- Settlements: what each business is owed for a prepaid charge
-------------------------------------------------------------------------------

create table if not exists public.charge_settlements (
  booking_id uuid primary key references public.bookings (id) on delete restrict,
  business_id uuid not null references public.businesses (id) on delete restrict,
  payment_id uuid not null references public.payments (id) on delete restrict,
  mode text not null check (mode in ('route', 'manual')),
  linked_account_id text,
  amount_paise bigint not null check (amount_paise > 0),
  -- on_hold: paid, charging not finished. ready: completed, waiting for the
  -- payout. released (Route) / paid_manually: business paid. reversed:
  -- charge refunded in full, nothing owed. failed: payout needs a look.
  status text not null default 'on_hold'
    check (status in ('on_hold', 'ready', 'released', 'paid_manually', 'reversed', 'failed')),
  transfer_id text,
  payout_paise bigint check (payout_paise is null or payout_paise >= 0),
  paid_reference text check (paid_reference is null or char_length(paid_reference) <= 120),
  attempts int not null default 0,
  last_error text,
  claimed_at timestamptz,
  settled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (mode <> 'route' or linked_account_id is not null)
);

create index if not exists charge_settlements_status_idx on public.charge_settlements (status, created_at);
create index if not exists charge_settlements_business_idx on public.charge_settlements (business_id, created_at desc);
create trigger charge_settlements_updated_at before update on public.charge_settlements
  for each row execute function private.set_updated_at();
alter table public.charge_settlements enable row level security;
revoke all on public.charge_settlements from anon, authenticated;

-------------------------------------------------------------------------------
-- Booking hold: the walk-in bill is fixed when the point is assigned
-------------------------------------------------------------------------------

-- Same as 20261021000500_bookings.sql, plus: when create_walk_in_hold passes a
-- charge plan (chargekaro.charge_plan), the bill is worked out from the
-- assigned point's price and the booking waits for payment even when the
-- booking fee is zero.
create or replace function public.create_booking_hold(
  p_charging_point_id uuid,
  p_start_at timestamptz,
  p_end_at timestamptz,
  p_idempotency_key text,
  p_vehicle_label text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_existing public.bookings;
  v_booking public.bookings;
  v_fee bigint;
  v_hold int;
  v_station uuid;
  v_buffer int;
  v_plan jsonb := nullif(current_setting('chargekaro.charge_plan', true), '')::jsonb;
  v_price int;
  v_kwh numeric;
  v_charge bigint := 0;
  v_pay boolean;
begin
  if v_user is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 80 then
    perform private.raise_error(422, 'idempotency_key_required');
  end if;
  -- Retried request: return the original result instead of a second booking.
  select * into v_existing from public.bookings where customer_id = v_user and idempotency_key = p_idempotency_key;
  if found then
    return private.booking_json(v_existing);
  end if;

  -- Abuse limits: open holds and booking attempts per hour.
  if (select count(*) from public.bookings where customer_id = v_user and status = 'payment_pending' and hold_expires_at > now()) >= 2 then
    perform private.raise_error(409, 'too_many_pending_holds', 'Complete or cancel your pending booking first');
  end if;
  if (select count(*) from public.bookings where customer_id = v_user and created_at > now() - interval '1 hour') >= 10 then
    perform private.raise_error(409, 'rate_limited', 'Too many booking attempts; try again later');
  end if;

  perform private.assert_bookable(p_charging_point_id, p_start_at, p_end_at);

  select station_id, price_per_kwh_paise into v_station, v_price from public.charging_points where id = p_charging_point_id;
  select buffer_minutes into v_buffer from public.station_booking_policies where station_id = v_station;
  v_fee := (private.setting('booking_fee_paise'))::bigint;
  v_hold := (private.setting('payment_hold_minutes'))::int;

  -- Prepaid bill (walk-in only). No price on the point = pay at the station.
  if v_plan is not null and coalesce(v_price, 0) > 0 and v_plan ->> 'type' in ('units', 'amount', 'percent') then
    if v_plan ->> 'type' = 'amount' then
      v_charge := round((v_plan ->> 'value')::numeric * 100);
      v_kwh := round(v_charge::numeric / v_price, 2);
    else
      v_kwh := round((v_plan ->> 'kwh')::numeric, 2);
      -- Whole rupees, as shown in the app.
      v_charge := round(v_kwh * v_price / 100) * 100;
    end if;
    if v_kwh is null or v_kwh <= 0 or v_charge <= 0 then
      perform private.raise_error(422, 'invalid_charge_value', 'Enter how much to charge');
    end if;
  else
    v_kwh := null;
    v_price := null;
  end if;
  v_pay := v_fee > 0 or v_charge > 0;

  perform private.set_booking_context('system', 'Expired stale hold before new booking');
  update public.bookings
     set status = 'expired', payment_status = 'abandoned', expired_at = now()
   where charging_point_id = p_charging_point_id and status = 'payment_pending' and hold_expires_at <= now();

  perform private.set_booking_context('customer', null);
  begin
    insert into public.bookings (customer_id, station_id, charging_point_id, period, buffer_minutes, occupancy,
                                 status, payment_status, booking_fee_paise, hold_expires_at, confirmed_at,
                                 customer_display_name, vehicle_label, idempotency_key,
                                 charge_kwh, charge_price_per_kwh_paise, charge_amount_paise)
    values (v_user, v_station, p_charging_point_id, tstzrange(p_start_at, p_end_at, '[)'), v_buffer,
            tstzrange(p_start_at, p_end_at, '[)'),
            case when not v_pay then 'confirmed'::public.booking_status else 'payment_pending' end,
            case when not v_pay then 'not_required'::public.booking_payment_status else 'pending' end,
            v_fee,
            case when not v_pay then null else now() + make_interval(mins => v_hold) end,
            case when not v_pay then now() end,
            private.display_name_for(v_user), nullif(trim(p_vehicle_label), ''), p_idempotency_key,
            case when v_charge > 0 then v_kwh end, case when v_charge > 0 then v_price end, v_charge)
    returning * into v_booking;
  exception
    when exclusion_violation then
      perform private.raise_error(409, 'slot_unavailable', 'This slot was just taken. Please choose another slot.');
    when unique_violation then
      -- Same idempotency key raced with itself.
      select * into v_booking from public.bookings where customer_id = v_user and idempotency_key = p_idempotency_key;
      if not found then
        raise;
      end if;
      return private.booking_json(v_booking);
  end;

  if v_booking.status = 'confirmed' then
    perform private.on_booking_confirmed(v_booking.id);
  end if;
  return private.booking_json(v_booking);
end;
$$;

-- Walk-in: what to charge. Percentage, units or amount (time is still
-- accepted from older app versions; it is paid at the station).
--   units:   p_charge_value = kWh
--   amount:  p_charge_value = rupees (whole)
--   percent: p_charge_value = target % ; p_charge_kwh = kWh the app worked
--            out for the customer's car (the bill is per kWh)
drop function if exists public.create_walk_in_hold(uuid, int, text, public.connector_type, text, text, numeric);

create or replace function public.create_walk_in_hold(
  p_station_id uuid,
  p_minutes int,
  p_idempotency_key text,
  p_connector_type public.connector_type default null,
  p_vehicle_label text default null,
  p_charge_type text default 'time',
  p_charge_value numeric default null,
  p_charge_kwh numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_start timestamptz := date_trunc('minute', now());
  v_result jsonb;
  v_kwh numeric;
  v_plan jsonb;
begin
  if p_minutes is null or p_minutes < 5 or p_minutes > 1440 then
    perform private.raise_error(422, 'invalid_duration', 'Choose how long to charge');
  end if;
  if p_charge_type is null or p_charge_type not in ('time', 'units', 'amount', 'percent') then
    perform private.raise_error(422, 'invalid_charge_type', 'Charge type must be percent, units or amount');
  end if;
  if p_charge_type = 'units' then
    if p_charge_value is null or p_charge_value < 0.5 or p_charge_value > 300 then
      perform private.raise_error(422, 'invalid_charge_value', 'Units must be between 0.5 and 300 kWh');
    end if;
    v_kwh := p_charge_value;
  elsif p_charge_type = 'amount' then
    if p_charge_value is null or p_charge_value <> trunc(p_charge_value) or p_charge_value < 10 or p_charge_value > 20000 then
      perform private.raise_error(422, 'invalid_charge_value', 'Amount must be between Rs 10 and Rs 20,000');
    end if;
  elsif p_charge_type = 'percent' then
    if p_charge_value is null or p_charge_value <= 0 or p_charge_value > 100 then
      perform private.raise_error(422, 'invalid_charge_value', 'Percentage must be between 1 and 100');
    end if;
    if p_charge_kwh is null or p_charge_kwh < 0.5 or p_charge_kwh > 300 then
      perform private.raise_error(422, 'invalid_charge_value', 'Choose your car to work out the units');
    end if;
    v_kwh := p_charge_kwh;
  end if;
  v_plan := jsonb_build_object('type', p_charge_type, 'value', p_charge_value, 'kwh', v_kwh);

  perform set_config('chargekaro.walk_in', 'on', true);
  perform set_config('chargekaro.charge_plan', v_plan::text, true);
  begin
    v_result := public.create_station_booking_hold(
      p_station_id, v_start, v_start + make_interval(mins => p_minutes), p_idempotency_key, p_connector_type, p_vehicle_label);
  exception when others then
    perform set_config('chargekaro.walk_in', '', true);
    perform set_config('chargekaro.charge_plan', '', true);
    raise;
  end;
  perform set_config('chargekaro.walk_in', '', true);
  perform set_config('chargekaro.charge_plan', '', true);

  update public.bookings
     set booking_kind = 'walk_in',
         charge_plan = jsonb_build_object('type', p_charge_type, 'value', p_charge_value, 'minutes', p_minutes)
                       || case when v_kwh is not null then jsonb_build_object('kwh', v_kwh) else '{}'::jsonb end
   where id = (v_result ->> 'id')::uuid
     and customer_id = (select auth.uid())
     and booking_kind = 'advance';
  return private.booking_json((select b from public.bookings b where b.id = (v_result ->> 'id')::uuid))
         || jsonb_build_object('booking_kind', 'walk_in');
end;
$$;

revoke execute on function public.create_walk_in_hold(uuid, int, text, public.connector_type, text, text, numeric, numeric) from public, anon;
grant execute on function public.create_walk_in_hold(uuid, int, text, public.connector_type, text, text, numeric, numeric) to authenticated;

-------------------------------------------------------------------------------
-- Booking JSON: the bill
-------------------------------------------------------------------------------

-- Same as 20261104000200_reminders_waitlist_driver.sql, plus the bill.
create or replace function private.booking_json(p_booking public.bookings)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_booking.id,
    'reference', p_booking.reference,
    'station_id', p_booking.station_id,
    'charging_point_id', p_booking.charging_point_id,
    'start_at', lower(p_booking.period),
    'end_at', upper(p_booking.period),
    'status', p_booking.status,
    'payment_status', p_booking.payment_status,
    'booking_fee_paise', p_booking.booking_fee_paise,
    'currency', p_booking.currency,
    'hold_expires_at', p_booking.hold_expires_at,
    'reschedule_count', p_booking.reschedule_count,
    'rescheduled_at', p_booking.rescheduled_at,
    'original_start_at', lower(p_booking.original_period),
    'original_end_at', upper(p_booking.original_period),
    'can_reschedule', p_booking.charge_amount_paise = 0 and private.reschedule_problem(p_booking) is null,
    'reschedule_problem', case when p_booking.charge_amount_paise > 0 then 'prepaid_charge' else private.reschedule_problem(p_booking) end,
    'my_rating', (select r.rating from public.station_reviews r where r.booking_id = p_booking.id),
    'my_review_comment', (select r.comment from public.station_reviews r where r.booking_id = p_booking.id),
    'booked_for_other', p_booking.booked_for_other,
    'driver_phone', p_booking.driver_phone,
    'booking_kind', p_booking.booking_kind,
    'charge_plan', p_booking.charge_plan,
    'charge_kwh', p_booking.charge_kwh,
    'charge_price_per_kwh_paise', p_booking.charge_price_per_kwh_paise,
    'charge_amount_paise', p_booking.charge_amount_paise,
    'delivered_kwh', p_booking.delivered_kwh,
    'total_paise', p_booking.booking_fee_paise + p_booking.charge_amount_paise
  );
$$;

-- Same as 20261103000100_checkin.sql, plus the bill: staff see what was paid
-- for (no customer data).
-- Same as 20261103000100_checkin.sql plus the prepaid bill, so the check-in
-- screens can show "Paid, start charging".
create or replace function private.checkin_booking_json(p_b public.bookings, p_reveal boolean)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_b.id,
    'reference', p_b.reference,
    'station_id', p_b.station_id,
    'station_name', s.name,
    'station_timezone', s.timezone,
    'charging_point_id', p_b.charging_point_id,
    'charging_point_code', cp.code,
    'start_at', lower(p_b.period),
    'end_at', upper(p_b.period),
    'status', p_b.status,
    'payment_status', p_b.payment_status,
    'payment_settled', p_b.payment_status in ('paid', 'not_required'),
    'booking_fee_paise', p_b.booking_fee_paise,
    'currency', p_b.currency,
    'verification_status', p_b.verification_status,
    'checkin_method', p_b.checkin_method,
    'checked_in_at', p_b.checked_in_at,
    'charging_started_at', p_b.charging_started_at,
    'completed_at', p_b.completed_at,
    'checkin_opens_at', w.opens_at,
    'checkin_closes_at', w.closes_at,
    'compatibility', jsonb_build_object(
      'current_type', cp.current_type,
      'max_power_kw', cp.max_power_kw,
      'connectors', coalesce((select jsonb_agg(c.connector_type order by c.connector_number)
                                from public.charging_connectors c where c.charging_point_id = cp.id), '[]'::jsonb)),
    'vehicle_hint', private.mask_vehicle(p_b.vehicle_label),
    'customer_revealed', p_reveal,
    'customer_display_name', case when p_reveal then coalesce(nullif(trim(p.full_name), ''), p_b.customer_display_name) end,
    'customer_phone', case when p_reveal then p.phone end,
    'vehicle_label', case when p_reveal then p_b.vehicle_label end,
    'charge_kwh', p_b.charge_kwh,
    'charge_amount_paise', p_b.charge_amount_paise,
    'delivered_kwh', p_b.delivered_kwh,
    'charge_paid', p_b.charge_amount_paise > 0 and p_b.payment_status in ('paid', 'refund_pending', 'refunded')
  )
  from public.stations s
  join public.charging_points cp on cp.id = p_b.charging_point_id
  left join public.profiles p on p.id = p_b.customer_id
  left join lateral private.checkin_window(p_b) w on true
  where s.id = p_b.station_id;
$$;

create or replace function private.staff_booking_json(p_b public.bookings)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.checkin_booking_json(p_b, private.can_reveal_customer(p_b)) || jsonb_build_object(
    'hold_expires_at', p_b.hold_expires_at,
    'created_at', p_b.created_at,
    'confirmed_at', p_b.confirmed_at,
    'cancelled_at', p_b.cancelled_at,
    'cancellation_actor', p_b.cancellation_actor,
    'cancellation_reason', p_b.cancellation_reason,
    'refund_eligible', p_b.refund_eligible,
    'no_show_at', p_b.no_show_at,
    'booking_kind', p_b.booking_kind,
    'charge_plan', p_b.charge_plan,
    'charge_kwh', p_b.charge_kwh,
    'charge_price_per_kwh_paise', p_b.charge_price_per_kwh_paise,
    'charge_amount_paise', p_b.charge_amount_paise,
    'delivered_kwh', p_b.delivered_kwh,
    'charge_paid', p_b.charge_amount_paise > 0 and p_b.payment_status in ('paid', 'refund_pending', 'refunded')
  );
$$;

-------------------------------------------------------------------------------
-- Payment order: the whole bill, with the Route transfer
-------------------------------------------------------------------------------

create or replace function public.prepare_payment_order(p_booking_id uuid, p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_existing public.payment_orders;
  v_account text;
begin
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found or v_b.customer_id <> p_customer_id then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if v_b.status <> 'payment_pending' or v_b.payment_status not in ('pending', 'failed') then
    perform private.raise_error(409, 'booking_not_payable', format('Booking is %s / %s', v_b.status, v_b.payment_status));
  end if;
  if v_b.hold_expires_at <= now() then
    perform private.raise_error(409, 'hold_expired', 'The slot hold has expired. Please book again.');
  end if;
  -- Reuse an open order so retries don't create duplicate gateway orders.
  select * into v_existing from public.payment_orders
   where booking_id = p_booking_id and status = 'created' order by created_at desc limit 1;
  if v_b.charge_amount_paise > 0 then
    select bz.razorpay_account_id into v_account
      from public.stations s join public.businesses bz on bz.id = s.business_id
     where s.id = v_b.station_id;
  end if;
  return jsonb_build_object(
    'booking_id', v_b.id,
    'amount_paise', private.booking_total_paise(v_b),
    'booking_fee_paise', v_b.booking_fee_paise,
    'charge_amount_paise', v_b.charge_amount_paise,
    'currency', v_b.currency,
    'receipt', v_b.reference,
    'hold_expires_at', v_b.hold_expires_at,
    'existing_gateway_order_id', v_existing.gateway_order_id,
    -- Route: send the charging part to the business, held until charging is done.
    'transfer', case when v_account is not null then jsonb_build_object(
      'account', v_account, 'amount_paise', v_b.charge_amount_paise) end
  );
end;
$$;

create or replace function public.record_payment_order(
  p_booking_id uuid,
  p_gateway_order_id text,
  p_amount_paise bigint,
  p_currency text,
  p_receipt text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
  v_id uuid;
begin
  select * into v_b from public.bookings where id = p_booking_id;
  if not found then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if p_amount_paise <> private.booking_total_paise(v_b) or p_currency <> v_b.currency then
    perform private.raise_error(422, 'amount_mismatch', 'Order amount must equal the booking total');
  end if;
  insert into public.payment_orders (booking_id, gateway_order_id, amount_paise, currency, receipt)
  values (p_booking_id, p_gateway_order_id, p_amount_paise, p_currency, p_receipt)
  on conflict (gateway_order_id) do update set updated_at = now()
  returning id into v_id;
  if v_b.payment_status = 'failed' then
    perform private.set_booking_context('customer', 'Payment retried');
    update public.bookings set payment_status = 'pending' where id = p_booking_id and status = 'payment_pending';
  end if;
  return v_id;
end;
$$;

-------------------------------------------------------------------------------
-- Refund requests carry their charging part
-------------------------------------------------------------------------------

drop function if exists private.create_refund_for_payment(uuid, bigint, text, boolean, text);

create or replace function private.create_refund_for_payment(
  p_payment_id uuid,
  p_amount bigint,
  p_reason text,
  p_automatic boolean,
  p_idempotency_key text,
  p_charge_paise bigint default 0
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_p public.payments;
  v_refunded bigint;
  v_id uuid;
begin
  select * into v_p from public.payments where id = p_payment_id for update;
  if not found or v_p.status <> 'captured' then
    perform private.raise_error(409, 'payment_not_refundable', 'Only captured payments can be refunded');
  end if;
  select id into v_id from public.refunds where idempotency_key = p_idempotency_key;
  if found then
    if not exists (select 1 from public.refunds where id = v_id and payment_id = p_payment_id and amount_paise = p_amount) then
      perform private.raise_error(409, 'idempotency_key_reused', 'This idempotency key was used for a different refund');
    end if;
    return v_id;
  end if;
  select coalesce(sum(amount_paise), 0) into v_refunded from public.refunds
   where payment_id = p_payment_id and status <> 'failed';
  if p_amount <= 0 or v_refunded + p_amount > v_p.amount_paise then
    perform private.raise_error(422, 'refund_exceeds_payment',
      format('Refundable balance is %s paise', v_p.amount_paise - v_refunded));
  end if;
  insert into public.refunds (payment_id, booking_id, amount_paise, reason, is_automatic, requested_by, idempotency_key,
                              charge_paise)
  values (p_payment_id, v_p.booking_id, p_amount, p_reason, p_automatic, (select auth.uid()), p_idempotency_key,
          least(greatest(coalesce(p_charge_paise, 0), 0), p_amount))
  returning id into v_id;
  perform private.set_booking_context(case when p_automatic then 'system' else 'platform' end::public.actor_kind, p_reason);
  update public.bookings set payment_status = 'refund_pending'
   where id = v_p.booking_id and payment_status = 'paid';
  return v_id;
end;
$$;

-- Same as 20261021000600, fee-only (the policy refund is the booking fee).
create or replace function private.create_refund_request(
  p_booking_id uuid,
  p_amount bigint,
  p_reason text,
  p_automatic boolean
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_payment uuid;
begin
  if coalesce(p_amount, 0) <= 0 then
    return null;
  end if;
  select p.id into v_payment from public.payments p
   where p.booking_id = p_booking_id and p.status = 'captured'
   order by p.captured_at limit 1;
  if v_payment is null then
    return null;
  end if;
  return private.create_refund_for_payment(v_payment, p_amount, p_reason, p_automatic,
    'policy:' || p_booking_id::text, 0);
end;
$$;

-------------------------------------------------------------------------------
-- Recording a payment: split fee / charging, open the settlement
-------------------------------------------------------------------------------

create or replace function public.record_gateway_payment(
  p_gateway_order_id text,
  p_gateway_payment_id text,
  p_amount_paise bigint,
  p_currency text,
  p_status public.payment_status,
  p_method text default null,
  p_fee_paise bigint default null,
  p_fee_tax_paise bigint default null,
  p_error_code text default null,
  p_error_description text default null,
  p_event_at timestamptz default now()
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.payment_orders;
  v_payment public.payments;
  v_b public.bookings;
  v_result text;
  v_other_paid boolean;
  v_charge bigint;
begin
  select * into v_order from public.payment_orders where gateway_order_id = p_gateway_order_id for update;
  if not found then
    perform private.raise_error(404, 'payment_order_not_found');
  end if;
  -- Lock order: payment_orders -> payments -> bookings, everywhere.
  select * into v_payment from public.payments where gateway_payment_id = p_gateway_payment_id for update;

  if found then
    if v_payment.payment_order_id <> v_order.id then
      perform private.raise_error(409, 'payment_order_mismatch');
    end if;
    -- Late fee details (Razorpay sends fee/tax on capture webhooks).
    if p_status = 'captured' and v_payment.status = 'captured' and v_payment.fee_paise is null and p_fee_paise is not null then
      update public.payments set fee_paise = p_fee_paise, fee_tax_paise = p_fee_tax_paise where id = v_payment.id
      returning * into v_payment;
      perform private.post_ledger('gateway_fee', -(p_fee_paise - coalesce(p_fee_tax_paise, 0)), v_payment.captured_at,
        'payment:' || v_payment.id || ':fee', v_payment.booking_id, v_payment.id);
      if coalesce(p_fee_tax_paise, 0) > 0 then
        perform private.post_ledger('gateway_fee_tax', -p_fee_tax_paise, v_payment.captured_at,
          'payment:' || v_payment.id || ':fee_tax', v_payment.booking_id, v_payment.id);
      end if;
    end if;
    if v_payment.status = 'captured' or v_payment.status = p_status then
      -- Duplicate, or a stale failure arriving after success: nothing to change.
      return jsonb_build_object('result', 'duplicate', 'payment_id', v_payment.id);
    end if;
    update public.payments
       set status = p_status, amount_paise = p_amount_paise, method = coalesce(p_method, method),
           fee_paise = coalesce(p_fee_paise, fee_paise), fee_tax_paise = coalesce(p_fee_tax_paise, fee_tax_paise),
           error_code = p_error_code, error_description = p_error_description,
           captured_at = case when p_status = 'captured' then p_event_at end,
           failed_at = case when p_status = 'failed' then p_event_at end
     where id = v_payment.id
    returning * into v_payment;
  else
    insert into public.payments (payment_order_id, booking_id, gateway_payment_id, amount_paise, currency, status, method,
                                 fee_paise, fee_tax_paise, error_code, error_description, captured_at, failed_at)
    values (v_order.id, v_order.booking_id, p_gateway_payment_id, p_amount_paise, p_currency, p_status, p_method,
            p_fee_paise, p_fee_tax_paise, p_error_code, p_error_description,
            case when p_status = 'captured' then p_event_at end,
            case when p_status = 'failed' then p_event_at end)
    returning * into v_payment;
  end if;

  select * into v_b from public.bookings where id = v_order.booking_id for update;

  if p_status = 'failed' then
    if v_order.status = 'created' then
      update public.payment_orders set status = 'failed' where id = v_order.id;
    end if;
    if v_b.status = 'payment_pending' and v_b.payment_status = 'pending' then
      perform private.set_booking_context('system', 'Payment failed: ' || coalesce(p_error_code, 'unknown'));
      update public.bookings set payment_status = 'failed' where id = v_b.id;
    end if;
    return jsonb_build_object('result', 'failed_recorded', 'payment_id', v_payment.id);
  end if;

  if p_status = 'authorized' then
    -- Not money yet (auto-capture is expected). Wait for capture.
    return jsonb_build_object('result', 'authorized_recorded', 'payment_id', v_payment.id);
  end if;

  -- Captured: money was received, so it is always recorded as collected:
  -- the booking fee as income, anything above it as charging money.
  v_charge := private.charge_part(v_b, v_payment.amount_paise);
  if v_payment.amount_paise - v_charge > 0 then
    perform private.post_ledger('booking_fee_collected', v_payment.amount_paise - v_charge, v_payment.captured_at,
      'payment:' || v_payment.id || ':collected', v_b.id, v_payment.id);
  end if;
  if v_charge > 0 then
    perform private.post_ledger('charging_collected', v_charge, v_payment.captured_at,
      'payment:' || v_payment.id || ':charging', v_b.id, v_payment.id);
  end if;
  if v_payment.fee_paise is not null then
    perform private.post_ledger('gateway_fee', -(v_payment.fee_paise - coalesce(v_payment.fee_tax_paise, 0)), v_payment.captured_at,
      'payment:' || v_payment.id || ':fee', v_b.id, v_payment.id);
    if coalesce(v_payment.fee_tax_paise, 0) > 0 then
      perform private.post_ledger('gateway_fee_tax', -v_payment.fee_tax_paise, v_payment.captured_at,
        'payment:' || v_payment.id || ':fee_tax', v_b.id, v_payment.id);
    end if;
  end if;

  if p_amount_paise <> v_order.amount_paise or p_currency <> v_order.currency then
    update public.payment_orders set status = 'amount_mismatch' where id = v_order.id;
    perform private.create_refund_for_payment(v_payment.id, v_payment.amount_paise,
      'Amount mismatch: paid amount differs from order', true, 'mismatch:' || v_payment.id, v_charge);
    perform private.write_audit('payment.amount_mismatch', 'payments', v_payment.id::text, null,
      jsonb_build_object('expected', v_order.amount_paise, 'received', p_amount_paise));
    perform private.notify_platform_staff('finance.read', 'system', 'payment.amount_mismatch', 'Payment amount mismatch',
      format('Payment for booking %s did not match its order and is being refunded.', v_b.reference),
      jsonb_build_object('booking_id', v_b.id), 'payment.amount_mismatch:' || v_payment.id);
    return jsonb_build_object('result', 'refund_initiated', 'reason', 'amount_mismatch', 'payment_id', v_payment.id);
  end if;

  update public.payment_orders set status = 'paid' where id = v_order.id;

  select exists (select 1 from public.payments p where p.booking_id = v_b.id and p.status = 'captured' and p.id <> v_payment.id)
    into v_other_paid;
  if v_other_paid then
    perform private.create_refund_for_payment(v_payment.id, v_payment.amount_paise,
      'Duplicate payment for an already paid booking', true, 'duplicate:' || v_payment.id, v_charge);
    return jsonb_build_object('result', 'refund_initiated', 'reason', 'duplicate_payment', 'payment_id', v_payment.id);
  end if;

  if v_b.status = 'payment_pending' then
    v_result := 'confirmed';
  elsif v_b.status = 'expired' then
    v_result := 'revived';
  else
    v_result := 'slot_lost';
  end if;

  if v_result in ('confirmed', 'revived') then
    begin
      perform private.set_booking_context('system', case when v_result = 'revived' then 'Late payment confirmed; slot still free' else 'Payment verified' end);
      update public.bookings
         set status = 'confirmed', payment_status = 'paid', confirmed_at = now(), hold_expires_at = null, expired_at = null
       where id = v_b.id;
    exception when exclusion_violation then
      v_result := 'slot_lost';
    end;
  end if;

  if v_result = 'slot_lost' then
    perform private.set_booking_context('system', 'Payment received after the slot was released');
    update public.bookings set payment_status = 'paid' where id = v_b.id;
    -- A prepaid charge is always refunded in full: the charger was never used.
    if v_charge > 0 then
      perform private.create_refund_for_payment(v_payment.id, v_payment.amount_paise,
        'Payment received after the charger was released', true, 'slot_lost:' || v_payment.id, v_charge);
      perform private.notify(v_b.customer_id, 'booking', 'booking.slot_lost', 'Charger no longer available',
        format('Your payment for %s arrived after the charger was released. A full refund has been initiated.', v_b.reference),
        jsonb_build_object('booking_id', v_b.id), 'booking.slot_lost:' || v_b.id);
      return jsonb_build_object('result', 'refund_initiated', 'reason', 'slot_lost', 'payment_id', v_payment.id);
    end if;
    if (private.setting('refund_policy') ->> 'late_payment_slot_lost_refundable')::boolean then
      perform private.create_refund_for_payment(v_payment.id, v_payment.amount_paise,
        'Payment received after the slot was released', true, 'slot_lost:' || v_payment.id, 0);
      perform private.notify(v_b.customer_id, 'booking', 'booking.slot_lost', 'Slot no longer available',
        format('Your payment for %s arrived after the slot was released. A refund has been initiated.', v_b.reference),
        jsonb_build_object('booking_id', v_b.id), 'booking.slot_lost:' || v_b.id);
      return jsonb_build_object('result', 'refund_initiated', 'reason', 'slot_lost', 'payment_id', v_payment.id);
    end if;
    return jsonb_build_object('result', 'slot_lost', 'payment_id', v_payment.id);
  end if;

  -- Prepaid charge: what the business is owed, held until charging is done.
  if v_charge > 0 then
    insert into public.charge_settlements (booking_id, business_id, payment_id, mode, linked_account_id, amount_paise)
    select v_b.id, s.business_id, v_payment.id,
           case when bz.razorpay_account_id is not null then 'route' else 'manual' end,
           bz.razorpay_account_id, v_charge
      from public.stations s join public.businesses bz on bz.id = s.business_id
     where s.id = v_b.station_id
    on conflict (booking_id) do nothing;
    -- Route is fixed when the order is made: a linked account added later
    -- doesn't apply to an order created without the transfer.
    update public.charge_settlements cs set mode = 'manual', linked_account_id = null
     where cs.booking_id = v_b.id and cs.mode = 'route'
       and not exists (select 1 from public.payment_orders o where o.id = v_order.id and o.has_transfer);
  end if;

  perform private.on_booking_confirmed(v_b.id);
  return jsonb_build_object('result', v_result, 'payment_id', v_payment.id, 'booking_id', v_b.id);
end;
$$;

-- Whether the Razorpay order was created with a Route transfer.
alter table public.payment_orders add column if not exists has_transfer boolean not null default false;

drop function if exists public.record_payment_order_transfer(text);
create or replace function public.record_payment_order_transfer(p_gateway_order_id text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.payment_orders set has_transfer = true where gateway_order_id = p_gateway_order_id;
$$;

-------------------------------------------------------------------------------
-- Refund results: split the ledger, keep the booking status right
-------------------------------------------------------------------------------

create or replace function public.record_refund_result(
  p_refund_id uuid,
  p_gateway_refund_id text,
  p_gateway_payment_id text,
  p_amount_paise bigint,
  p_status public.refund_status,
  p_failure_reason text default null,
  p_event_at timestamptz default now()
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r public.refunds;
  v_p public.payments;
  v_b public.bookings;
  v_total_refunded bigint;
  v_open int;
begin
  if p_refund_id is not null then
    select * into v_r from public.refunds where id = p_refund_id for update;
  elsif p_gateway_refund_id is not null then
    select * into v_r from public.refunds where gateway_refund_id = p_gateway_refund_id for update;
  end if;

  if v_r.id is null then
    select * into v_p from public.payments where gateway_payment_id = p_gateway_payment_id;
    if not found then
      perform private.raise_error(404, 'payment_not_found');
    end if;
    insert into public.refunds (payment_id, booking_id, amount_paise, reason, is_automatic, idempotency_key,
                                gateway_refund_id, status)
    values (v_p.id, v_p.booking_id, p_amount_paise, 'Refund created in the payment gateway dashboard', false,
            'gateway:' || p_gateway_refund_id, p_gateway_refund_id, 'processing')
    on conflict (idempotency_key) do update set updated_at = now()
    returning * into v_r;
  end if;

  if v_r.status = 'processed' then
    return jsonb_build_object('result', 'duplicate', 'refund_id', v_r.id);
  end if;
  if v_r.status = 'failed' and p_status <> 'processed' then
    return jsonb_build_object('result', 'duplicate', 'refund_id', v_r.id);
  end if;

  update public.refunds
     set status = p_status,
         gateway_refund_id = coalesce(gateway_refund_id, p_gateway_refund_id),
         failure_reason = case when p_status = 'failed' then left(p_failure_reason, 500) end,
         processed_at = case when p_status = 'processed' then p_event_at end
   where id = v_r.id
  returning * into v_r;

  if p_status = 'processed' then
    if v_r.amount_paise - v_r.charge_paise > 0 then
      perform private.post_ledger('booking_fee_refunded', -(v_r.amount_paise - v_r.charge_paise), p_event_at,
        'refund:' || v_r.id, v_r.booking_id, v_r.payment_id, v_r.id);
    end if;
    if v_r.charge_paise > 0 then
      perform private.post_ledger('charging_refunded', -v_r.charge_paise, p_event_at,
        'refund:' || v_r.id || ':charging', v_r.booking_id, v_r.payment_id, v_r.id);
    end if;
    select * into v_b from public.bookings where id = v_r.booking_id for update;
    select coalesce(sum(amount_paise), 0) into v_total_refunded from public.refunds
     where booking_id = v_r.booking_id and status = 'processed';
    select count(*) into v_open from public.refunds
     where booking_id = v_r.booking_id and status in ('requested', 'processing');
    perform private.set_booking_context('system', 'Refund processed');
    update public.bookings
       set payment_status = case when v_total_refunded >= private.booking_total_paise(v_b) then 'refunded'::public.booking_payment_status
                                 when v_open = 0 then 'paid'::public.booking_payment_status
                                 else payment_status end
     where id = v_r.booking_id and payment_status = 'refund_pending';
    perform private.notify(v_b.customer_id, 'booking',
      'refund.processed', 'Refund processed',
      format('Your refund of INR %s has been processed.', to_char(v_r.amount_paise / 100.0, 'FM999990.00')),
      jsonb_build_object('booking_id', v_r.booking_id), 'refund.processed:' || v_r.id);
  elsif p_status = 'failed' then
    perform private.notify_platform_staff('finance.refunds.issue', 'system', 'refund.failed', 'Refund failed',
      coalesce(p_failure_reason, 'The gateway rejected a refund.'), jsonb_build_object('refund_id', v_r.id),
      'refund.failed:' || v_r.id);
  end if;
  return jsonb_build_object('result', p_status, 'refund_id', v_r.id);
end;
$$;

-------------------------------------------------------------------------------
-- When a prepaid booking ends: refund what wasn't used, settle the rest
-------------------------------------------------------------------------------

create or replace function private.on_prepaid_booking_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.charge_settlements;
  v_unused bigint;
begin
  if new.charge_amount_paise = 0 or new.status is not distinct from old.status then
    return null;
  end if;
  select * into v_s from public.charge_settlements where booking_id = new.id for update;
  if not found or v_s.status <> 'on_hold' then
    return null;
  end if;

  if new.status = 'completed' then
    -- Battery full early: the units not delivered go back to the customer.
    v_unused := case
      when new.delivered_kwh is null or new.charge_kwh is null or new.delivered_kwh >= new.charge_kwh then 0
      else least(v_s.amount_paise, round((new.charge_kwh - new.delivered_kwh) * new.charge_price_per_kwh_paise))::bigint
    end;
    if v_unused > 0 then
      perform private.create_refund_for_payment(v_s.payment_id, v_unused,
        format('Unused charge: %s of %s kWh delivered', new.delivered_kwh, new.charge_kwh), true,
        'charge_unused:' || new.id, v_unused);
    end if;
    update public.charge_settlements
       set status = case when v_unused >= v_s.amount_paise then 'reversed' else 'ready' end,
           payout_paise = v_s.amount_paise - v_unused,
           settled_at = case when v_unused >= v_s.amount_paise then now() end
     where booking_id = new.id;
  elsif new.status in ('cancelled', 'no_show', 'expired') then
    -- Charger never used: the whole charge goes back.
    perform private.create_refund_for_payment(v_s.payment_id, v_s.amount_paise,
      case new.status when 'no_show' then 'Charging not started: customer did not arrive'
                      else 'Charging not started: ' || coalesce(new.cancellation_reason, 'booking cancelled') end,
      true, 'charge_cancel:' || new.id, v_s.amount_paise);
    update public.charge_settlements set status = 'reversed', payout_paise = 0, settled_at = now()
     where booking_id = new.id;
  end if;
  return null;
end;
$$;

drop trigger if exists bookings_prepaid_status on public.bookings;
create trigger bookings_prepaid_status after update of status on public.bookings
  for each row execute function private.on_prepaid_booking_status();

-------------------------------------------------------------------------------
-- Station: "Can't start" and "Completed" with the units delivered
-------------------------------------------------------------------------------

-- The station can't charge this car (charger fault, wrong connector, power
-- cut...). Cancels the booking and refunds everything, booking fee too.
create or replace function public.report_cannot_charge(p_booking_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
begin
  if (select auth.uid()) is null then
    perform private.raise_error(401, 'not_authenticated');
  end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then
    perform private.raise_error(422, 'reason_required', 'Say why charging cannot start');
  end if;
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found or not private.has_station_permission(v_b.station_id, 'bookings.checkin') then
    perform private.raise_error(404, 'booking_not_found');
  end if;
  if v_b.status = 'cancelled' then
    return private.staff_booking_json(v_b);
  end if;
  if v_b.status not in ('confirmed', 'arrived') then
    perform private.raise_error(409, 'not_cancellable',
      case when v_b.status = 'in_progress' then 'Charging has started: complete it with the units delivered'
           else format('A %s booking cannot be cancelled', v_b.status) end);
  end if;
  perform set_config('app.booking_override', 'on', true);
  v_b := private.cancel_booking_internal(p_booking_id, 'business', 'Station could not charge: ' || trim(p_reason), true);
  perform set_config('app.booking_override', '', true);
  perform private.write_audit('booking.cannot_charge', 'bookings', v_b.id::text, null,
    jsonb_build_object('reason', trim(p_reason)), trim(p_reason));
  return private.staff_booking_json(v_b);
end;
$$;

-- Completes charging with the units the charger shows. Fewer units than
-- paid for = the difference is refunded to the customer automatically.
create or replace function public.complete_charging_with_units(
  p_booking_id uuid,
  p_delivered_kwh numeric,
  p_idempotency_key text,
  p_device_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.bookings;
begin
  if p_delivered_kwh is null or p_delivered_kwh < 0 or p_delivered_kwh > 1000 then
    perform private.raise_error(422, 'invalid_units', 'Enter the units the charger shows');
  end if;
  select * into v_b from public.bookings where id = p_booking_id for update;
  if found and v_b.status = 'in_progress' and private.has_station_permission(v_b.station_id, 'bookings.checkin') then
    update public.bookings
       set delivered_kwh = round(case when v_b.charge_kwh is not null then least(p_delivered_kwh, v_b.charge_kwh)
                                      else p_delivered_kwh end, 2)
     where id = p_booking_id;
  end if;
  return private.charging_step(p_booking_id, 'completed', p_idempotency_key, p_device_id);
end;
$$;

-------------------------------------------------------------------------------
-- Jobs: prepaid charges never stay stuck
-------------------------------------------------------------------------------

-- Same as 20261103000100_checkin.sql, plus:
--  * a prepaid charge still charging 60 min after its end is completed (the
--    station forgot to tap Completed; full units assumed) and admins alerted;
--  * a prepaid charge never started by its end time is cancelled and
--    refunded in full (no-show if the customer never checked in).
create or replace function public.run_booking_jobs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_expired int;
  v_orders int;
  v_no_show int;
  v_reminders int := 0;
  v_auto_done int := 0;
  v_unstarted int := 0;
  r record;
begin
  perform private.set_booking_context('system', 'Payment hold expired');
  with x as (
    update public.bookings set status = 'expired', payment_status = 'abandoned', expired_at = now()
     where status = 'payment_pending' and hold_expires_at <= now()
    returning id
  ) select count(*) into v_expired from x;

  with x as (
    update public.payment_orders o set status = 'expired'
      from public.bookings b
     where b.id = o.booking_id and o.status = 'created' and b.status in ('expired', 'cancelled')
    returning o.id
  ) select count(*) into v_orders from x;

  perform private.set_booking_context('system', 'Automatic no-show: not checked in within the arrival window');
  with x as (
    update public.bookings b set status = 'no_show', no_show_at = now()
      from public.station_booking_policies p
     where p.station_id = b.station_id and p.auto_no_show_enabled
       and b.status = 'confirmed'
       and now() > (select w.closes_at from private.checkin_window(b) w)
    returning b.id
  ) select count(*) into v_no_show from x;

  -- Prepaid, never checked in by the end time: no-show (charge refunded).
  perform private.set_booking_context('system', 'Prepaid charge not started by its end time');
  with x as (
    update public.bookings b set status = 'no_show', no_show_at = now()
     where b.status = 'confirmed' and b.charge_amount_paise > 0 and upper(b.period) < now()
    returning b.id
  ) select v_no_show + count(*) into v_no_show from x;

  -- Prepaid, checked in but never started by the end time: the station didn't
  -- charge, so everything is refunded.
  for r in
    select b.id from public.bookings b
     where b.status = 'arrived' and b.charge_amount_paise > 0 and upper(b.period) < now()
     for update skip locked
  loop
    perform set_config('app.booking_override', 'on', true);
    perform private.cancel_booking_internal(r.id, 'system', 'Charging was not started by the end time', true);
    perform set_config('app.booking_override', '', true);
    v_unstarted := v_unstarted + 1;
  end loop;

  -- Prepaid, still charging an hour after the end: complete (full units).
  for r in
    select b.id, b.reference, b.station_id from public.bookings b
     where b.status = 'in_progress' and b.charge_amount_paise > 0 and upper(b.period) + interval '60 minutes' < now()
     for update skip locked
  loop
    perform private.set_booking_context('system', 'Auto-completed: station did not mark charging complete');
    update public.bookings set status = 'completed', completed_at = now() where id = r.id;
    perform private.notify_platform_staff('bookings.read_all', 'system', 'booking.auto_completed', 'Charge auto-completed',
      format('Booking %s was still charging an hour after its end and was completed automatically. Check with the station.', r.reference),
      jsonb_build_object('booking_id', r.id, 'station_id', r.station_id), 'booking.auto_completed:' || r.id);
    v_auto_done := v_auto_done + 1;
  end loop;

  for r in
    select b.id, b.reference, b.station_id, s.business_id, s.timezone, b.period
      from public.bookings b join public.stations s on s.id = b.station_id
     where b.status = 'confirmed' and lower(b.period) between now() and now() + interval '30 minutes'
  loop
    perform private.notify_business(r.business_id, r.station_id, 'bookings.view', 'booking', 'booking.upcoming_arrival',
      'Upcoming arrival', format('Booking %s is due at %s.', r.reference,
        to_char(lower(r.period) at time zone r.timezone, 'HH24:MI')),
      jsonb_build_object('booking_id', r.id, 'station_id', r.station_id), 'booking.upcoming:' || r.id);
    v_reminders := v_reminders + 1;
  end loop;

  return jsonb_build_object('expired_holds', v_expired, 'expired_orders', v_orders, 'no_shows', v_no_show,
                            'arrival_reminders', v_reminders, 'prepaid_auto_completed', v_auto_done,
                            'prepaid_not_started', v_unstarted, 'ran_at', now());
end;
$$;

-------------------------------------------------------------------------------
-- Worker (service role): reversals before refunds, then payouts
-------------------------------------------------------------------------------

drop function if exists public.claim_refunds(int);
create or replace function public.claim_refunds(p_limit int default 20)
returns table (refund_id uuid, gateway_payment_id text, amount_paise bigint, idempotency_key text, reason text,
               reverse_paise bigint, gateway_reversal_id text)
language sql
security definer
set search_path = ''
as $$
  with claimed as (
    update public.refunds r
       set status = 'processing', attempts = r.attempts + 1, claimed_at = now()
     where r.id in (
       select q.id from public.refunds q
        where (q.status = 'requested' or (q.status = 'processing' and q.gateway_refund_id is null
                                          and q.claimed_at < now() - interval '10 minutes'))
          and q.attempts < 8
        order by q.created_at
        limit least(greatest(p_limit, 1), 100)
        for update skip locked)
    returning r.id, r.payment_id, r.booking_id, r.amount_paise, r.idempotency_key, r.reason, r.charge_paise,
              r.gateway_reversal_id
  )
  select c.id, p.gateway_payment_id, c.amount_paise, c.idempotency_key, c.reason,
         -- Route: the charging part comes back from the business's transfer first.
         case when s.mode = 'route' then c.charge_paise else 0 end,
         c.gateway_reversal_id
    from claimed c
    join public.payments p on p.id = c.payment_id
    left join public.charge_settlements s on s.booking_id = c.booking_id and s.payment_id = c.payment_id;
$$;

create or replace function public.record_refund_reversal(p_refund_id uuid, p_gateway_reversal_id text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.refunds set gateway_reversal_id = coalesce(gateway_reversal_id, p_gateway_reversal_id)
   where id = p_refund_id;
$$;

-- Lets a refund waiting on a transfer that Razorpay hasn't created yet be
-- offered again without using up its attempts.
create or replace function public.release_refund_claim(p_refund_id uuid, p_note text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.refunds
     set status = 'requested', attempts = greatest(attempts - 1, 0), failure_reason = left(p_note, 500)
   where id = p_refund_id and status = 'processing' and gateway_refund_id is null;
$$;

-- Route payouts ready to release: charging done and every refund for the
-- booking settled (so reversals happen while the money is still on hold).
create or replace function public.claim_settlements(p_limit int default 20)
returns table (booking_id uuid, gateway_payment_id text, transfer_id text, linked_account_id text, payout_paise bigint)
language sql
security definer
set search_path = ''
as $$
  with claimed as (
    update public.charge_settlements s
       set attempts = s.attempts + 1, claimed_at = now()
     where s.booking_id in (
       select q.booking_id from public.charge_settlements q
        where q.status = 'ready' and q.mode = 'route'
          and (q.claimed_at is null or q.claimed_at < now() - interval '5 minutes')
          and not exists (select 1 from public.refunds r where r.booking_id = q.booking_id
                           and r.status in ('requested', 'processing'))
        order by q.created_at
        limit least(greatest(p_limit, 1), 100)
        for update skip locked)
    returning s.booking_id, s.payment_id, s.transfer_id, s.linked_account_id, s.payout_paise
  )
  select c.booking_id, p.gateway_payment_id, c.transfer_id, c.linked_account_id, c.payout_paise
    from claimed c join public.payments p on p.id = c.payment_id;
$$;

-- Result of releasing a Route transfer. p_error set = try again later; after
-- 6 failed attempts the settlement is marked failed and admins are alerted.
create or replace function public.record_settlement_release(
  p_booking_id uuid,
  p_transfer_id text,
  p_error text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.charge_settlements;
  v_ref text;
begin
  select * into v_s from public.charge_settlements where booking_id = p_booking_id for update;
  if not found then
    perform private.raise_error(404, 'settlement_not_found');
  end if;
  if v_s.status in ('released', 'paid_manually', 'reversed') then
    return jsonb_build_object('result', 'duplicate', 'status', v_s.status);
  end if;
  if p_error is not null then
    update public.charge_settlements
       set transfer_id = coalesce(transfer_id, p_transfer_id),
           last_error = left(p_error, 500),
           status = case when attempts >= 6 then 'failed' else status end
     where booking_id = p_booking_id
    returning * into v_s;
    if v_s.status = 'failed' then
      select reference into v_ref from public.bookings where id = p_booking_id;
      perform private.notify_platform_staff('finance.refunds.issue', 'system', 'settlement.failed', 'Partner payout failed',
        format('Paying the station for booking %s failed: %s', v_ref, left(p_error, 200)),
        jsonb_build_object('booking_id', p_booking_id), 'settlement.failed:' || p_booking_id);
    end if;
    return jsonb_build_object('result', 'retry', 'status', v_s.status);
  end if;
  update public.charge_settlements
     set status = 'released', transfer_id = coalesce(p_transfer_id, transfer_id), last_error = null, settled_at = now()
   where booking_id = p_booking_id
  returning * into v_s;
  if coalesce(v_s.payout_paise, 0) > 0 then
    perform private.post_ledger('charging_paid_to_partner', -v_s.payout_paise, now(),
      'settlement:' || p_booking_id, p_booking_id, v_s.payment_id, null, null, 'Route transfer released');
  end if;
  return jsonb_build_object('result', 'released', 'payout_paise', v_s.payout_paise);
end;
$$;

-------------------------------------------------------------------------------
-- Admin: partner payout accounts and payouts
-------------------------------------------------------------------------------

create or replace function public.admin_list_payout_accounts()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('finance.read');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'business_id', bz.id, 'name', coalesce(bz.display_name, bz.legal_name), 'status', bz.status,
             'razorpay_account_id', bz.razorpay_account_id,
             'owed_paise', coalesce((select sum(s.payout_paise) from public.charge_settlements s
                                      where s.business_id = bz.id and s.status in ('ready', 'failed')), 0),
             'on_hold_paise', coalesce((select sum(s.amount_paise) from public.charge_settlements s
                                         where s.business_id = bz.id and s.status = 'on_hold'), 0))
           order by coalesce(bz.display_name, bz.legal_name))
      from public.businesses bz
     where bz.status in ('active', 'suspended')), '[]'::jsonb);
end;
$$;

create or replace function public.set_business_payout_account(p_business_id uuid, p_account_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old text;
  v_new text := nullif(trim(coalesce(p_account_id, '')), '');
begin
  perform private.require_platform_permission('finance.refunds.issue');
  if v_new is not null and v_new !~ '^acc_[A-Za-z0-9]{6,40}$' then
    perform private.raise_error(422, 'invalid_account_id', 'A Razorpay linked account id looks like acc_XXXXXXXXXXXXXX');
  end if;
  select razorpay_account_id into v_old from public.businesses where id = p_business_id for update;
  if not found then
    perform private.raise_error(404, 'business_not_found');
  end if;
  update public.businesses set razorpay_account_id = v_new where id = p_business_id;
  perform private.write_audit('business.payout_account', 'businesses', p_business_id::text,
    jsonb_build_object('razorpay_account_id', v_old), jsonb_build_object('razorpay_account_id', v_new));
  return jsonb_build_object('business_id', p_business_id, 'razorpay_account_id', v_new);
end;
$$;

create or replace function public.admin_list_settlements(p_status text default null, p_limit int default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('finance.read');
  return coalesce((
    select jsonb_agg(x.j order by x.created_at desc)
      from (
        select s.created_at, jsonb_build_object(
                 'booking_id', s.booking_id, 'reference', b.reference, 'station', st.name,
                 'business_id', s.business_id, 'business', coalesce(bz.display_name, bz.legal_name),
                 'mode', s.mode, 'status', s.status, 'amount_paise', s.amount_paise,
                 'payout_paise', s.payout_paise,
                 'refunded_paise', coalesce((select sum(r.charge_paise) from public.refunds r
                                              where r.booking_id = s.booking_id and r.status <> 'failed'), 0),
                 'charge_kwh', b.charge_kwh, 'delivered_kwh', b.delivered_kwh, 'booking_status', b.status,
                 'transfer_id', s.transfer_id, 'paid_reference', s.paid_reference,
                 'last_error', s.last_error, 'attempts', s.attempts,
                 'created_at', s.created_at, 'settled_at', s.settled_at) as j
          from public.charge_settlements s
          join public.bookings b on b.id = s.booking_id
          join public.stations st on st.id = b.station_id
          join public.businesses bz on bz.id = s.business_id
         where p_status is null or s.status = p_status
         order by s.created_at desc
         limit least(greatest(coalesce(p_limit, 200), 1), 1000)
      ) x), '[]'::jsonb);
end;
$$;

-- No linked account: ChargeKaro paid the business by bank/UPI itself.
create or replace function public.mark_settlement_paid(p_booking_id uuid, p_reference text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.charge_settlements;
begin
  perform private.require_platform_permission('finance.refunds.issue');
  if char_length(trim(coalesce(p_reference, ''))) < 3 then
    perform private.raise_error(422, 'reference_required', 'Enter the bank or UPI reference');
  end if;
  select * into v_s from public.charge_settlements where booking_id = p_booking_id for update;
  if not found then
    perform private.raise_error(404, 'settlement_not_found');
  end if;
  if v_s.status = 'paid_manually' then
    return jsonb_build_object('result', 'duplicate');
  end if;
  if v_s.mode <> 'manual' or v_s.status not in ('ready', 'failed') then
    perform private.raise_error(409, 'not_payable', format('This payout is %s', v_s.status));
  end if;
  if exists (select 1 from public.refunds r where r.booking_id = p_booking_id and r.status in ('requested', 'processing')) then
    perform private.raise_error(409, 'refund_pending', 'Wait for the customer refund to finish first');
  end if;
  update public.charge_settlements
     set status = 'paid_manually', paid_reference = trim(p_reference), settled_at = now(), last_error = null
   where booking_id = p_booking_id
  returning * into v_s;
  if coalesce(v_s.payout_paise, 0) > 0 then
    perform private.post_ledger('charging_paid_to_partner', -v_s.payout_paise, now(),
      'settlement:' || p_booking_id, p_booking_id, v_s.payment_id, null, null, 'Paid manually: ' || trim(p_reference));
  end if;
  perform private.write_audit('settlement.paid_manually', 'charge_settlements', p_booking_id::text, null,
    jsonb_build_object('payout_paise', v_s.payout_paise, 'reference', trim(p_reference)));
  return jsonb_build_object('result', 'paid', 'payout_paise', v_s.payout_paise);
end;
$$;

-- A failed Route payout, after fixing the cause (e.g. linked account KYC).
create or replace function public.retry_settlement(p_booking_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_platform_permission('finance.refunds.issue');
  update public.charge_settlements set status = 'ready', attempts = 0, claimed_at = null, last_error = null
   where booking_id = p_booking_id and status = 'failed';
  if not found then
    perform private.raise_error(409, 'not_failed', 'Only a failed payout can be retried');
  end if;
  perform private.write_audit('settlement.retry', 'charge_settlements', p_booking_id::text);
  return jsonb_build_object('result', 'ready');
end;
$$;

-------------------------------------------------------------------------------
-- Grants
-------------------------------------------------------------------------------

revoke execute on function
  public.record_payment_order_transfer(text),
  public.claim_refunds(int),
  public.record_refund_reversal(uuid, text),
  public.release_refund_claim(uuid, text),
  public.claim_settlements(int),
  public.record_settlement_release(uuid, text, text)
from public, anon, authenticated;
grant execute on function
  public.record_payment_order_transfer(text),
  public.claim_refunds(int),
  public.record_refund_reversal(uuid, text),
  public.release_refund_claim(uuid, text),
  public.claim_settlements(int),
  public.record_settlement_release(uuid, text, text),
  public.prepare_payment_order(uuid, uuid),
  public.record_payment_order(uuid, text, bigint, text, text),
  public.record_gateway_payment(text, text, bigint, text, public.payment_status, text, bigint, bigint, text, text, timestamptz),
  public.record_refund_result(uuid, text, text, bigint, public.refund_status, text, timestamptz),
  public.run_booking_jobs()
to service_role;

revoke execute on function
  public.report_cannot_charge(uuid, text),
  public.complete_charging_with_units(uuid, numeric, text, text),
  public.admin_list_payout_accounts(),
  public.set_business_payout_account(uuid, text),
  public.admin_list_settlements(text, int),
  public.mark_settlement_paid(uuid, text),
  public.retry_settlement(uuid)
from public, anon;
grant execute on function
  public.report_cannot_charge(uuid, text),
  public.complete_charging_with_units(uuid, numeric, text, text),
  public.admin_list_payout_accounts(),
  public.set_business_payout_account(uuid, text),
  public.admin_list_settlements(text, int),
  public.mark_settlement_paid(uuid, text),
  public.retry_settlement(uuid)
to authenticated;

revoke execute on function
  private.booking_total_paise(public.bookings),
  private.charge_part(public.bookings, bigint),
  private.create_refund_for_payment(uuid, bigint, text, boolean, text, bigint),
  private.on_prepaid_booking_status()
from public, anon;

grant execute on all functions in schema private to authenticated, service_role;
