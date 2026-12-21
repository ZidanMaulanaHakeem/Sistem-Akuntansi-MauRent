-- Record owner-approved estimated transaction dates without changing amounts,
-- creation timestamps, or creating duplicate cash/revenue source rows.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.accounting_periods') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regclass('public.rental_accounting_date_adjustments') is null
     or to_regprocedure('public.current_app_role()') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null then
    raise exception 'Apply rental transaction-period migration 20261104240000 first';
  end if;
end $$;

alter table public.revenue_records
  add column if not exists transaction_date_is_estimated boolean not null default false,
  add column if not exists transaction_date_estimate_reason text;
alter table public.rental_payments
  add column if not exists paid_at_is_estimated boolean not null default false,
  add column if not exists paid_at_estimate_reason text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.revenue_records'::regclass
      and conname='revenue_records_transaction_date_estimate_check'
  ) then
    alter table public.revenue_records
      add constraint revenue_records_transaction_date_estimate_check
      check (
        (transaction_date_is_estimated and nullif(btrim(transaction_date_estimate_reason),'') is not null)
        or (not transaction_date_is_estimated and transaction_date_estimate_reason is null)
      );
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.rental_payments'::regclass
      and conname='rental_payments_paid_at_estimate_check'
  ) then
    alter table public.rental_payments
      add constraint rental_payments_paid_at_estimate_check
      check (
        (paid_at_is_estimated and nullif(btrim(paid_at_estimate_reason),'') is not null)
        or (not paid_at_is_estimated and paid_at_estimate_reason is null)
      );
  end if;
end $$;

create table if not exists public.rental_transaction_date_audit_log (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null,
  order_number text not null,
  source_type text not null check (source_type in ('deposit','settlement','rental_income')),
  source_id uuid not null,
  old_transaction_date date,
  new_transaction_date date not null,
  old_accounting_date date,
  new_accounting_date date,
  old_is_estimated boolean not null,
  new_is_estimated boolean not null,
  reason text not null,
  actor_id uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);
alter table public.rental_transaction_date_audit_log
  add column if not exists old_recognition_date date,
  add column if not exists new_recognition_date date;
create index if not exists idx_rental_transaction_date_audit_order
  on public.rental_transaction_date_audit_log(order_id,created_at,id);
alter table public.rental_transaction_date_audit_log enable row level security;
drop policy if exists rental_transaction_date_audit_financial_read
  on public.rental_transaction_date_audit_log;
create policy rental_transaction_date_audit_financial_read
  on public.rental_transaction_date_audit_log for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.rental_transaction_date_audit_log from public,anon,authenticated;
grant select on public.rental_transaction_date_audit_log to authenticated;

create or replace function public.create_rental_order_with_date_evidence(
  p_order jsonb,
  p_items jsonb,
  p_idempotency_key uuid,
  p_deposit_date_is_estimated boolean,
  p_deposit_date_estimate_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order_id uuid;
  v_revenue public.revenue_records%rowtype;
begin
  if coalesce(v_role,'') not in ('admin','finance','crew_technician') then
    raise exception 'Not authorized to create rental orders';
  end if;
  if p_deposit_date_is_estimated is distinct from true then
    raise exception 'Use create_rental_order for dates not marked as Owner estimates';
  end if;
  if v_role <> 'admin' then
    raise exception 'Only Admin may record an Owner-estimated deposit date';
  end if;
  if nullif(btrim(p_deposit_date_estimate_reason),'') is null
     or length(btrim(p_deposit_date_estimate_reason)) > 500 then
    raise exception 'An estimate reason of 1 to 500 characters is required';
  end if;

  v_order_id := public.create_rental_order(p_order,p_items,p_idempotency_key);
  select * into v_revenue from public.revenue_records
    where order_id=v_order_id
      and revenue_type='unearned_revenue'
      and amount_recognized=(p_order->>'deposit_amount')::numeric
      and transaction_date=(p_order->>'deposit_received_at')::date
    for update;
  if not found then
    raise exception 'The matching deposit source record could not be verified';
  end if;
  if v_revenue.transaction_date_is_estimated
     and v_revenue.transaction_date_estimate_reason
         is distinct from btrim(p_deposit_date_estimate_reason) then
    raise exception 'This idempotency key already has different deposit-date evidence';
  end if;
  if v_revenue.transaction_date_is_estimated then
    return v_order_id;
  end if;
  update public.revenue_records
    set transaction_date_is_estimated=true,
        transaction_date_estimate_reason=btrim(p_deposit_date_estimate_reason)
    where id=v_revenue.id;
  insert into public.rental_transaction_date_audit_log(
    order_id,order_number,source_type,source_id,old_transaction_date,
    new_transaction_date,old_accounting_date,new_accounting_date,
    old_is_estimated,new_is_estimated,reason,actor_id
  )
  select v_order_id,order_number,'deposit',v_revenue.id,
         v_revenue.transaction_date,v_revenue.transaction_date,
         (select entry_date from public.accounting_journal_entries
          where source_type='rental_advance_receipt' and source_id=v_revenue.id),
         (select entry_date from public.accounting_journal_entries
          where source_type='rental_advance_receipt' and source_id=v_revenue.id),
         false,true,btrim(p_deposit_date_estimate_reason),auth.uid()
  from public.rental_orders where id=v_order_id;
  return v_order_id;
end $$;

create or replace function public.record_rental_payment_with_date_evidence(
  p_order_id uuid,
  p_paid_at date,
  p_amount numeric,
  p_payment_method text,
  p_reference text,
  p_notes text,
  p_idempotency_key uuid,
  p_paid_at_is_estimated boolean,
  p_paid_at_estimate_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_payment_id uuid;
  v_payment public.rental_payments%rowtype;
  v_order_number text;
  v_accounting_date date;
begin
  if v_role <> 'admin' then
    raise exception 'Only Admin may record an Owner-estimated settlement date';
  end if;
  if p_paid_at_is_estimated is distinct from true then
    raise exception 'Use record_rental_payment for dates not marked as Owner estimates';
  end if;
  if nullif(btrim(p_paid_at_estimate_reason),'') is null
     or length(btrim(p_paid_at_estimate_reason)) > 500 then
    raise exception 'An estimate reason of 1 to 500 characters is required';
  end if;

  v_payment_id := public.record_rental_payment(
    p_order_id,p_paid_at,p_amount,p_payment_method,p_reference,p_notes,p_idempotency_key
  );
  select * into v_payment from public.rental_payments
    where id=v_payment_id for update;
  if v_payment.paid_at is distinct from p_paid_at
     or v_payment.amount is distinct from p_amount then
    raise exception 'The saved payment does not match the requested transaction';
  end if;
  if v_payment.paid_at_is_estimated
     and v_payment.paid_at_estimate_reason
         is distinct from btrim(p_paid_at_estimate_reason) then
    raise exception 'This idempotency key already has different payment-date evidence';
  end if;
  select order_number into v_order_number
    from public.rental_orders where id=p_order_id;
  select entry_date into v_accounting_date
    from public.accounting_journal_entries
    where source_type='rental_payment' and source_id=v_payment_id;
  if v_payment.paid_at_is_estimated then
    return v_payment_id;
  end if;
  update public.rental_payments
    set paid_at_is_estimated=true,
        paid_at_estimate_reason=btrim(p_paid_at_estimate_reason)
    where id=v_payment_id;
  insert into public.rental_transaction_date_audit_log(
    order_id,order_number,source_type,source_id,old_transaction_date,
    new_transaction_date,old_accounting_date,new_accounting_date,
    old_is_estimated,new_is_estimated,reason,actor_id
  ) values (
    p_order_id,v_order_number,'settlement',v_payment_id,
    v_payment.paid_at,v_payment.paid_at,v_accounting_date,v_accounting_date,
    false,true,btrim(p_paid_at_estimate_reason),auth.uid()
  );
  return v_payment_id;
end $$;

revoke all on function public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)
  from public,anon;
revoke all on function public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)
  from public,anon;

grant execute on function public.create_rental_order_with_date_evidence(jsonb,jsonb,uuid,boolean,text)
  to authenticated;
grant execute on function public.record_rental_payment_with_date_evidence(uuid,date,numeric,text,text,text,uuid,boolean,text)
  to authenticated;
drop function if exists public.reconcile_mr_2026_0012_dates(date,boolean,text,date,boolean,text);

commit;
notify pgrst, 'reload schema';
