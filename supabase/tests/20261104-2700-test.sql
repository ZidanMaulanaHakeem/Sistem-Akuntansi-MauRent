-- Read-only migration-2700 assertions. Requires a verified staging project.
do $$
declare
  v_function_definition text;
  v_trigger_definition text;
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

  if to_regprocedure('public.set_maintenance_status(uuid,text,date)') is null
     or to_regprocedure('public.set_maintenance_status(uuid,text)') is null
     or to_regprocedure('public.post_maintenance_completion_entry()') is null
     or to_regprocedure('public.rental_transaction_date_policy_version()') is null then
    raise exception 'Migration 2700 maintenance RPC or trigger function is missing';
  end if;
  if public.rental_transaction_date_policy_version() <> 'general-v3' then
    raise exception 'Migration 2600 transaction-date policy is not available';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='equipment_maintenances'
      and column_name='completion_date_is_estimated'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='equipment_maintenances'
      and column_name='completion_date_estimate_reason'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='equipment_maintenances'
      and column_name='created_at'
  ) then
    raise exception 'Maintenance transaction-date evidence columns are incomplete';
  end if;

  select pg_get_functiondef(
    'public.set_maintenance_status(uuid,text,date)'::regprocedure
  ) into v_function_definition;
  if v_function_definition not ilike '%p_completion_date%'
     or v_function_definition not ilike '%then p_completion_date%' then
    raise exception 'Maintenance status RPC does not persist the supplied completion date';
  end if;
  select pg_get_functiondef(
    'public.post_maintenance_completion_entry()'::regprocedure
  ) into v_function_definition;
  if v_function_definition not ilike '%new.completion_date%'
     or v_function_definition not ilike '%rental_accounting_date_adjustments%' then
    raise exception 'Maintenance journal trigger does not use and audit the transaction date';
  end if;

  select pg_get_triggerdef(trigger_row.oid) into v_trigger_definition
  from pg_trigger trigger_row
  join pg_class relation on relation.oid=trigger_row.tgrelid
  join pg_namespace namespace on namespace.oid=relation.relnamespace
  where namespace.nspname='public'
    and relation.relname='equipment_maintenances'
    and trigger_row.tgname='trg_post_maintenance_completion_entry'
    and not trigger_row.tgisinternal;
  if v_trigger_definition is null
     or v_trigger_definition not ilike '%post_maintenance_completion_entry%' then
    raise exception 'Maintenance completion accounting trigger is missing';
  end if;

  if has_function_privilege(
       'anon','public.set_maintenance_status(uuid,text,date)'::regprocedure,'EXECUTE'
     )
     or not has_function_privilege(
       'authenticated','public.set_maintenance_status(uuid,text,date)'::regprocedure,'EXECUTE'
     ) then
    raise exception 'Maintenance RPC execute grants are not restricted to authenticated users';
  end if;
  raise notice 'Migration 2700 read-only schema, trigger, and grant assertions passed';
end $$;
