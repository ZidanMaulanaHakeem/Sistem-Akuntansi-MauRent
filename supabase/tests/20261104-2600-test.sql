-- Read-only migration-2600 backfill and approval-queue assertions.
do $$
begin
  if not exists (
    select 1 from public.maurent_staging_test_guard
    where singleton and environment='staging'
      and staging_project_ref ~ '^[a-z0-9]{20}$'
      and staging_project_ref <> 'mytahbgrhklhoyygijgg'
      and confirmation =
        'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT'
  ) then
    raise exception 'Staging guard is missing or invalid';
  end if;
  if to_regclass('public.rental_transaction_date_adjustment_queue') is null
     or to_regclass('public.accounting_period_report_snapshots') is null
     or to_regprocedure('public.approve_rental_transaction_date_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.reject_rental_transaction_date_adjustment(uuid,text)') is null
     or to_regprocedure('public.post_rental_transaction_date_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.publish_accounting_period(date,text)') is null then
    raise exception 'Migration 2600 correction, snapshot, or publication objects are missing';
  end if;
  if not (
    select rowsecurity from pg_tables
    where schemaname='public'
      and tablename='accounting_period_report_snapshots'
  ) then
    raise exception 'As-issued snapshot table must have RLS enabled';
  end if;
  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.accounting_journal_entries entry
      on entry.id=fixture.source_id
    left join public.rental_transaction_date_audit_log audit
      on audit.source_id=fixture.source_id and audit.source_type='rental_income'
    left join public.rental_transaction_date_adjustment_queue queue
      on queue.audit_log_id=audit.id
    where fixture.fixture_key='legacy_income'
      and (entry.id is null
        or entry.entry_date <> date '2026-09-30'
        or audit.id is null
        or queue.id is null
        or queue.status not in ('pending_approval','approved','posted')
        or queue.reversal_journal_entry_id is not null
        or queue.replacement_journal_entry_id is not null)
  ) then
    raise exception 'Migration 2600 did not preserve and queue the legacy completion journal correctly';
  end if;
  if (
    select count(*)
    from public.maurent_period_test_fixtures fixture
    join public.rental_transaction_date_audit_log audit
      on audit.source_id=fixture.source_id
     and audit.source_type='rental_income'
    where fixture.fixture_key='legacy_income'
  ) <> 1 or (
    select count(*)
    from public.maurent_period_test_fixtures fixture
    join public.rental_transaction_date_audit_log audit
      on audit.source_id=fixture.source_id
     and audit.source_type='rental_income'
    join public.rental_transaction_date_adjustment_queue queue
      on queue.audit_log_id=audit.id
    where fixture.fixture_key='legacy_income'
  ) <> 1 then
    raise exception 'Migration 2600 created duplicate legacy income audit/queue rows';
  end if;
end $$;
