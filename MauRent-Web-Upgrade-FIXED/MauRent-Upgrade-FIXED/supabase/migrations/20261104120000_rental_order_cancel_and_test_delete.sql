-- Add auditable booking cancellation and tightly gated deletion of erroneous
-- test orders. Never run this migration against production without review.
begin;

create table if not exists public.rental_order_audit_log (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null,
  order_number text not null,
  customer_name text not null,
  action text not null check (action in ('cancel','hard_delete')),
  previous_status text not null,
  resulting_status text not null,
  total_amount numeric(14,2) not null,
  recorded_payments numeric(14,2) not null default 0,
  reason text not null,
  actor_id uuid references auth.users(id),
  occurred_at timestamptz not null default now(),
  financial_summary jsonb not null default '{}'::jsonb
);

create index if not exists idx_rental_order_audit_log_order_time
  on public.rental_order_audit_log(order_id, occurred_at desc);

alter table public.rental_order_audit_log enable row level security;
create policy rental_order_audit_log_admin_read
  on public.rental_order_audit_log for select to authenticated
  using (public.current_app_role() = 'admin');
revoke all on public.rental_order_audit_log from public, anon, authenticated;
grant select on public.rental_order_audit_log to authenticated;

create or replace function public.cancel_unpaid_rental_order(
  p_order_id uuid,
  p_reason text,
  p_order_number_confirmation text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_revenue_count integer;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may cancel a rental booking';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason) > 500 then
    raise exception 'A cancellation reason of 1 to 500 characters is required';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.order_status <> 'booked' then
    raise exception 'Only an unprocessed booking can be cancelled without a financial correction';
  end if;
  if v_order.deposit_amount > 0 then
    raise exception 'This booking has a recorded deposit; resolve the actual deposit before cancellation';
  end if;
  select count(*) into v_revenue_count from public.revenue_records
    where order_id = p_order_id;
  if v_revenue_count > 0 then
    raise exception 'Revenue records exist; use the audited test-order deletion or reconcile actual receipts';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_id = p_order_id
  ) then
    raise exception 'Journal entries exist; cancellation requires a financial correction';
  end if;
  if exists (
    select 1 from public.rental_payments
    where order_id = p_order_id
  ) then
    raise exception 'Payment records exist; reconcile actual receipts before cancellation';
  end if;

  update public.rental_orders set order_status = 'cancelled'
    where id = p_order_id;
  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'cancel',
    v_order.order_status,'cancelled',v_order.total_amount,0,
    btrim(p_reason),auth.uid(),
    jsonb_build_object('released_booking_reservation',true,'journal_entries',0)
  );
end $$;

create or replace function public.hard_delete_erroneous_rental_order(
  p_order_id uuid,
  p_reason text,
  p_order_number_confirmation text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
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
  v_journal_ids uuid[];
  v_payment_total numeric(14,2);
  v_revenue_total numeric(14,2);
  v_line_summary jsonb;
  v_audit_id uuid;
  v_line_count integer;
  v_revenue_count integer;
  v_payment_count integer;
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

  select coalesce(array_agg(id),array[]::uuid[]),count(*)
    into v_revenue_ids,v_revenue_count
    from public.revenue_records where order_id = p_order_id;
  select coalesce(array_agg(id),array[]::uuid[]),
         coalesce(sum(amount),0),count(*)
    into v_payment_ids,v_payment_total,v_payment_count
    from public.rental_payments where order_id = p_order_id;
  if v_order.deposit_amount > 0 or v_payment_total > 0 then
    if p_confirm_no_external_cash_movement is distinct from true then
      raise exception 'Actual payments or refunds must be corrected and reconciled, not hard-deleted';
    end if;
  end if;
  if v_order.order_status = 'active_rent'
     and p_confirm_equipment_returned is distinct from true then
    raise exception 'Confirm that all equipment from this active rental has actually been returned';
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
  delete from public.rental_orders where id = p_order_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'deleted',v_summary
  );
end $$;

revoke all on function public.cancel_unpaid_rental_order(uuid,text,text)
  from public, anon;
grant execute on function public.cancel_unpaid_rental_order(uuid,text,text)
  to authenticated;
revoke all on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean
) from public, anon;
grant execute on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean
) to authenticated;

commit;
notify pgrst, 'reload schema';
