-- Permit an audited hard delete of an erroneous rental whose deposit was
-- simulation-only. Actual cash movements remain protected.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.rental_order_refunds') is null
     or to_regclass('public.rental_order_audit_log') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null then
    raise exception 'Apply MauRent migrations through 20261104150000 before this migration';
  end if;
end $$;

alter table public.revenue_records
  add column if not exists is_test boolean not null default false,
  add column if not exists test_classified_by uuid references auth.users(id),
  add column if not exists test_classified_at timestamptz,
  add column if not exists test_classification_reason text;

create or replace function public.prevent_hard_delete_actual_cash_journal_line()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (old.debit > 0 or old.credit > 0) and exists (
    select 1 from public.accounting_accounts account
    where account.id = old.account_id and account.is_cash
  ) and not (
    exists (
      select 1
      from public.accounting_journal_entries entry
      join public.rental_payments payment
        on payment.id = entry.source_id
      where entry.id = old.journal_entry_id
        and entry.source_type = 'rental_payment'
        and payment.is_test
    )
    or exists (
      select 1
      from public.accounting_journal_entries entry
      join public.revenue_records revenue
        on revenue.id = entry.source_id
      where entry.id = old.journal_entry_id
        and entry.source_type = 'rental_advance_receipt'
        and revenue.is_test
    )
  ) then
    raise exception 'A posted cash/bank movement exists; use an accounting correction instead of deleting its journal';
  end if;
  return old;
end $$;

drop function if exists public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean
);
create or replace function public.hard_delete_erroneous_rental_order(
  p_order_id uuid,
  p_reason text,
  p_order_number_confirmation text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
  p_confirm_deposit_test_data boolean,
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
  v_order public.rental_orders%rowtype;
  v_revenue_ids uuid[];
  v_payment_ids uuid[];
  v_advance_revenue_ids uuid[];
  v_journal_ids uuid[];
  v_payment_total numeric(14,2);
  v_revenue_total numeric(14,2);
  v_advance_total numeric(14,2);
  v_line_summary jsonb;
  v_audit_id uuid;
  v_line_count integer;
  v_revenue_count integer;
  v_payment_count integer;
  v_advance_count integer;
  v_item_count integer;
  v_inventory_released integer := 0;
  v_inventory_item record;
  v_summary jsonb;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may permanently delete an erroneous rental order';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason) > 500 then
    raise exception 'A deletion reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that this is erroneous test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.deposit_amount > 0
     and p_confirm_deposit_test_data is distinct from true then
    raise exception 'Confirm that the recorded deposit is simulation-only before hard deletion';
  end if;
  if v_order.order_status = 'active_rent'
     and p_confirm_equipment_returned is distinct from true then
    raise exception 'Confirm that all equipment from this active rental has actually been returned';
  end if;
  if exists (
    select 1 from public.rental_order_refunds where order_id = p_order_id
  ) then
    raise exception 'An actual refund exists; reconcile its cash movement instead of hard-deleting this rental';
  end if;

  select coalesce(array_agg(id),array[]::uuid[]),count(*)
    into v_revenue_ids,v_revenue_count
    from public.revenue_records where order_id = p_order_id;
  select coalesce(array_agg(id),array[]::uuid[]),
         coalesce(sum(amount),0),count(*)
    into v_payment_ids,v_payment_total,v_payment_count
    from public.rental_payments where order_id = p_order_id;
  if exists (
    select 1 from public.rental_payments
    where order_id = p_order_id and not is_test
  ) then
    raise exception 'An actual or unclassified rental payment exists; classify only proven simulation payments or use accounting correction';
  end if;

  select coalesce(array_agg(distinct entry.source_id),array[]::uuid[])
    into v_advance_revenue_ids
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_advance_receipt'
      and entry.source_id = any(v_revenue_ids);
  select coalesce(sum(revenue.amount_recognized),0),count(*)
    into v_advance_total,v_advance_count
    from public.revenue_records revenue
    where revenue.id = any(v_advance_revenue_ids)
      and revenue.order_id = p_order_id;
  if exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'unearned_revenue'
      and not exists (
        select 1
        from public.accounting_journal_entries entry
        where entry.source_type = 'rental_advance_receipt'
          and entry.source_id = revenue.id
      )
  ) then
    raise exception 'An unearned deposit record has no matching advance journal; reconcile before deletion';
  end if;
  if v_order.deposit_amount > 0 then
    if v_advance_count = 0 or v_advance_total <> v_order.deposit_amount then
      raise exception 'Deposit records and source journals do not reconcile; reconcile the rental before deletion';
    end if;
    if exists (
      select 1
      from public.accounting_journal_entries entry
      join public.revenue_records revenue on revenue.id = entry.source_id
      where entry.source_type = 'rental_advance_receipt'
        and revenue.order_id = p_order_id
        and (
          (select count(*) from public.accounting_journal_lines line
           where line.journal_entry_id = entry.id) <> 2
          or not exists (
            select 1 from public.accounting_journal_lines line
            join public.accounting_accounts account on account.id = line.account_id
            where line.journal_entry_id = entry.id
              and account.account_code = '1101'
              and line.debit = revenue.amount_recognized and line.credit = 0
          )
          or not exists (
            select 1 from public.accounting_journal_lines line
            join public.accounting_accounts account on account.id = line.account_id
            where line.journal_entry_id = entry.id
              and account.account_code = '2101'
              and line.debit = 0 and line.credit = revenue.amount_recognized
          )
        )
    ) then
      raise exception 'A deposit journal does not match its cash/advance source; reconcile before deletion';
    end if;
    update public.revenue_records
      set is_test = true,
          test_classified_by = auth.uid(),
          test_classified_at = now(),
          test_classification_reason = btrim(p_reason)
      where id = any(v_advance_revenue_ids);
  elsif cardinality(v_advance_revenue_ids) > 0 then
    raise exception 'Deposit journals exist while the rental deposit is zero; reconcile before deletion';
  end if;

  if exists (
    select 1 from public.accounting_journal_entries entry
    where (
      entry.source_id = p_order_id
      or entry.source_id = any(v_revenue_ids)
      or entry.source_id = any(v_payment_ids)
    )
    and not (
      (entry.source_type = 'rental_completion' and entry.source_id = p_order_id)
      or (entry.source_type in ('rental_advance_receipt','rental_penalty_assessed')
          and entry.source_id = any(v_revenue_ids))
      or (entry.source_type = 'rental_payment' and entry.source_id = any(v_payment_ids))
    )
  ) then
    raise exception 'Unexpected or manual journal sources reference this order; reconcile them before deletion';
  end if;

  select coalesce(array_agg(entry.id),array[]::uuid[])
    into v_journal_ids
    from public.accounting_journal_entries entry
    where (entry.source_type = 'rental_completion' and entry.source_id = p_order_id)
       or (entry.source_type in ('rental_advance_receipt','rental_penalty_assessed')
           and entry.source_id = any(v_revenue_ids))
       or (entry.source_type = 'rental_payment' and entry.source_id = any(v_payment_ids));
  select count(*) into v_line_count
    from public.accounting_journal_lines where journal_entry_id = any(v_journal_ids);
  select coalesce(jsonb_object_agg(summary.account_code,summary.net_balance),'{}'::jsonb)
    into v_line_summary
    from (
      select account.account_code,
             sum(line.debit-line.credit)::numeric(14,2) as net_balance
      from public.accounting_journal_lines line
      join public.accounting_accounts account on account.id = line.account_id
      where line.journal_entry_id = any(v_journal_ids)
      group by account.account_code
    ) summary;
  select count(*) into v_item_count
    from public.rental_order_items where order_id = p_order_id;
  select coalesce(sum(amount_recognized),0) into v_revenue_total
    from public.revenue_records where order_id = p_order_id;

  if v_order.order_status = 'active_rent' then
    perform 1
      from public.inventory_items item
      join public.rental_order_items order_item on order_item.item_id = item.id
      where order_item.order_id = p_order_id
      order by item.id
      for update of item;
    for v_inventory_item in
      select item.id,item.name,sum(order_item.qty)::integer as qty
      from public.rental_order_items order_item
      join public.inventory_items item on item.id = order_item.item_id
      where order_item.order_id = p_order_id
      group by item.id,item.name
      order by item.id
    loop
      if v_inventory_item.qty > (
        select inventory.rented_stock from public.inventory_items inventory
        where inventory.id = v_inventory_item.id
      ) then
        raise exception 'Rental stock for % must be reconciled before deletion',v_inventory_item.name;
      end if;
      update public.inventory_items
        set rented_stock = rented_stock-v_inventory_item.qty
        where id = v_inventory_item.id;
      v_inventory_released := v_inventory_released+v_inventory_item.qty;
    end loop;
  end if;

  v_summary := jsonb_build_object(
    'rental_order_items_deleted',v_item_count,
    'revenue_records_deleted',v_revenue_count,
    'revenue_record_total',v_revenue_total,
    'rental_payments_deleted',v_payment_count,
    'recorded_payment_total',v_payment_total,
    'advance_records_classified_as_test',v_advance_count,
    'advance_amount_classified_as_test',v_advance_total,
    'journal_entries_deleted',cardinality(v_journal_ids),
    'journal_lines_deleted',v_line_count,
    'removed_journal_net_by_account',v_line_summary,
    'inventory_units_released',v_inventory_released,
    'maintenance_records_preserved',true,
    'inventory_master_preserved',true,
    'accounting_master_and_periods_preserved',true
  );

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'hard_delete',
    v_order.order_status,'deleted',v_order.total_amount,v_payment_total,
    btrim(p_reason),auth.uid(),v_summary
  ) returning id into v_audit_id;

  delete from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
  delete from public.accounting_journal_entries
    where id = any(v_journal_ids);
  delete from public.rental_payments where order_id = p_order_id;
  delete from public.revenue_records where order_id = p_order_id;
  delete from public.rental_order_items where order_id = p_order_id;
  update public.rental_orders
    set deposit_amount = 0,payment_status = 'unpaid'
    where id = p_order_id and deposit_amount > 0;
  delete from public.rental_orders where id = p_order_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'deleted',v_summary
  );
end $$;

revoke all on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean
) from public, anon;
grant execute on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean
) to authenticated;

commit;
notify pgrst, 'reload schema';
