-- Seed one legacy completed rental before migration 2600 so its backfill can be
-- tested. Requires migrations 2400/2500 and an open, unpublished September 2026
-- source-journal period. August will be closed before migration 2600 is applied.
begin;

do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
  v_run uuid;
  v_order_id uuid := gen_random_uuid();
  v_journal_id uuid;
  v_created_at timestamptz := now();
  v_order_number text := 'STG-LEGACY-' || upper(substr(gen_random_uuid()::text,1,8));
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
    raise exception 'Staging guard is missing or invalid';
  end if;
  if to_regclass('public.maurent_period_test_fixtures') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null then
    raise exception 'Run the base fixture seed after migrations 2400/2500 first';
  end if;
  if exists (
    select 1 from public.maurent_period_test_fixtures
    where fixture_key = 'legacy_income'
  ) then
    raise exception 'Legacy-income fixture already exists; use a fresh staging project';
  end if;
  if current_date < date '2026-09-30'
     or v_created_at::date <= date '2026-08-30' then
    raise exception 'Legacy fixture dates are not historical; choose safe historical test dates in staging';
  end if;
  if not exists (
    select 1 from public.accounting_periods
    where date '2026-09-30' between period_start and period_end
      and is_open and not is_published
  ) or not exists (
    select 1 from public.accounting_periods
    where date '2026-08-30' between period_start and period_end
      and is_open and not is_published
  ) then
    raise exception 'August and September 2026 must both be open/unpublished before legacy fixture creation';
  end if;

  insert into public.rental_orders(
    id, order_number, customer_name, event_name, start_date, end_date,
    total_days, total_amount, deposit_amount, payment_status, order_status,
    idempotency_key, accounting_started_at, created_at
  ) values (
    v_order_id, v_order_number, 'STAGING FIXTURE - DO NOT USE',
    'Legacy recognition backfill test', date '2026-08-29', date '2026-08-30',
    2, 280000, 0, 'unpaid', 'completed', gen_random_uuid(),
    v_created_at, v_created_at
  );

  insert into public.revenue_records(
    order_id, transaction_date, recognition_date, amount_recognized,
    revenue_type, notes, created_at
  ) values (
    v_order_id, date '2026-09-30', date '2026-08-30', 280000,
    'earned_revenue', 'Rental completion revenue', v_created_at
  );

  v_journal_id := public.post_accounting_entry(
    date '2026-09-30', 'Staging legacy rental completion; pre-2600 date mismatch',
    'rental_completion', v_order_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1201','debit',280000,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',280000)
    )
  );

  select run_id into v_run
  from public.maurent_period_test_fixtures
  order by created_at
  limit 1;
  insert into public.maurent_period_test_fixtures(
    fixture_key, run_id, order_id, source_id, expected_date, expected_amount
  ) values (
    'legacy_income', v_run, v_order_id, v_journal_id,
    date '2026-08-30', 280000
  );

  raise notice 'Seeded legacy completion order % with original journal % dated 2026-09-30',
    v_order_id, v_journal_id;
end $$;

commit;
