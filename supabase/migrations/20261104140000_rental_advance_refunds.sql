-- Record actual deposit refunds during cancellation of an unstarted booking.
-- Refunds are journaled against the unearned-rental liability and cash.
begin;

create table if not exists public.rental_order_refunds (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.rental_orders(id) on delete cascade,
  revenue_record_id uuid not null references public.revenue_records(id) on delete cascade,
  refunded_at date not null,
  amount numeric(14,2) not null check (amount > 0),
  payment_method text not null
    check (payment_method in ('cash','bank_transfer','qris','other')),
  reference text check (reference is null or char_length(reference) <= 120),
  notes text check (notes is null or char_length(notes) <= 500),
  idempotency_key uuid not null unique,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create index if not exists idx_rental_order_refunds_order_date
  on public.rental_order_refunds(order_id, refunded_at, id);
create index if not exists idx_rental_order_refunds_revenue
  on public.rental_order_refunds(revenue_record_id);

alter table public.rental_order_refunds enable row level security;
drop policy if exists rental_order_refunds_finance_read
  on public.rental_order_refunds;
create policy rental_order_refunds_finance_read
  on public.rental_order_refunds for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.rental_order_refunds from public, anon, authenticated;
grant select on public.rental_order_refunds to authenticated;

create or replace function public.cleanup_rental_refund_journal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_entry_ids uuid[];
  v_entry_count integer;
  v_line_count integer;
begin
  if exists (
    select 1 from public.accounting_journal_entries
    where source_id = old.id and source_type <> 'rental_advance_refund'
  ) then
    raise exception 'Unexpected or manual journal references this refund; reconcile before deleting the rental';
  end if;

  select coalesce(array_agg(id),array[]::uuid[]),count(*)
    into v_entry_ids,v_entry_count
    from public.accounting_journal_entries
    where source_type = 'rental_advance_refund' and source_id = old.id;
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id = any(v_entry_ids);

  delete from public.accounting_journal_lines
    where journal_entry_id = any(v_entry_ids);
  delete from public.accounting_journal_entries
    where id = any(v_entry_ids);

  update public.rental_order_audit_log audit
    set financial_summary = audit.financial_summary || jsonb_build_object(
      'refund_records_deleted',
        coalesce((audit.financial_summary->>'refund_records_deleted')::integer,0)+1,
      'refund_amount_deleted',
        coalesce((audit.financial_summary->>'refund_amount_deleted')::numeric,0)+old.amount,
      'refund_journal_entries_deleted',
        coalesce((audit.financial_summary->>'refund_journal_entries_deleted')::integer,0)+v_entry_count,
      'refund_journal_lines_deleted',
        coalesce((audit.financial_summary->>'refund_journal_lines_deleted')::integer,0)+v_line_count
    )
    where audit.id = (
      select id from public.rental_order_audit_log
      where order_id = old.order_id and action = 'hard_delete'
      order by occurred_at desc,id desc
      limit 1
    );
  return old;
end $$;

revoke all on function public.cleanup_rental_refund_journal()
  from public, anon, authenticated;
create trigger trg_cleanup_rental_refund_journal
after delete on public.rental_order_refunds
for each row execute function public.cleanup_rental_refund_journal();

create or replace function public.cancel_booked_rental_order(
  p_order_id uuid,
  p_reason text,
  p_order_number_confirmation text,
  p_refund_lines jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_refund jsonb;
  v_revenue public.revenue_records%rowtype;
  v_refund_id uuid;
  v_refund_key uuid;
  v_refund_amount numeric(14,2);
  v_refunded_total numeric(14,2) := 0;
  v_advance_total numeric(14,2) := 0;
  v_existing_refunds numeric(14,2);
  v_remaining numeric(14,2);
  v_method text;
  v_date date;
  v_journal_count integer := 0;
  v_audit_id uuid;
  v_summary jsonb;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may cancel a booked rental';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason) > 500 then
    raise exception 'A cancellation reason of 1 to 500 characters is required';
  end if;
  if p_refund_lines is null or jsonb_typeof(p_refund_lines) <> 'array' then
    raise exception 'Refund details must be provided as an array';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.order_status <> 'booked' then
    raise exception 'Only a booking that has not started can use this cancellation flow';
  end if;
  if exists (select 1 from public.rental_payments where order_id = p_order_id) then
    raise exception 'Settlement payments require a separate accounting correction';
  end if;
  if exists (
    select 1 from public.revenue_records
    where order_id = p_order_id and revenue_type <> 'unearned_revenue'
  ) then
    raise exception 'Non-advance revenue records require reconciliation before cancellation';
  end if;

  select coalesce(sum(amount_recognized),0) into v_advance_total
    from public.revenue_records
    where order_id = p_order_id and revenue_type = 'unearned_revenue';
  if v_advance_total <> v_order.deposit_amount then
    raise exception 'Deposit and unearned revenue records do not reconcile; reconcile the booking first';
  end if;
  if exists (
    select 1 from public.revenue_records advance
    where advance.order_id = p_order_id
      and advance.revenue_type = 'unearned_revenue'
      and not exists (
        select 1 from public.accounting_journal_entries entry
        where entry.source_type = 'rental_advance_receipt'
          and entry.source_id = advance.id
      )
  ) then
    raise exception 'A deposit journal is missing; reconcile before cancelling the booking';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries entry
    where (
      entry.source_id = p_order_id
      or entry.source_id in (
        select id from public.revenue_records where order_id = p_order_id
      )
    )
    and not (
      entry.source_type = 'rental_advance_receipt'
      and entry.source_id in (
        select id from public.revenue_records where order_id = p_order_id
      )
    )
  ) then
    raise exception 'Unexpected or manual journal sources reference this booking; reconcile first';
  end if;

  for v_refund in select value from jsonb_array_elements(p_refund_lines)
  loop
    begin
      v_revenue.id := (v_refund->>'revenue_record_id')::uuid;
      v_refund_amount := (v_refund->>'amount')::numeric;
      v_date := (v_refund->>'refunded_at')::date;
      v_refund_key := (v_refund->>'idempotency_key')::uuid;
    exception when others then
      raise exception 'Refund source, amount, date, and idempotency key are required';
    end;
    v_method := v_refund->>'payment_method';
    if v_refund_amount <= 0 or v_date is null or v_date > current_date
       or v_refund_key is null
       or v_method not in ('cash','bank_transfer','qris','other') then
      raise exception 'Refund amount, date, method, or idempotency key is invalid';
    end if;

    select * into v_revenue from public.revenue_records
      where id = v_revenue.id and order_id = p_order_id
        and revenue_type = 'unearned_revenue'
      for update;
    if not found then raise exception 'Refund source must be an unearned deposit for this booking'; end if;
    if v_date < v_revenue.transaction_date then
      raise exception 'Refund date cannot precede the original deposit date';
    end if;
    if not exists (
      select 1 from public.accounting_journal_entries
      where source_type = 'rental_advance_receipt'
        and source_id = v_revenue.id
    ) then
      raise exception 'Deposit journal is missing; reconcile before recording a refund';
    end if;
    select coalesce(sum(amount),0) into v_existing_refunds
      from public.rental_order_refunds
      where revenue_record_id = v_revenue.id;
    v_remaining := v_revenue.amount_recognized-v_existing_refunds;
    if v_refund_amount > v_remaining then
      raise exception 'Refund exceeds remaining deposit for source record %',v_revenue.id;
    end if;

    insert into public.rental_order_refunds(
      order_id,revenue_record_id,refunded_at,amount,payment_method,
      reference,notes,idempotency_key,recorded_by
    ) values (
      p_order_id,v_revenue.id,v_date,v_refund_amount,v_method,
      nullif(btrim(v_refund->>'reference'), ''),
      nullif(btrim(v_refund->>'notes'), ''),v_refund_key,auth.uid()
    ) returning id into v_refund_id;
    perform public.post_accounting_entry(
      v_date,'Pengembalian uang muka rental','rental_advance_refund',v_refund_id,
      jsonb_build_array(
        jsonb_build_object('account_code','2101','debit',v_refund_amount,'credit',0),
        jsonb_build_object('account_code','1101','debit',0,'credit',v_refund_amount)
      )
    );
    v_refunded_total := v_refunded_total+v_refund_amount;
    v_journal_count := v_journal_count+1;
  end loop;

  update public.rental_orders set order_status = 'cancelled'
    where id = p_order_id;
  v_summary := jsonb_build_object(
    'released_booking_reservation',true,
    'refund_records_created',v_journal_count,
    'refund_total',v_refunded_total,
    'unearned_advance_retained_as_liability',v_advance_total-v_refunded_total,
    'refund_journals_posted',v_journal_count,
    'inventory_units_released',0
  );
  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'cancel',
    v_order.order_status,'cancelled',v_order.total_amount,v_advance_total,
    btrim(p_reason),auth.uid(),v_summary
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'refund_total',v_refunded_total,
    'retained_advance',v_advance_total-v_refunded_total
  );
end $$;

revoke all on function public.cancel_booked_rental_order(uuid,text,text,jsonb)
  from public, anon;
grant execute on function public.cancel_booked_rental_order(uuid,text,text,jsonb)
  to authenticated;

commit;
notify pgrst, 'reload schema';
