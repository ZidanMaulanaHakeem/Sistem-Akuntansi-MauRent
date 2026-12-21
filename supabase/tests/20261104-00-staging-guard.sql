-- Install this one-time guard ONLY after visually confirming the Supabase
-- Dashboard project ref belongs to the dedicated staging project.
-- Replace the project-ref placeholder in the INSERT before running. Never
-- run this file in production.
begin;

create table if not exists public.maurent_staging_test_guard (
  singleton boolean primary key default true check (singleton),
  environment text not null check (environment = 'staging'),
  staging_project_ref text not null,
  confirmation text not null,
  installed_at timestamptz not null default now()
);
revoke all on public.maurent_staging_test_guard from public, anon, authenticated;

insert into public.maurent_staging_test_guard(
  singleton, environment, staging_project_ref, confirmation
) values (
  true,
  'staging',
  'REPLACE_WITH_STAGING_PROJECT_REF',
  'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT'
)
on conflict (singleton) do update
  set environment = excluded.environment,
      staging_project_ref = excluded.staging_project_ref,
      confirmation = excluded.confirmation,
      installed_at = now();

insert into public.inventory_items(
  item_code, name, category, total_stock, rental_rate_per_day, status
) values (
  'STG-PERIOD-TEST', 'STAGING ONLY - PERIOD TEST FIXTURE',
  'Sound System', 1, 140000, 'ready'
)
on conflict (item_code) do nothing;

do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
begin
  select * into v_guard
  from public.maurent_staging_test_guard
  where singleton;

  if not found
     or v_guard.environment <> 'staging'
     or v_guard.staging_project_ref !~ '^[a-z0-9]{20}$'
     or v_guard.staging_project_ref = 'mytahbgrhklhoyygijgg'
     or v_guard.confirmation <>
        'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT' then
    raise exception 'Staging guard is incomplete; stop and verify the Dashboard project ref';
  end if;
  if not exists (
    select 1 from public.inventory_items
    where item_code = 'STG-PERIOD-TEST'
      and name = 'STAGING ONLY - PERIOD TEST FIXTURE'
      and category = 'Sound System'
      and total_stock = 1
      and rental_rate_per_day = 140000
      and status = 'ready'
  ) then
    raise exception 'Staging-only inventory fixture conflicts with an existing asset; stop and inspect staging';
  end if;
end $$;

commit;
