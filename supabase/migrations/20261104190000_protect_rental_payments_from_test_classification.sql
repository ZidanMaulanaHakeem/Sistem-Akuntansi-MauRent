begin;

do $$
begin
  if to_regclass('public.rental_payments') is null then
    raise exception 'Apply MauRent rental payment migration before this migration';
  end if;
  if not exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'rental_payments'
      and column_name = 'is_test'
  ) then
    raise exception 'Rental payment test-classification column is missing';
  end if;
  if to_regprocedure(
    'public.classify_rental_payments_as_test(uuid,uuid[],text,text,boolean,boolean,boolean)'
  ) is null then
    raise exception 'Apply MauRent legacy deposit classification migration before this migration';
  end if;
end $$;

create or replace function public.prevent_rental_payment_test_reclassification_or_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Rental payments cannot be hard-deleted; reconcile cash movements through an accounting correction';
  end if;
  if old.is_test is distinct from new.is_test then
    raise exception 'Rental payments cannot be reclassified as test data; reconcile cash movements through an accounting correction';
  end if;
  return new;
end $$;

revoke all on function public.prevent_rental_payment_test_reclassification_or_delete()
  from public, anon, authenticated;

drop trigger if exists trg_prevent_rental_payment_test_reclassification
  on public.rental_payments;
create trigger trg_prevent_rental_payment_test_reclassification
before update of is_test on public.rental_payments
for each row execute function public.prevent_rental_payment_test_reclassification_or_delete();

drop trigger if exists trg_prevent_rental_payment_hard_delete
  on public.rental_payments;
create trigger trg_prevent_rental_payment_hard_delete
before delete on public.rental_payments
for each row execute function public.prevent_rental_payment_test_reclassification_or_delete();

create or replace function public.classify_rental_payments_as_test(
  p_order_id uuid,
  p_payment_ids uuid[],
  p_order_number_confirmation text,
  p_reason text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
  p_confirm_reports_unpublished boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Rental payments cannot be classified as test data; reconcile cash movements through an accounting correction';
end $$;

revoke all on function public.classify_rental_payments_as_test(
  uuid,uuid[],text,text,boolean,boolean,boolean
) from public, anon, authenticated;

commit;
notify pgrst, 'reload schema';
