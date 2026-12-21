-- Repair payment/audit verification and prevent hard deletion of recorded
-- external cash movements. Apply only after migrations through 20261104140000.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.rental_order_items') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regclass('public.rental_order_audit_log') is null
     or to_regclass('public.rental_order_refunds') is null then
    raise exception 'Apply the existing MauRent migrations through 20261104140000 before this repair migration';
  end if;
end $$;

alter table public.rental_payments
  add column if not exists is_test boolean not null default false,
  add column if not exists test_classified_by uuid references auth.users(id),
  add column if not exists test_classified_at timestamptz,
  add column if not exists test_classification_reason text;

alter table public.rental_order_audit_log
  drop constraint if exists rental_order_audit_log_action_check;
alter table public.rental_order_audit_log
  add constraint rental_order_audit_log_action_check
  check (action in ('cancel','hard_delete','payments_classified_test'));

drop policy if exists rental_order_audit_log_admin_read
  on public.rental_order_audit_log;
create policy rental_order_audit_log_admin_read
  on public.rental_order_audit_log for select to authenticated
  using (public.current_app_role() = 'admin');
revoke all on public.rental_order_audit_log from public, anon, authenticated;
grant select on public.rental_order_audit_log to authenticated;

drop policy if exists rental_payments_finance_read
  on public.rental_payments;
create policy rental_payments_finance_read
  on public.rental_payments for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.rental_payments from public, anon, authenticated;
grant select on public.rental_payments to authenticated;

drop function if exists public.classify_rental_payments_as_test(
  uuid,text,text,boolean,boolean,boolean
);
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
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_payment_ids uuid[];
  v_payment_total numeric(14,2);
  v_payment_count integer;
  v_journal_ids uuid[];
  v_journal_count integer;
  v_line_count integer;
  v_audit_id uuid;
  v_receivable numeric(14,2);
  v_paid numeric(14,2);
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify rental payments as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason) > 500 then
    raise exception 'A classification reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that the payments are test data, no actual cash moved, and no official report was published';
  end if;
  if p_payment_ids is null or cardinality(p_payment_ids) = 0
     or array_position(p_payment_ids,null) is not null
     or (select count(distinct payment_id) from unnest(p_payment_ids) payment_id)
        <> cardinality(p_payment_ids) then
    raise exception 'Select one or more distinct payment records to classify';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if exists (
    select 1 from public.rental_order_refunds where order_id = p_order_id
  ) then
    raise exception 'A recorded refund exists; reconcile the actual cash movement before classifying payments';
  end if;

  perform 1 from public.rental_payments
    where order_id = p_order_id and id = any(p_payment_ids) and not is_test
    for update;
  select coalesce(array_agg(id order by id),array[]::uuid[]),
         coalesce(sum(amount),0),count(*)
    into v_payment_ids,v_payment_total,v_payment_count
    from public.rental_payments
    where order_id = p_order_id and id = any(p_payment_ids) and not is_test;
  if v_payment_count <> cardinality(p_payment_ids) then
    raise exception 'One or more selected payments are missing, already classified, or belong to another rental';
  end if;

  if exists (
    select 1 from public.accounting_journal_entries entry
    where entry.source_id = any(v_payment_ids)
      and entry.source_type <> 'rental_payment'
  ) then
    raise exception 'An unrecognized journal source references a payment; reconcile before classification';
  end if;
  if exists (
    select 1 from public.rental_payments payment
    where payment.id = any(v_payment_ids)
      and not exists (
        select 1 from public.accounting_journal_entries entry
        where entry.source_type = 'rental_payment'
          and entry.source_id = payment.id
      )
  ) then
    raise exception 'A payment journal is missing; reconcile before classification';
  end if;
  if exists (
    select 1
    from public.rental_payments payment
    join public.accounting_journal_entries entry
      on entry.source_type = 'rental_payment' and entry.source_id = payment.id
    where payment.id = any(v_payment_ids)
      and (
        (select count(*) from public.accounting_journal_lines line
         where line.journal_entry_id = entry.id) <> 2
        or not exists (
          select 1
          from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '1101'
            and line.debit = payment.amount and line.credit = 0
        )
        or not exists (
          select 1
          from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '1201'
            and line.debit = 0 and line.credit = payment.amount
        )
      )
  ) then
    raise exception 'A payment journal does not match its cash/receivable source; reconcile before classification';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[]),count(*)
    into v_journal_ids,v_journal_count
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_payment'
      and entry.source_id = any(v_payment_ids);
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);

  update public.rental_payments
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = now(),
        test_classification_reason = btrim(p_reason)
    where id = any(v_payment_ids);
  delete from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
  delete from public.accounting_journal_entries
    where id = any(v_journal_ids);

  select coalesce(sum(line.debit-line.credit),0)
    into v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line
      on line.journal_entry_id = entry.id
    join public.accounting_accounts account
      on account.id = line.account_id
    where entry.source_type = 'rental_completion'
      and entry.source_id = p_order_id
      and account.account_code = '1201';
  select coalesce(sum(amount),0) into v_paid
    from public.rental_payments
    where order_id = p_order_id and not is_test;
  if v_order.order_status = 'completed' then
    update public.rental_orders
      set payment_status = case
        when v_receivable <= 0 or v_paid >= v_receivable then 'fully_paid'
        when v_paid > 0 or deposit_amount > 0 then 'partially_paid'
        else 'unpaid'
      end
      where id = p_order_id;
  end if;

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'payments_classified_test',
    v_order.order_status,v_order.order_status,v_order.total_amount,v_payment_total,
    btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'payment_count',v_payment_count,
      'payment_amount',v_payment_total,
      'journal_entries_removed',v_journal_count,
      'journal_lines_removed',v_line_count,
      'cash_movement_attested_absent',true
    )
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'payment_count',v_payment_count,
    'audit_log_id',v_audit_id
  );
end $$;

revoke all on function public.classify_rental_payments_as_test(
  uuid,uuid[],text,text,boolean,boolean,boolean
) from public, anon;
grant execute on function public.classify_rental_payments_as_test(
  uuid,uuid[],text,text,boolean,boolean,boolean
) to authenticated;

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
    from public.rental_payments
    where order_id = p_order_id and not is_test;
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
  ) and not exists (
    select 1
    from public.accounting_journal_entries entry
    join public.rental_payments payment
      on payment.id = entry.source_id
    where entry.id = old.journal_entry_id
      and entry.source_type = 'rental_payment'
      and payment.is_test
  ) then
    raise exception 'A posted cash/bank movement exists; use an accounting correction instead of deleting its journal';
  end if;
  return old;
end $$;

revoke all on function public.prevent_hard_delete_actual_cash_journal_line()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_hard_delete_actual_cash_journal_line
  on public.accounting_journal_lines;
create trigger trg_prevent_hard_delete_actual_cash_journal_line
before delete on public.accounting_journal_lines
for each row execute function public.prevent_hard_delete_actual_cash_journal_line();

create or replace function public.prevent_hard_delete_actual_rental_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not old.is_test then
    raise exception 'Actual rental payment cannot be deleted; record an accounting correction instead';
  end if;
  return old;
end $$;

revoke all on function public.prevent_hard_delete_actual_rental_payment()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_hard_delete_actual_rental_payment
  on public.rental_payments;
create trigger trg_prevent_hard_delete_actual_rental_payment
before delete on public.rental_payments
for each row execute function public.prevent_hard_delete_actual_rental_payment();

create or replace function public.prevent_hard_delete_rental_order_with_advance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.deposit_amount > 0 then
    raise exception 'Rental order has a recorded DP; reconcile its actual or unverified cash receipt before hard deletion';
  end if;
  return old;
end $$;

revoke all on function public.prevent_hard_delete_rental_order_with_advance()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_hard_delete_rental_order_with_advance
  on public.rental_orders;
create trigger trg_prevent_hard_delete_rental_order_with_advance
before delete on public.rental_orders
for each row execute function public.prevent_hard_delete_rental_order_with_advance();

create or replace function public.prevent_hard_delete_rental_refund()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'An actual rental refund is recorded; reconcile its cash movement instead of hard-deleting it';
end $$;

revoke all on function public.prevent_hard_delete_rental_refund()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_hard_delete_rental_refund
  on public.rental_order_refunds;
create trigger trg_prevent_hard_delete_rental_refund
before delete on public.rental_order_refunds
for each row execute function public.prevent_hard_delete_rental_refund();

commit;
notify pgrst, 'reload schema';
