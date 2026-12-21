-- Read-only migration-2400 assertions. Requires the staging guard and fixtures.
do $$
begin
  if not exists (
    select 1 from public.maurent_staging_test_guard
    where singleton and environment = 'staging'
      and staging_project_ref ~ '^[a-z0-9]{20}$'
      and staging_project_ref <> 'mytahbgrhklhoyygijgg'
      and confirmation =
        'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT'
  ) then
    raise exception 'Staging guard is missing or invalid';
  end if;
  if to_regprocedure('public.set_accounting_period_open(date,boolean,text)') is null
     or to_regprocedure('public.post_rental_completion_period_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.record_rental_payment(uuid,date,numeric,text,text,text,uuid)') is null
     or to_regclass('public.accounting_period_audit_log') is null
     or to_regclass('public.rental_recognition_adjustment_queue') is null then
    raise exception 'Migration 2400 period-control or recognition objects are missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='accounting_periods'
      and column_name='is_published'
  ) then
    raise exception 'Migration 2400 publication state column is missing';
  end if;
  if (
    select rowsecurity from pg_tables
    where schemaname='public' and tablename='accounting_period_audit_log'
  ) is distinct from true then
    raise exception 'Migration 2400 period audit table must have RLS enabled';
  end if;
  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    join public.rental_orders rental on rental.id=fixture.order_id
    where fixture.fixture_key='rental_income'
      and (rental.order_status <> 'completed'
        or rental.end_date <> date '2026-08-30'
        or not exists (
          select 1
          from public.accounting_journal_entries entry
          where entry.source_type='rental_completion'
            and entry.source_id=rental.id
            and entry.entry_date=rental.end_date
        )
        or (
          select coalesce(sum(revenue.amount_recognized),0)
          from public.revenue_records revenue
          where revenue.order_id=rental.id
            and revenue.revenue_type='earned_revenue'
        ) <> rental.total_amount)
  ) then
    raise exception 'Migration 2400 failed open-period recognition/date/amount assertions';
  end if;
end $$;
