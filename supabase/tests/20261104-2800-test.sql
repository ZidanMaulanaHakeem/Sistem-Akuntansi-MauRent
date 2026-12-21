-- Read-only assertions for migration 2800. Run only after verifying the staging
-- project and completing the documented two-Finance-user workflow scenarios.
do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
  v_definition text;
  v_bad integer;
begin
  select * into v_guard
    from public.maurent_staging_test_guard
    where singleton;
  if not found or v_guard.environment<>'staging'
     or v_guard.staging_project_ref !~ '^[a-z0-9]{20}$'
     or v_guard.staging_project_ref='mytahbgrhklhoyygijgg'
     or v_guard.confirmation<>
       'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT' then
    raise exception 'Staging guard is missing or invalid';
  end if;

  if public.rental_transaction_date_policy_version()<>'unified-approval-v4'
     or to_regprocedure('public.set_maintenance_status(uuid,text,date,boolean,text)') is null
     or to_regprocedure('public.request_rental_completion_period_adjustment(uuid,text)') is null
     or to_regprocedure('public.approve_rental_transaction_date_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.post_rental_transaction_date_adjustment(uuid,date,text)') is null
     or to_regprocedure('public.re_request_rental_transaction_date_adjustment(uuid,text)') is null
     or to_regclass('public.rental_transaction_date_workflow_audit') is null then
    raise exception 'Migration 2800 workflow schema or RPC is missing';
  end if;

  if has_function_privilege(
       'authenticated','public.set_maintenance_status(uuid,text)','EXECUTE'
     )
     or not has_function_privilege(
       'authenticated','public.set_maintenance_status(uuid,text,date,boolean,text)','EXECUTE'
     )
     or has_function_privilege(
       'anon','public.approve_rental_transaction_date_adjustment(uuid,date,text)','EXECUTE'
     )
     or has_function_privilege(
       'anon','public.post_rental_transaction_date_adjustment(uuid,date,text)','EXECUTE'
     )
     or has_function_privilege(
       'anon','public.re_request_rental_transaction_date_adjustment(uuid,text)','EXECUTE'
     )
     or has_function_privilege(
       'authenticated','public.post_rental_completion_period_adjustment(uuid,date,text)','EXECUTE'
     ) then
    raise exception 'Legacy maintenance or direct-post RPC remains executable, or grants are too broad';
  end if;

  select pg_get_functiondef(
    'public.approve_rental_transaction_date_adjustment(uuid,date,text)'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%Only Finance%'
     or v_definition not ilike '%v_queue.actor_id=auth.uid()%' then
    raise exception 'Approval must be Finance-only and separate from the Admin requester';
  end if;
  select pg_get_functiondef(
    'public.post_rental_transaction_date_adjustment(uuid,date,text)'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%differ from both requester and approver%'
     or v_definition not ilike '%users_profile%'
     or v_definition not ilike '%post_accounting_entry%' then
    raise exception 'Posting must require a distinct Finance user and create accounting entries through the idempotent RPC';
  end if;
  select pg_get_functiondef(
    'public.re_request_rental_transaction_date_adjustment(uuid,text)'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%Only Admin%'
     or v_definition not ilike '%actor_id is not null%'
     or v_definition not ilike '%re_requested%' then
    raise exception 'Legacy requests without a verified requester must be explicitly re-confirmed by Admin';
  end if;
  select pg_get_functiondef(
    'public.set_maintenance_status(uuid,text)'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%Explicit maintenance completion date is required%' then
    raise exception 'Legacy maintenance RPC must reject calls without an explicit date';
  end if;
  select pg_get_functiondef(
    'public.post_maintenance_completion_entry()'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%rental_transaction_date_adjustment_queue%'
     or v_definition not ilike '%Only Admin may request maintenance completion in a closed period%'
     or v_definition ilike '%v_accounting_date := current_date%' then
    raise exception 'Closed-period maintenance must enqueue for approval, not auto-post at current_date';
  end if;
  select pg_get_functiondef(
    'public.post_rental_completion_period_adjustment(uuid,date,text)'::regprocedure
  ) into v_definition;
  if v_definition not ilike '%unified Admin request, Finance approval%' then
    raise exception 'Legacy rental completion direct-post path was not disabled';
  end if;

  if not exists (
    select 1 from pg_trigger
    where tgname='trg_protect_closed_period_journal_entries'
      and not tgisinternal
  ) or not exists (
    select 1 from pg_trigger
    where tgname='trg_protect_closed_period_journal_lines'
      and not tgisinternal
  ) or not exists (
    select 1 from pg_trigger
    where tgname='trg_immutable_accounting_period_report_snapshots'
      and not tgisinternal
  ) or not exists (
    select 1 from pg_trigger
    where tgname='trg_immutable_rental_transaction_date_audit_log'
      and not tgisinternal
  ) then
    raise exception 'As-issued journal/snapshot or transaction-date audit immutability trigger is missing';
  end if;
  if not (
    select rowsecurity from pg_tables
    where schemaname='public' and tablename='rental_transaction_date_workflow_audit'
  ) then
    raise exception 'Workflow audit table must have RLS enabled';
  end if;
  if not has_table_privilege(
       'authenticated','public.rental_transaction_date_workflow_audit','SELECT'
     )
     or has_table_privilege(
       'anon','public.rental_transaction_date_workflow_audit','SELECT'
     ) then
    raise exception 'Workflow audit grants must be limited to authenticated users';
  end if;

  select count(*) into v_bad
  from (
    select fixture.fixture_key,entry.source_type,entry.source_id
    from public.maurent_period_test_fixtures fixture
    join public.accounting_journal_entries entry
      on (fixture.fixture_key='rental_income'
          and entry.source_type='rental_completion' and entry.source_id=fixture.order_id)
      or (fixture.fixture_key='closed_recognition'
          and entry.source_type in ('rental_completion','rental_completion_adjustment')
          and entry.source_id=fixture.order_id)
      or (fixture.fixture_key='maintenance'
          and entry.source_type='maintenance_completion' and entry.source_id=fixture.source_id)
    join public.accounting_journal_lines line on line.journal_entry_id=entry.id
    group by fixture.fixture_key,entry.source_type,entry.source_id
    having count(line.id)<2 or sum(line.debit)<=0 or sum(line.debit)<>sum(line.credit)
  ) unbalanced;
  if v_bad>0 then
    raise exception 'A staged completion or maintenance journal is unbalanced';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    join public.accounting_journal_entries entry
      on (fixture.fixture_key='rental_income'
          and entry.source_type in ('rental_completion','rental_completion_adjustment')
          and entry.source_id=fixture.order_id)
      or (fixture.fixture_key='maintenance'
          and entry.source_type='maintenance_completion' and entry.source_id=fixture.source_id)
    group by fixture.fixture_key,fixture.source_id
    having count(entry.id)>1
  ) then
    raise exception 'A staged transaction has duplicate completion journals';
  end if;

  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    join public.rental_transaction_date_adjustment_queue queue
      on queue.source_type='rental_completion' and queue.source_id=fixture.order_id
    where fixture.fixture_key='closed_recognition'
      and queue.status='posted'
      and (queue.actor_id=queue.approved_by
        or queue.approved_by=queue.posted_by
        or queue.actor_id=queue.posted_by
        or not exists (
          select 1 from public.users_profile profile
          where profile.id=queue.approved_by and profile.role='finance'
        )
        or not exists (
          select 1 from public.users_profile profile
          where profile.id=queue.posted_by and profile.role='finance'
        ))
  ) then
    raise exception 'Closed recognition workflow did not use three distinct actors';
  end if;
  raise notice 'Migration 2800 read-only schema and staging data assertions passed';
end $$;
