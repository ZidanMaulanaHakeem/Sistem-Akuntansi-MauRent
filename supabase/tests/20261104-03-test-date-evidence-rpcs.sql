-- Authenticated RPC regression test for migration 2500.
-- Run once as an authenticated staging Admin. Dates are chosen dynamically
-- inside the current open/unpublished month; no service-role key is used.
begin;

do $$
begin
  if not exists (
    select 1
    from public.maurent_staging_test_guard
    where singleton
      and environment = 'staging'
      and staging_project_ref ~ '^[a-z0-9]{20}$'
      and staging_project_ref <> 'mytahbgrhklhoyygijgg'
      and confirmation =
        'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT'
  ) then
    raise exception 'Staging guard is missing or invalid';
  end if;
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub', 'REPLACE_WITH_STAGING_ADMIN_UUID', true);
select set_config('request.jwt.claim.role', 'authenticated', true);

do $$
declare
  v_item_id uuid;
  v_rate numeric(14,2);
  v_deposit_order uuid;
  v_deposit_replay uuid;
  v_settlement_order uuid;
  v_payment_id uuid;
  v_payment_replay uuid;
  v_deposit_date date := current_date - 1;
  v_deposit_start date := current_date - 2;
  v_payment_date date := current_date - 3;
  v_payment_start date := current_date - 4;
  v_total numeric(14,2);
  v_deposit_source public.revenue_records%rowtype;
  v_payment_source public.rental_payments%rowtype;
begin
  if exists (
    select 1 from public.rental_orders
    where event_name in (
      'STAGING RPC TEST - ESTIMATED DEPOSIT',
      'STAGING RPC TEST - ESTIMATED SETTLEMENT'
    )
  ) then
    raise exception 'RPC fixture already exists; run this test only once per staging project';
  end if;
  if extract(day from current_date) < 5 then
    raise exception 'Run on or after day 5 of a month so all RPC fixture dates are historical in one period';
  end if;
  if not exists (
    select 1 from public.accounting_periods
    where v_payment_start between period_start and period_end
      and v_deposit_date between period_start and period_end
      and is_open and not is_published
  ) then
    raise exception 'Current month fixture dates must be in an open, unpublished period';
  end if;

  select id, rental_rate_per_day into v_item_id, v_rate
  from public.inventory_items
  where item_code = 'STG-PERIOD-TEST'
    and status <> 'out_of_service'
    and total_stock - rented_stock - maintenance_stock > 0
    and rental_rate_per_day > 0
  limit 1;
  if v_item_id is null or v_rate is null then
    raise exception 'Guard-created staging inventory fixture is missing or unavailable';
  end if;
  v_total := v_rate * 2;

  v_deposit_order := public.create_rental_order_with_date_evidence(
    jsonb_build_object(
      'customer_name','STAGING RPC TEST - DO NOT USE',
      'event_name','STAGING RPC TEST - ESTIMATED DEPOSIT',
      'start_date',v_deposit_start,
      'end_date',v_deposit_date,
      'deposit_amount',v_total,
      'deposit_received_at',v_deposit_start
    ),
    jsonb_build_array(jsonb_build_object('item_id',v_item_id,'qty',1)),
    gen_random_uuid(),
    true,
    'Staging RPC test: simulated Owner estimate; no external evidence'
  );
  v_deposit_replay := public.create_rental_order_with_date_evidence(
    jsonb_build_object(
      'customer_name','STAGING RPC TEST - DO NOT USE',
      'event_name','STAGING RPC TEST - ESTIMATED DEPOSIT',
      'start_date',v_deposit_start,
      'end_date',v_deposit_date,
      'deposit_amount',v_total,
      'deposit_received_at',v_deposit_start
    ),
    jsonb_build_array(jsonb_build_object('item_id',v_item_id,'qty',1)),
    (select idempotency_key from public.rental_orders where id = v_deposit_order),
    true,
    'Staging RPC test: simulated Owner estimate; no external evidence'
  );
  if v_deposit_order <> v_deposit_replay then
    raise exception 'Estimated deposit RPC replay created a second order';
  end if;

  select * into v_deposit_source
  from public.revenue_records
  where order_id = v_deposit_order
    and revenue_type = 'unearned_revenue'
  for update;
  if not found
     or v_deposit_source.transaction_date <> v_deposit_start
     or v_deposit_source.amount_recognized <> v_total
     or v_deposit_source.transaction_date_is_estimated is distinct from true
     or v_deposit_source.transaction_date_estimate_reason <>
        'Staging RPC test: simulated Owner estimate; no external evidence'
     or v_deposit_source.created_at::date <= v_deposit_source.transaction_date then
    raise exception 'Estimated deposit RPC did not preserve the explicit date, evidence, amount, and delayed input time';
  end if;

  v_settlement_order := public.create_rental_order(
    jsonb_build_object(
      'customer_name','STAGING RPC TEST - DO NOT USE',
      'event_name','STAGING RPC TEST - ESTIMATED SETTLEMENT',
      'start_date',v_payment_start,
      'end_date',v_payment_date,
      'deposit_amount',0
    ),
    jsonb_build_array(jsonb_build_object('item_id',v_item_id,'qty',1)),
    gen_random_uuid()
  );
  update public.rental_orders
  set order_status = 'completed'
  where id = v_settlement_order;

  v_payment_id := public.record_rental_payment_with_date_evidence(
    v_settlement_order,
    v_payment_date,
    v_total,
    'bank_transfer',
    'STAGING-RPC-ESTIMATED-SETTLEMENT',
    'Staging RPC test; delayed system entry',
    gen_random_uuid(),
    true,
    'Staging RPC test: simulated Owner estimate; no external evidence'
  );
  select * into v_payment_source
  from public.rental_payments
  where id = v_payment_id;
  if not found
     or v_payment_source.paid_at <> v_payment_date
     or v_payment_source.amount <> v_total
     or v_payment_source.paid_at_is_estimated is distinct from true
     or v_payment_source.paid_at_estimate_reason <>
        'Staging RPC test: simulated Owner estimate; no external evidence'
     or v_payment_source.created_at::date <= v_payment_source.paid_at then
    raise exception 'Estimated settlement RPC did not preserve the explicit date, evidence, amount, and delayed input time';
  end if;

  v_payment_replay := public.record_rental_payment_with_date_evidence(
    v_settlement_order,
    v_payment_date,
    v_total,
    'bank_transfer',
    'STAGING-RPC-ESTIMATED-SETTLEMENT',
    'Staging RPC test; delayed system entry',
    v_payment_source.idempotency_key,
    true,
    'Staging RPC test: simulated Owner estimate; no external evidence'
  );
  if v_payment_id <> v_payment_replay then
    raise exception 'Estimated settlement RPC replay created a second payment';
  end if;
  if (
    select count(*) from public.accounting_journal_entries
    where source_type = 'rental_payment' and source_id = v_payment_id
  ) <> 1 then
    raise exception 'Estimated settlement RPC must have exactly one payment journal';
  end if;

  raise notice 'Migration 2500 estimated-date RPC tests passed for deposit order % and settlement payment %',
    v_deposit_order, v_payment_id;
end $$;

commit;
