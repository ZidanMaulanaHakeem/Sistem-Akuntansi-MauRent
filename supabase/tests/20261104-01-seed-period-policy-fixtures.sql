-- Persistent, disposable accounting fixtures for an isolated staging project.
-- Requires migrations 2400, 2500, and a staging period open/unpublished on
-- 2026-08-29 through 2026-08-30. This script creates no inventory assets.
begin;

do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
  v_run uuid := gen_random_uuid();
  v_item_id uuid;
  v_order_id uuid;
  v_closed_recognition_order_id uuid;
  v_refund_order_id uuid;
  v_deposit_id uuid;
  v_income_id uuid;
  v_payment_id uuid;
  v_refund_deposit_id uuid;
  v_refund_id uuid;
  v_maintenance_id uuid;
  v_date date := date '2026-08-29';
  v_end_date date := date '2026-08-30';
  v_recorded_at timestamptz := now();
  v_suffix text := upper(substr(v_run::text, 1, 8));
begin
  select * into v_guard
  from public.maurent_staging_test_guard
  where singleton;
  if not found
     or v_guard.environment <> 'staging'
     or v_guard.staging_project_ref = 'REPLACE_WITH_STAGING_PROJECT_REF'
     or v_guard.staging_project_ref !~ '^[a-z0-9]{20}$'
     or v_guard.staging_project_ref = 'mytahbgrhklhoyygijgg'
     or v_guard.confirmation <>
        'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT' then
    raise exception 'Staging guard is missing or invalid; no fixture was created';
  end if;
  if current_date < v_end_date or v_recorded_at::date <= v_date then
    raise exception 'Fixture dates are not historical for this database date; edit dates only in staging';
  end if;
  if to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null
     or to_regprocedure('public.current_app_role()') is null
     or to_regprocedure('public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)') is null then
    raise exception 'Apply and verify migrations 2400 and 2500 before seeding fixtures';
  end if;
  if not exists (
    select 1 from public.accounting_periods
    where v_date between period_start and period_end
      and is_open and not is_published
  ) or not exists (
    select 1 from public.accounting_periods
    where v_end_date between period_start and period_end
      and is_open and not is_published
  ) then
    raise exception 'August 2026 must be open and unpublished to seed; never reopen a published period for this test';
  end if;
  if to_regclass('public.maurent_period_test_fixtures') is null then
    create table public.maurent_period_test_fixtures (
      fixture_key text primary key
        check (fixture_key in (
          'deposit','settlement','rental_income','refund','maintenance',
          'closed_recognition','legacy_income'
        )),
      run_id uuid not null,
      order_id uuid,
      source_id uuid not null,
      expected_date date not null,
      expected_amount numeric(14,2) not null,
      created_at timestamptz not null default now()
    );
    revoke all on public.maurent_period_test_fixtures from public, anon, authenticated;
  end if;
  if exists (select 1 from public.maurent_period_test_fixtures) then
    raise exception 'Fixture registry is already populated; use a fresh staging project for a new run';
  end if;

  select id into v_item_id
  from public.inventory_items
  where item_code = 'STG-PERIOD-TEST'
    and status <> 'out_of_service'
    and total_stock - rented_stock - maintenance_stock > 0
  limit 1;
  if v_item_id is null then
    raise exception 'Guard-created staging inventory fixture is missing or unavailable';
  end if;

  insert into public.rental_orders(
    id, order_number, customer_name, event_name, start_date, end_date,
    total_days, total_amount, deposit_amount, payment_status, order_status,
    idempotency_key, accounting_started_at, created_at
  ) values (
    gen_random_uuid(), 'STG-POL-' || v_suffix || '-MAIN',
    'STAGING FIXTURE - DO NOT USE', 'Period policy regression fixture',
    v_date, v_end_date, 2, 280000, 140000, 'dp_unearned', 'booked',
    gen_random_uuid(), v_recorded_at, v_recorded_at
  ) returning id into v_order_id;

  insert into public.revenue_records(
    order_id, transaction_date, recognition_date, amount_recognized,
    revenue_type, notes, created_at,
    transaction_date_is_estimated, transaction_date_estimate_reason
  ) values (
    v_order_id, v_date, null, 140000,
    'unearned_revenue', 'DP / booking deposit', v_recorded_at,
    true, 'Staging-only fixture: simulated Owner estimate; no external evidence'
  ) returning id into v_deposit_id;

  update public.rental_orders
  set order_status = 'completed'
  where id = v_order_id;

  select id into v_income_id
  from public.revenue_records
  where order_id = v_order_id
    and revenue_type = 'earned_revenue'
    and notes = 'Rental completion revenue';
  if v_income_id is null then
    raise exception 'Completion trigger did not create its earned-revenue fixture';
  end if;

  insert into public.rental_payments(
    order_id, paid_at, amount, payment_method, reference, notes,
    idempotency_key, created_at, is_test, paid_at_is_estimated,
    paid_at_estimate_reason
  ) values (
    v_order_id, v_end_date, 140000, 'bank_transfer',
    'STG-' || v_suffix || '-SETTLEMENT', 'Staging-only late-entry fixture',
    gen_random_uuid(), v_recorded_at, false, true,
    'Staging-only fixture: simulated Owner estimate; no external evidence'
  ) returning id into v_payment_id;

  perform public.post_accounting_entry(
    v_end_date, 'Staging fixture: rental settlement',
    'rental_payment', v_payment_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',140000,'credit',0),
      jsonb_build_object('account_code','1201','debit',0,'credit',140000)
    )
  );
  update public.rental_orders
  set payment_status = 'fully_paid'
  where id = v_order_id;

  insert into public.rental_orders(
    id, order_number, customer_name, event_name, start_date, end_date,
    total_days, total_amount, deposit_amount, payment_status, order_status,
    idempotency_key, accounting_started_at, created_at
  ) values (
    gen_random_uuid(), 'STG-POL-' || v_suffix || '-CLOSED',
    'STAGING FIXTURE - DO NOT USE', 'Closed-period recognition fixture',
    v_date, v_end_date, 2, 280000, 0, 'unpaid', 'booked',
    gen_random_uuid(), v_recorded_at, v_recorded_at
  ) returning id into v_closed_recognition_order_id;

  insert into public.rental_orders(
    id, order_number, customer_name, event_name, start_date, end_date,
    total_days, total_amount, deposit_amount, payment_status, order_status,
    idempotency_key, accounting_started_at, created_at
  ) values (
    gen_random_uuid(), 'STG-POL-' || v_suffix || '-REFUND',
    'STAGING FIXTURE - DO NOT USE', 'Refund period policy fixture',
    v_date, v_end_date, 2, 140000, 140000, 'dp_unearned', 'booked',
    gen_random_uuid(), v_recorded_at, v_recorded_at
  ) returning id into v_refund_order_id;

  insert into public.revenue_records(
    order_id, transaction_date, recognition_date, amount_recognized,
    revenue_type, notes, created_at,
    transaction_date_is_estimated, transaction_date_estimate_reason
  ) values (
    v_refund_order_id, v_date, null, 140000,
    'unearned_revenue', 'DP / booking deposit', v_recorded_at,
    true, 'Staging-only fixture: simulated Owner estimate; no external evidence'
  ) returning id into v_refund_deposit_id;

  insert into public.rental_order_refunds(
    order_id, revenue_record_id, refunded_at, amount, payment_method,
    reference, notes, idempotency_key, created_at,
    refunded_at_is_estimated, refunded_at_estimate_reason
  ) values (
    v_refund_order_id, v_refund_deposit_id, v_end_date, 40000,
    'cash', 'STG-' || v_suffix || '-REFUND',
    'Staging-only partial refund fixture', gen_random_uuid(), v_recorded_at,
    true, 'Staging-only fixture: simulated Owner estimate; no external evidence'
  ) returning id into v_refund_id;

  perform public.post_accounting_entry(
    v_end_date, 'Staging fixture: rental deposit refund',
    'rental_advance_refund', v_refund_id,
    jsonb_build_array(
      jsonb_build_object('account_code','2101','debit',40000,'credit',0),
      jsonb_build_object('account_code','1101','debit',0,'credit',40000)
    )
  );

  insert into public.equipment_maintenances(
    item_id, maintenance_type, title, description, scheduled_date,
    completion_date, cost, technician_name, status, units, created_at,
    completion_date_is_estimated, completion_date_estimate_reason
  ) values (
    v_item_id, 'preventive', 'STAGING FIXTURE - DO NOT USE',
    'Staging-only maintenance date fixture', v_date, v_end_date,
    50000, 'Staging fixture', 'in_progress', 1, v_recorded_at,
    true, 'Staging-only fixture: simulated Owner estimate; no external evidence'
  ) returning id into v_maintenance_id;

  update public.equipment_maintenances
  set status = 'completed'
  where id = v_maintenance_id;

  insert into public.maurent_period_test_fixtures(
    fixture_key, run_id, order_id, source_id, expected_date, expected_amount
  ) values
    ('deposit', v_run, v_order_id, v_deposit_id, v_date, 140000),
    ('settlement', v_run, v_order_id, v_payment_id, v_end_date, 140000),
    ('rental_income', v_run, v_order_id, v_income_id, v_end_date, 140000),
    ('refund', v_run, v_refund_order_id, v_refund_id, v_end_date, 40000),
    ('maintenance', v_run, null, v_maintenance_id, v_end_date, 50000),
    ('closed_recognition', v_run, v_closed_recognition_order_id,
      v_closed_recognition_order_id, v_end_date, 280000);

  raise notice 'Created staging fixture run % with August economic dates and later created_at %',
    v_run, v_recorded_at;
end $$;

commit;
