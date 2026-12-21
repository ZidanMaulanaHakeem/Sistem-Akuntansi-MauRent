begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.rental_order_items') is null
     or to_regclass('public.inventory_items') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.rental_order_refunds') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.rental_order_audit_log') is null then
    raise exception 'Apply MauRent rental, accounting, payment, refund, and audit migrations first';
  end if;
end $$;

alter table public.rental_order_audit_log
  drop constraint if exists rental_order_audit_log_action_check;
alter table public.rental_order_audit_log
  add constraint rental_order_audit_log_action_check
  check (action in (
    'cancel',
    'hard_delete',
    'payments_classified_test',
    'legacy_deposit_classified_test',
    'legacy_penalty_classified_test',
    'legacy_advance_journals_classified_test',
    'rental_completion_classified_test',
    'edit_booking'
  ));

create or replace function public.edit_unprocessed_rental_booking(
  p_order_id uuid,
  p_order jsonb,
  p_items jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_start date;
  v_end date;
  v_days integer;
  v_total numeric(14,2) := 0;
  v_item public.inventory_items%rowtype;
  v_line record;
  v_overlap_qty integer;
  v_rate numeric(14,2);
  v_before_items jsonb;
  v_after_items jsonb;
  v_audit_id uuid;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may edit a rental booking';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'An edit reason of 1 to 500 characters is required';
  end if;
  if coalesce(jsonb_typeof(p_order),'') <> 'object'
     or coalesce(jsonb_typeof(p_items),'') <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'A rental order and at least one equipment line are required';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_status <> 'booked' then
    raise exception 'Only a booking that has not started can be edited';
  end if;
  if v_order.deposit_amount <> 0 then
    raise exception 'This booking has a deposit; use the accounting correction workflow instead of editing';
  end if;
  if exists (select 1 from public.revenue_records where order_id = p_order_id)
     or exists (select 1 from public.rental_payments where order_id = p_order_id)
     or exists (select 1 from public.rental_order_refunds where order_id = p_order_id)
     or exists (select 1 from public.accounting_journal_entries where source_id = p_order_id) then
    raise exception 'Financial transactions are attached to this booking; reconcile them before editing';
  end if;
  if nullif(btrim(p_order->>'customer_name'),'') is null
     or nullif(btrim(p_order->>'event_name'),'') is null then
    raise exception 'Customer and event names are required';
  end if;
  v_start := (p_order->>'start_date')::date;
  v_end := (p_order->>'end_date')::date;
  if v_end < v_start then raise exception 'End date cannot be before start date'; end if;
  if exists (
    select 1 from jsonb_array_elements(p_items) as item(value)
    group by item.value->>'item_id'
    having count(*) > 1
  ) then
    raise exception 'Each equipment item may appear only once in an order';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'item_id',item_id,'qty',qty,'price_per_day',price_per_day,'subtotal',subtotal
  ) order by item_id),'[]'::jsonb)
    into v_before_items
    from public.rental_order_items
    where order_id = p_order_id;

  v_days := v_end - v_start + 1;
  for v_line in
    select (item.value->>'item_id')::uuid as item_id,
           (item.value->>'qty')::integer as qty
    from jsonb_array_elements(p_items) as item(value)
    order by (item.value->>'item_id')::uuid
  loop
    if v_line.qty is null or v_line.qty < 1 then
      raise exception 'Equipment quantity must be at least one';
    end if;
    select * into v_item from public.inventory_items
      where id = v_line.item_id for update;
    if not found then raise exception 'Selected equipment was not found'; end if;
    if v_item.status = 'out_of_service' then
      raise exception 'Equipment % is out of service',v_item.name;
    end if;
    select coalesce(sum(order_item.qty),0)::integer into v_overlap_qty
      from public.rental_order_items order_item
      join public.rental_orders order_row on order_row.id = order_item.order_id
      where order_item.item_id = v_line.item_id
        and order_row.id <> p_order_id
        and order_row.order_status = 'booked'
        and daterange(order_row.start_date,order_row.end_date,'[]')
            && daterange(v_start,v_end,'[]');
    if v_item.rented_stock + v_overlap_qty + v_line.qty
       > v_item.total_stock - v_item.maintenance_stock then
      raise exception 'Insufficient equipment availability for % during the selected dates',v_item.name;
    end if;
    v_total := v_total + v_item.rental_rate_per_day * v_line.qty * v_days;
  end loop;

  update public.rental_orders
    set customer_name = btrim(p_order->>'customer_name'),
        event_name = btrim(p_order->>'event_name'),
        start_date = v_start,
        end_date = v_end,
        total_days = v_days,
        total_amount = v_total,
        payment_status = 'unpaid'
    where id = p_order_id;

  delete from public.rental_order_items where order_id = p_order_id;
  for v_line in
    select (item.value->>'item_id')::uuid as item_id,
           (item.value->>'qty')::integer as qty
    from jsonb_array_elements(p_items) as item(value)
    order by (item.value->>'item_id')::uuid
  loop
    select rental_rate_per_day into v_rate
      from public.inventory_items where id = v_line.item_id;
    insert into public.rental_order_items(
      order_id,item_id,qty,price_per_day,subtotal
    ) values (
      p_order_id,v_line.item_id,v_line.qty,v_rate,
      v_rate*v_line.qty*v_days
    );
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
    'item_id',item_id,'qty',qty,'price_per_day',price_per_day,'subtotal',subtotal
  ) order by item_id),'[]'::jsonb)
    into v_after_items
    from public.rental_order_items
    where order_id = p_order_id;

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'edit_booking',
    v_order.order_status,v_order.order_status,v_order.total_amount,0,
    btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'before',jsonb_build_object(
        'customer_name',v_order.customer_name,'event_name',v_order.event_name,
        'start_date',v_order.start_date,'end_date',v_order.end_date,
        'total_days',v_order.total_days,'total_amount',v_order.total_amount,
        'items',v_before_items
      ),
      'after',jsonb_build_object(
        'customer_name',btrim(p_order->>'customer_name'),'event_name',btrim(p_order->>'event_name'),
        'start_date',v_start,'end_date',v_end,'total_days',v_days,
        'total_amount',v_total,'items',v_after_items
      ),
      'financial_transactions_preserved',true
    )
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',p_order_id,'order_number',v_order.order_number,
    'total_days',v_days,'total_amount',v_total,'audit_log_id',v_audit_id
  );
end $$;

revoke all on function public.edit_unprocessed_rental_booking(uuid,jsonb,jsonb,text)
  from public, anon;
grant execute on function public.edit_unprocessed_rental_booking(uuid,jsonb,jsonb,text)
  to authenticated;

commit;
notify pgrst, 'reload schema';
