-- Record customer settlements against one completed rental and post them atomically.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regclass('public.accounting_periods') is null then
    raise exception 'Apply migrations 20261027080000 and 20261027090000 before rental payments';
  end if;
  if to_regprocedure('public.current_app_role()') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null then
    raise exception 'Required role or accounting RPC is missing; apply prerequisite migrations first';
  end if;
end $$;

alter table public.rental_orders
  drop constraint if exists rental_orders_payment_status_check;
alter table public.rental_orders
  add constraint rental_orders_payment_status_check
  check (payment_status in ('dp_unearned','partially_paid','unpaid','fully_paid'));

create table if not exists public.rental_payments (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.rental_orders(id) on delete restrict,
  paid_at date not null,
  amount numeric(14,2) not null check (amount > 0),
  payment_method text not null
    check (payment_method in ('cash','bank_transfer','qris','other')),
  reference text check (reference is null or char_length(reference) <= 120),
  notes text check (notes is null or char_length(notes) <= 500),
  idempotency_key uuid not null unique,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

do $$
declare
  v_missing_columns text;
begin
  select string_agg(required.column_name, ', ' order by required.column_name)
    into v_missing_columns
    from unnest(array[
      'id','order_id','paid_at','amount','payment_method','reference',
      'notes','idempotency_key','recorded_by','created_at'
    ]) as required(column_name)
    where not exists (
      select 1
      from pg_attribute column_row
      where column_row.attrelid = 'public.rental_payments'::regclass
        and column_row.attname = required.column_name
        and column_row.attnum > 0
        and not column_row.attisdropped
    );
  if v_missing_columns is not null then
    raise exception 'Existing rental_payments table is incompatible; missing columns: %',v_missing_columns;
  end if;
  if not exists (
    select 1
    from pg_constraint foreign_key
    join pg_attribute payment_column
      on payment_column.attrelid = foreign_key.conrelid
     and payment_column.attname = 'order_id'
     and payment_column.attnum = any(foreign_key.conkey)
    join pg_attribute order_column
      on order_column.attrelid = foreign_key.confrelid
     and order_column.attname = 'id'
     and order_column.attnum = any(foreign_key.confkey)
    where foreign_key.contype = 'f'
      and foreign_key.conrelid = 'public.rental_payments'::regclass
      and foreign_key.confrelid = 'public.rental_orders'::regclass
      and cardinality(foreign_key.conkey) = 1
      and cardinality(foreign_key.confkey) = 1
  ) then
    raise exception 'Existing rental_payments.order_id must reference rental_orders.id; reconcile the existing table before applying this migration';
  end if;
end $$;

create index if not exists idx_rental_payments_order_date
  on public.rental_payments(order_id, paid_at, id);

alter table public.rental_payments enable row level security;
drop policy if exists rental_payments_finance_read
  on public.rental_payments;
create policy rental_payments_finance_read
  on public.rental_payments for select to authenticated
  using (public.current_app_role() in ('admin','finance'));

revoke all on public.rental_payments from public, anon, authenticated;
grant select on public.rental_payments to authenticated;

create or replace function public.record_rental_payment(
  p_order_id uuid,
  p_paid_at date,
  p_amount numeric,
  p_payment_method text,
  p_reference text,
  p_notes text,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_existing public.rental_payments%rowtype;
  v_payment_id uuid;
  v_completion_date date;
  v_receivable numeric(14,2);
  v_paid numeric(14,2);
  v_amount numeric(14,2);
  v_method text;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may record rental payments';
  end if;
  if p_order_id is null or p_paid_at is null or p_amount is null
     or p_payment_method is null or p_idempotency_key is null then
    raise exception 'Rental, date, amount, method, and idempotency key are required';
  end if;
  v_amount := p_amount;
  v_method := lower(btrim(p_payment_method));
  if p_amount <> v_amount or v_amount <= 0 then
    raise exception 'Payment amount must be positive with at most two decimal places';
  end if;
  if v_method not in ('cash','bank_transfer','qris','other') then
    raise exception 'Unsupported rental payment method';
  end if;
  if char_length(coalesce(p_reference,'')) > 120
     or char_length(coalesce(p_notes,'')) > 500 then
    raise exception 'Payment reference or notes exceed the allowed length';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  select * into v_existing from public.rental_payments
    where idempotency_key = p_idempotency_key;
  if found then
    if v_existing.order_id is distinct from p_order_id
       or v_existing.paid_at is distinct from p_paid_at
       or v_existing.amount is distinct from v_amount
       or v_existing.payment_method is distinct from v_method
       or v_existing.reference is distinct from nullif(btrim(p_reference),'')
       or v_existing.notes is distinct from nullif(btrim(p_notes),'') then
      raise exception 'Idempotency key was already used for a different payment';
    end if;
    return v_existing.id;
  end if;
  if v_order.order_status <> 'completed' then
    raise exception 'Settlement payments can only be recorded for completed rentals';
  end if;

  select entry.entry_date,
         coalesce(sum(line.debit - line.credit),0)
    into v_completion_date, v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line
      on line.journal_entry_id = entry.id
    join public.accounting_accounts account
      on account.id = line.account_id
    where entry.source_type = 'rental_completion'
      and entry.source_id = p_order_id
      and account.account_code = '1201'
    group by entry.entry_date;
  if v_completion_date is null then
    raise exception 'Rental completion journal is missing; reconcile the rental before recording payment';
  end if;
  if p_paid_at < v_completion_date then
    raise exception 'Payment date cannot be before rental completion';
  end if;
  select coalesce(sum(amount),0) into v_paid
    from public.rental_payments where order_id = p_order_id;
  if v_amount > v_receivable - v_paid then
    raise exception 'Payment exceeds the remaining rental receivable of %', greatest(v_receivable-v_paid,0);
  end if;

  insert into public.rental_payments(
    order_id,paid_at,amount,payment_method,reference,notes,idempotency_key,recorded_by
  ) values (
    p_order_id,p_paid_at,v_amount,v_method,nullif(btrim(p_reference),''),
    nullif(btrim(p_notes),''),p_idempotency_key,auth.uid()
  ) returning id into v_payment_id;

  perform public.post_accounting_entry(
    p_paid_at,
    'Pembayaran piutang rental',
    'rental_payment',
    v_payment_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',v_amount,'credit',0),
      jsonb_build_object('account_code','1201','debit',0,'credit',v_amount)
    )
  );

  update public.rental_orders
    set payment_status = case
      when v_paid + v_amount >= v_receivable then 'fully_paid'
      when deposit_amount > 0 or v_paid + v_amount > 0 then 'partially_paid'
      else 'unpaid'
    end
    where id = p_order_id;

  return v_payment_id;
end $$;

revoke all on function public.record_rental_payment(uuid,date,numeric,text,text,text,uuid)
  from public, anon;
grant execute on function public.record_rental_payment(uuid,date,numeric,text,text,text,uuid)
  to authenticated;

create or replace function public.sync_completed_rental_payment_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_receivable numeric(14,2);
begin
  if old.order_status = 'completed' or new.order_status <> 'completed' then
    return new;
  end if;
  select coalesce(sum(line.debit - line.credit),0)
    into v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line
      on line.journal_entry_id = entry.id
    join public.accounting_accounts account
      on account.id = line.account_id
    where entry.source_type = 'rental_completion'
      and entry.source_id = new.id
      and account.account_code = '1201';
  update public.rental_orders
    set payment_status = case
      when v_receivable <= 0 then 'fully_paid'
      when new.deposit_amount > 0 then 'partially_paid'
      else 'unpaid'
    end
    where id = new.id;
  return new;
end $$;

revoke all on function public.sync_completed_rental_payment_status()
  from public, anon, authenticated;
drop trigger if exists trg_sync_completed_rental_payment_status
  on public.rental_orders;
create trigger trg_sync_completed_rental_payment_status
after update of order_status on public.rental_orders
for each row execute function public.sync_completed_rental_payment_status();

commit;
notify pgrst, 'reload schema';
