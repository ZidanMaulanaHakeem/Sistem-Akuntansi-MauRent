-- Read-only baseline assertions for migrations 2400/2500/2600 and their
-- staging fixtures. Run before changing fixture dates or period statuses.
do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
  v_fixture_count integer;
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
    raise exception 'Staging guard is missing or invalid; test aborted';
  end if;

  if to_regclass('public.rental_transaction_date_audit_log') is null
     or to_regclass('public.rental_transaction_date_adjustment_queue') is null
     or to_regclass('public.accounting_period_report_snapshots') is null
     or to_regclass('public.rental_accounting_date_adjustments') is null then
    raise exception 'A migration 2500/2600 audit, queue, or snapshot table is missing';
  end if;
  if not (
    select rowsecurity from pg_tables
    where schemaname = 'public'
      and tablename = 'rental_transaction_date_audit_log'
  ) or not (
    select rowsecurity from pg_tables
    where schemaname = 'public'
      and tablename = 'accounting_period_audit_log'
  ) or not (
    select rowsecurity from pg_tables
    where schemaname = 'public'
      and tablename = 'rental_transaction_date_adjustment_queue'
  ) or not (
    select rowsecurity from pg_tables
    where schemaname = 'public'
      and tablename = 'rental_accounting_date_adjustments'
  ) or not (
    select rowsecurity from pg_tables
    where schemaname = 'public'
      and tablename = 'accounting_period_report_snapshots'
  ) then
    raise exception 'Expected migration audit, queue, and snapshot tables to have RLS enabled';
  end if;
  if has_function_privilege(
       'anon',
       'public.update_rental_transaction_date(text,uuid,date,boolean,text)',
       'EXECUTE'
     )
     or has_function_privilege(
       'anon',
       'public.approve_rental_transaction_date_adjustment(uuid,date,text)',
       'EXECUTE'
     )
     or has_function_privilege(
       'anon',
       'public.reject_rental_transaction_date_adjustment(uuid,text)',
       'EXECUTE'
     )
     or has_function_privilege(
       'anon',
       'public.post_rental_transaction_date_adjustment(uuid,date,text)',
       'EXECUTE'
     )
     or has_function_privilege(
       'anon',
       'public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)',
       'EXECUTE'
     )
     or has_function_privilege(
       'anon',
       'public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)',
       'EXECUTE'
     ) then
    raise exception 'Mutating transaction-date RPC must not be executable by anon';
  end if;
  if not has_function_privilege(
       'authenticated',
       'public.update_rental_transaction_date(text,uuid,date,boolean,text)',
       'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated',
       'public.approve_rental_transaction_date_adjustment(uuid,date,text)',
       'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated',
       'public.reject_rental_transaction_date_adjustment(uuid,text)',
       'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated',
       'public.post_rental_transaction_date_adjustment(uuid,date,text)',
       'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated',
       'public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)',
       'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated',
       'public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)',
       'EXECUTE'
     ) then
    raise exception 'Expected authenticated RPC grants are missing';
  end if;

  if to_regprocedure('public.set_accounting_period_open(date,boolean,text)') is null
     or to_regprocedure('public.publish_accounting_period(date,text)') is null
     or to_regprocedure('public.post_rental_completion_period_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)') is null
     or to_regprocedure('public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)') is null
     or to_regprocedure('public.update_rental_transaction_date(text,uuid,date,boolean,text)') is null
     or to_regprocedure('public.approve_rental_transaction_date_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.reject_rental_transaction_date_adjustment(uuid,text)') is null
     or to_regprocedure('public.post_rental_transaction_date_adjustment(uuid,date,text)') is null then
    raise exception 'One or more expected migration RPCs are missing';
  end if;

  if public.rental_transaction_date_policy_version() is distinct from 'general-v3' then
    raise exception 'Unexpected or missing transaction-date policy version';
  end if;

  select count(*) into v_fixture_count
  from public.maurent_period_test_fixtures;
  if v_fixture_count <> 7 then
    raise exception 'Expected seven staging fixture sources, found %', v_fixture_count;
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    where fixture.fixture_key = 'deposit'
      and not exists (
        select 1 from public.revenue_records source
        where source.id = fixture.source_id
          and source.order_id = fixture.order_id
          and source.transaction_date = fixture.expected_date
          and source.amount_recognized = fixture.expected_amount
          and source.revenue_type = 'earned_revenue'
          and source.transaction_date_is_estimated
          and nullif(btrim(source.transaction_date_estimate_reason),'') is not null
      )
  ) then
    raise exception 'Deposit fixture must be preserved as estimated receipt evidence after recognition';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.rental_payments source on source.id = fixture.source_id
    where fixture.fixture_key = 'settlement'
      and (source.id is null
        or source.order_id <> fixture.order_id
        or source.paid_at <> fixture.expected_date
        or source.amount <> fixture.expected_amount
        or source.paid_at_is_estimated is distinct from true
        or nullif(btrim(source.paid_at_estimate_reason),'') is null
        or source.created_at::date <= source.paid_at)
  ) then
    raise exception 'Settlement fixture date, amount, estimate evidence, or delayed-input timestamp is incorrect';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.revenue_records source on source.id = fixture.source_id
    left join public.rental_orders rental on rental.id = fixture.order_id
    where fixture.fixture_key = 'rental_income'
      and (source.id is null or rental.id is null
        or source.revenue_type <> 'earned_revenue'
        or source.recognition_date <> rental.end_date
        or source.amount_recognized <> fixture.expected_amount
        or source.created_at::date <= source.recognition_date)
  ) then
    raise exception 'Rental income must be recognized once at end_date, independently of created_at';
  end if;

  if (
    select count(*)
    from public.maurent_period_test_fixtures fixture
    join public.revenue_records source on source.order_id = fixture.order_id
    where fixture.fixture_key = 'rental_income'
      and source.revenue_type = 'earned_revenue'
  ) <> 2 or (
    select coalesce(sum(source.amount_recognized),0)
    from public.maurent_period_test_fixtures fixture
    join public.revenue_records source on source.order_id = fixture.order_id
    where fixture.fixture_key = 'rental_income'
      and source.revenue_type = 'earned_revenue'
  ) <> 280000 then
    raise exception 'Main rental must have exactly Rp280.000 earned revenue across its converted DP and completion record';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.rental_order_refunds source on source.id = fixture.source_id
    where fixture.fixture_key = 'refund'
      and (source.id is null
        or source.refunded_at <> fixture.expected_date
        or source.amount <> fixture.expected_amount
        or source.refunded_at_is_estimated is distinct from true
        or nullif(btrim(source.refunded_at_estimate_reason),'') is null
        or source.created_at::date <= source.refunded_at)
  ) then
    raise exception 'Refund fixture date, amount, estimate evidence, or delayed-input timestamp is incorrect';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.equipment_maintenances source on source.id = fixture.source_id
    where fixture.fixture_key = 'maintenance'
      and (source.id is null
        or source.completion_date <> fixture.expected_date
        or source.cost <> fixture.expected_amount
        or source.status <> 'completed'
        or source.completion_date_is_estimated is distinct from true
        or nullif(btrim(source.completion_date_estimate_reason),'') is null
        or source.created_at::date <= source.completion_date)
  ) then
    raise exception 'Maintenance fixture date, cost, estimate evidence, or delayed-input timestamp is incorrect';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.rental_orders source on source.id = fixture.order_id
    where fixture.fixture_key = 'closed_recognition'
      and (source.id is null
        or source.order_status <> 'booked'
        or source.end_date <> fixture.expected_date
        or source.total_amount <> fixture.expected_amount
        or exists (
          select 1 from public.accounting_journal_entries entry
          where entry.source_id = source.id
            and entry.source_type in (
              'rental_completion','rental_completion_adjustment'
            )
        ))
  ) then
    raise exception 'Closed-recognition fixture must remain booked and unjournaled until the closed-period scenario';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.accounting_journal_entries entry
      on entry.id = fixture.source_id
    left join public.rental_transaction_date_audit_log audit
      on audit.source_id = fixture.source_id
     and audit.source_type = 'rental_income'
    left join public.rental_transaction_date_adjustment_queue queue
      on queue.audit_log_id = audit.id
    left join public.rental_accounting_date_adjustments adjustment
      on adjustment.source_type = entry.source_type
     and adjustment.source_id = entry.id
    left join public.revenue_records revenue
      on revenue.order_id = fixture.order_id
     and revenue.revenue_type = 'earned_revenue'
     and revenue.notes = 'Rental completion revenue'
    where fixture.fixture_key = 'legacy_income'
      and (entry.id is null
        or entry.source_type <> 'rental_completion'
        or entry.entry_date <> date '2026-09-30'
        or audit.id is null
        or audit.new_transaction_date <> fixture.expected_date
        or audit.old_accounting_date <> date '2026-09-30'
        or audit.new_accounting_date <> date '2026-09-30'
        or queue.id is null
        or queue.status <> 'pending_approval'
        or adjustment.source_id is null
        or adjustment.transaction_date <> fixture.expected_date
        or adjustment.accounting_date <> date '2026-09-30'
        or revenue.id is null
        or revenue.transaction_date <> fixture.expected_date
        or revenue.recognition_date <> fixture.expected_date
        or revenue.amount_recognized <> fixture.expected_amount)
  ) then
    raise exception 'Migration 2600 must preserve the legacy journal and create its pending audited as-adjusted correction';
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
    raise exception 'Migration 2600 replay duplicated legacy income audit/queue rows';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.accounting_journal_entries entry
      on (fixture.fixture_key = 'deposit'
          and entry.source_type = 'rental_advance_receipt'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'settlement'
          and entry.source_type = 'rental_payment'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'rental_income'
          and entry.source_type = 'rental_completion'
          and entry.source_id = fixture.order_id)
      or (fixture.fixture_key = 'refund'
          and entry.source_type = 'rental_advance_refund'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'maintenance'
          and entry.source_type = 'maintenance_completion'
          and entry.source_id = fixture.source_id)
    where entry.id is null
      and fixture.fixture_key <> 'closed_recognition'
  ) then
    raise exception 'A fixture is missing its expected source journal';
  end if;

  if exists (
    select 1
    from (
      select entry.id, entry.entry_date,
             round(sum(line.debit),2) as debit,
             round(sum(line.credit),2) as credit,
             count(line.id) as line_count
      from public.accounting_journal_entries entry
      join public.accounting_journal_lines line
        on line.journal_entry_id = entry.id
      where exists (
        select 1
        from public.maurent_period_test_fixtures fixture
        where (fixture.fixture_key = 'deposit'
               and entry.source_type = 'rental_advance_receipt'
               and entry.source_id = fixture.source_id)
           or (fixture.fixture_key = 'settlement'
               and entry.source_type = 'rental_payment'
               and entry.source_id = fixture.source_id)
           or (fixture.fixture_key = 'rental_income'
               and entry.source_type = 'rental_completion'
               and entry.source_id = fixture.order_id)
           or (fixture.fixture_key = 'refund'
               and entry.source_type = 'rental_advance_refund'
               and entry.source_id = fixture.source_id)
           or (fixture.fixture_key = 'maintenance'
               and entry.source_type = 'maintenance_completion'
               and entry.source_id = fixture.source_id)
           or (fixture.fixture_key = 'legacy_income'
               and entry.id = fixture.source_id)
           or (fixture.fixture_key = 'refund'
               and entry.source_type = 'rental_advance_receipt'
               and entry.source_id = (
                 select refund_deposit.id
                 from public.revenue_records refund_deposit
                 where refund_deposit.order_id = fixture.order_id
                   and refund_deposit.revenue_type = 'unearned_revenue'
               ))
      )
      group by entry.id, entry.entry_date
    ) journal
    where journal.debit <> journal.credit
       or journal.debit <= 0
       or journal.line_count < 2
  ) then
    raise exception 'One or more fixture journals are incomplete or unbalanced';
  end if;

  if exists (
    select fixture.fixture_key
    from public.maurent_period_test_fixtures fixture
    join public.accounting_journal_entries entry
      on (fixture.fixture_key = 'deposit'
          and entry.source_type = 'rental_advance_receipt'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'settlement'
          and entry.source_type = 'rental_payment'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'rental_income'
          and entry.source_type = 'rental_completion'
          and entry.source_id = fixture.order_id)
      or (fixture.fixture_key = 'refund'
          and entry.source_type = 'rental_advance_refund'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'maintenance'
          and entry.source_type = 'maintenance_completion'
          and entry.source_id = fixture.source_id)
    group by fixture.fixture_key, fixture.source_id
    having count(entry.id) <> 1
  ) then
    raise exception 'Fixture journal count is not exactly one per journal source';
  end if;

  if (
    select count(*)
    from public.maurent_period_test_fixtures fixture
    join public.revenue_records advance on advance.id = fixture.source_id
    join public.accounting_journal_entries entry
      on entry.source_type = 'rental_advance_receipt'
     and entry.source_id = advance.id
    where fixture.fixture_key = 'refund'
  ) <> 1 then
    raise exception 'Refund fixture is missing its original deposit journal';
  end if;

  if (
    select count(*)
    from public.accounting_journal_entries entry
    where exists (
      select 1
      from public.maurent_period_test_fixtures fixture
      where (fixture.fixture_key = 'deposit'
             and entry.source_type = 'rental_advance_receipt'
             and entry.source_id = fixture.source_id)
         or (fixture.fixture_key = 'settlement'
             and entry.source_type = 'rental_payment'
             and entry.source_id = fixture.source_id)
         or (fixture.fixture_key = 'rental_income'
             and entry.source_type = 'rental_completion'
             and entry.source_id = fixture.order_id)
         or (fixture.fixture_key = 'refund'
             and entry.source_type = 'rental_advance_refund'
             and entry.source_id = fixture.source_id)
         or (fixture.fixture_key = 'maintenance'
             and entry.source_type = 'maintenance_completion'
             and entry.source_id = fixture.source_id)
         or (fixture.fixture_key = 'refund'
             and entry.source_type = 'rental_advance_receipt'
             and entry.source_id = (
               select refund_deposit.id
               from public.revenue_records refund_deposit
               where refund_deposit.order_id = fixture.order_id
                 and refund_deposit.revenue_type = 'unearned_revenue'
             ))
    )
  ) <> 6 then
    raise exception 'Expected exactly six fixture journals (including the refund order advance)';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    join public.accounting_journal_entries entry
      on (fixture.fixture_key = 'deposit'
          and entry.source_type = 'rental_advance_receipt'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'settlement'
          and entry.source_type = 'rental_payment'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'rental_income'
          and entry.source_type = 'rental_completion'
          and entry.source_id = fixture.order_id)
      or (fixture.fixture_key = 'refund'
          and entry.source_type = 'rental_advance_refund'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'maintenance'
          and entry.source_type = 'maintenance_completion'
          and entry.source_id = fixture.source_id)
      or (fixture.fixture_key = 'legacy_income'
          and entry.id = fixture.source_id)
      or (fixture.fixture_key = 'refund'
          and entry.source_type = 'rental_advance_receipt'
          and entry.source_id = (
            select refund_deposit.id
            from public.revenue_records refund_deposit
            where refund_deposit.order_id = fixture.order_id
              and refund_deposit.revenue_type = 'unearned_revenue'
          ))
    where entry.entry_date is distinct from case
      when fixture.fixture_key = 'legacy_income' then date '2026-09-30'
      when fixture.fixture_key = 'deposit' then date '2026-08-29'
      when fixture.fixture_key = 'refund' and entry.source_type = 'rental_advance_receipt'
        then date '2026-08-29'
      else date '2026-08-30'
    end
  ) then
    raise exception 'A fixture journal is not posted at its expected economic/accounting date';
  end if;
end $$;

select fixture.fixture_key, fixture.order_id, fixture.source_id,
       fixture.expected_date, fixture.expected_amount
from public.maurent_period_test_fixtures fixture
order by fixture.fixture_key;
