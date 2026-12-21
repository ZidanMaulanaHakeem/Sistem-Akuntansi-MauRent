-- Read-only migration-2500 assertions. Run the authenticated RPC test file too.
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
  if to_regprocedure('public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)') is null
     or to_regprocedure('public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)') is null then
    raise exception 'Migration 2500 estimated-date RPC is missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='revenue_records'
      and column_name='transaction_date_is_estimated'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='revenue_records'
      and column_name='transaction_date_estimate_reason'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='rental_payments'
      and column_name='paid_at_is_estimated'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='rental_payments'
      and column_name='paid_at_estimate_reason'
  ) then
    raise exception 'Migration 2500 date-estimate evidence columns are incomplete';
  end if;
  if exists (
    select 1
    from public.maurent_period_test_fixtures fixture
    left join public.revenue_records deposit on deposit.id=fixture.source_id
    left join public.rental_payments payment on payment.id=fixture.source_id
    left join public.rental_order_refunds refund on refund.id=fixture.source_id
    left join public.equipment_maintenances maintenance on maintenance.id=fixture.source_id
    where (fixture.fixture_key='deposit'
           and (deposit.id is null or deposit.transaction_date_is_estimated is distinct from true
             or nullif(btrim(deposit.transaction_date_estimate_reason),'') is null))
       or (fixture.fixture_key='settlement'
           and (payment.id is null or payment.paid_at_is_estimated is distinct from true
             or nullif(btrim(payment.paid_at_estimate_reason),'') is null))
       or (fixture.fixture_key='refund'
           and (refund.id is null or refund.refunded_at_is_estimated is distinct from true
             or nullif(btrim(refund.refunded_at_estimate_reason),'') is null))
       or (fixture.fixture_key='maintenance'
           and (maintenance.id is null or maintenance.completion_date_is_estimated is distinct from true
             or nullif(btrim(maintenance.completion_date_estimate_reason),'') is null))
  ) then
    raise exception 'Migration 2500 fixture estimate labels/reasons are missing';
  end if;
end $$;
