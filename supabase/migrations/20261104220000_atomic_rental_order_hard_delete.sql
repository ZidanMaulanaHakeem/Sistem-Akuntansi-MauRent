-- Classify an eligible legacy deposit and hard-delete its rental atomically.
-- Apply after migrations 20261104170000, 20261104180000, and 20261104190000.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regprocedure(
       'public.classify_legacy_rental_deposit_as_test(uuid,text,text,boolean,boolean,boolean,boolean)'
     ) is null
     or to_regprocedure(
       'public.classify_legacy_advance_journals_as_test(uuid,text,text,boolean,boolean,boolean,boolean)'
     ) is null then
    raise exception 'Apply MauRent migrations through 20261104190000 before this migration';
  end if;

  if to_regprocedure(
       'public.hard_delete_erroneous_rental_order_validated(uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean)'
     ) is null then
    if to_regprocedure(
         'public.hard_delete_erroneous_rental_order(uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean)'
       ) is null then
      raise exception 'The validated 9-argument hard-delete function from migration 20261104170000 is missing';
    end if;

    alter function public.hard_delete_erroneous_rental_order(
      uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
    ) rename to hard_delete_erroneous_rental_order_validated;
  elsif to_regprocedure(
          'public.hard_delete_erroneous_rental_order(uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean)'
        ) is not null then
    raise exception 'Both hard-delete wrapper and validated implementation exist; inspect functions before applying';
  end if;
end
$$;

revoke all on function public.hard_delete_erroneous_rental_order_validated(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
) from public, anon, authenticated;

create or replace function public.hard_delete_erroneous_rental_order(
  p_order_id uuid,
  p_reason text,
  p_order_number_confirmation text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
  p_confirm_deposit_test_data boolean,
  p_confirm_penalty_test_data boolean,
  p_confirm_reports_unpublished boolean,
  p_confirm_equipment_returned boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_deposit_amount numeric(14,2);
  v_has_unclassified_deposit boolean;
  v_has_advance_journal boolean;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may permanently delete an erroneous rental order';
  end if;

  select order_row.deposit_amount
    into v_deposit_amount
    from public.rental_orders order_row
    where order_row.id = p_order_id
    for update;

  if found and v_deposit_amount > 0 then
    if exists (
      select 1
      from public.rental_order_refunds refund
      where refund.order_id = p_order_id
    ) then
      raise exception 'An actual rental refund exists; reconcile its cash movement instead of hard-deleting this rental';
    end if;

    select exists (
      select 1
      from public.revenue_records revenue
      where revenue.order_id = p_order_id
        and revenue.revenue_type in ('unearned_revenue','earned_revenue')
        and lower(btrim(coalesce(revenue.notes,''))) in (
          'dp / booking deposit',
          'dp booking'
        )
        and (
          revenue.is_test is distinct from true
          or revenue.test_classified_by is null
          or revenue.test_classified_at is null
          or nullif(btrim(revenue.test_classification_reason),'') is null
        )
    ) into v_has_unclassified_deposit;

    if v_has_unclassified_deposit then
      select exists (
        select 1
        from public.accounting_journal_entries entry
        join public.revenue_records revenue
          on revenue.id = entry.source_id
        where revenue.order_id = p_order_id
          and revenue.revenue_type in ('unearned_revenue','earned_revenue')
          and lower(btrim(coalesce(revenue.notes,''))) in (
            'dp / booking deposit',
            'dp booking'
          )
          and entry.source_type = 'rental_advance_receipt'
      ) into v_has_advance_journal;

      if v_has_advance_journal then
        perform public.classify_legacy_advance_journals_as_test(
          p_order_id,
          p_order_number_confirmation,
          p_reason,
          p_confirm_erroneous_test_data,
          p_confirm_no_external_cash_movement,
          p_confirm_deposit_test_data,
          p_confirm_reports_unpublished
        );
      else
        perform public.classify_legacy_rental_deposit_as_test(
          p_order_id,
          p_order_number_confirmation,
          p_reason,
          p_confirm_erroneous_test_data,
          p_confirm_no_external_cash_movement,
          p_confirm_deposit_test_data,
          p_confirm_reports_unpublished
        );
      end if;
    end if;
  end if;

  return public.hard_delete_erroneous_rental_order_validated(
    p_order_id,
    p_reason,
    p_order_number_confirmation,
    p_confirm_erroneous_test_data,
    p_confirm_no_external_cash_movement,
    p_confirm_deposit_test_data,
    p_confirm_penalty_test_data,
    p_confirm_reports_unpublished,
    p_confirm_equipment_returned
  );
end
$$;

revoke all on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
) from public, anon;
grant execute on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
) to authenticated;

commit;
notify pgrst, 'reload schema';
