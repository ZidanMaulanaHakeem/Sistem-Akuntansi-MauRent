-- Replace the production 8-argument rental hard-delete RPC with an atomic,
-- audited path for verified test deposits and penalties. This migration is
-- intentionally incompatible with the local 9-argument migration 1700/2200
-- chain. Verify the production function and trigger prerequisites first.
begin;

do $$
declare
  v_function record;
  v_function_count integer;
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.rental_order_items') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.rental_order_refunds') is null
     or to_regclass('public.rental_order_audit_log') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null then
    raise exception 'Required MauRent rental/accounting tables are missing';
  end if;

  if to_regprocedure('public.prevent_hard_delete_rental_order_with_advance()') is null
     or to_regprocedure('public.prevent_hard_delete_actual_rental_payment()') is null
     or to_regprocedure('public.prevent_hard_delete_rental_refund()') is null
     or to_regprocedure('public.prevent_hard_delete_actual_cash_journal_line()') is null then
    raise exception 'Expected hard-delete protection trigger functions are missing';
  end if;

  if not exists (
    select 1
    from pg_trigger trigger_row
    where trigger_row.tgrelid = 'public.rental_orders'::regclass
      and trigger_row.tgfoid = 'public.prevent_hard_delete_rental_order_with_advance()'::regprocedure
      and not trigger_row.tgisinternal
      and trigger_row.tgenabled <> 'D'
  ) or not exists (
    select 1
    from pg_trigger trigger_row
    where trigger_row.tgrelid = 'public.rental_payments'::regclass
      and trigger_row.tgfoid = 'public.prevent_hard_delete_actual_rental_payment()'::regprocedure
      and not trigger_row.tgisinternal
      and trigger_row.tgenabled <> 'D'
  ) or not exists (
    select 1
    from pg_trigger trigger_row
    where trigger_row.tgrelid = 'public.rental_order_refunds'::regclass
      and trigger_row.tgfoid = 'public.prevent_hard_delete_rental_refund()'::regprocedure
      and not trigger_row.tgisinternal
      and trigger_row.tgenabled <> 'D'
  ) or not exists (
    select 1
    from pg_trigger trigger_row
    where trigger_row.tgrelid = 'public.accounting_journal_lines'::regclass
      and trigger_row.tgfoid = 'public.prevent_hard_delete_actual_cash_journal_line()'::regprocedure
      and not trigger_row.tgisinternal
      and trigger_row.tgenabled <> 'D'
  ) then
    raise exception 'An expected hard-delete protection trigger is missing or disabled';
  end if;

  if exists (
    select 1
    from pg_constraint constraint_row
    where constraint_row.contype = 'f'
      and constraint_row.confrelid = 'public.rental_orders'::regclass
      and constraint_row.conrelid not in (
        'public.rental_order_items'::regclass,
        'public.revenue_records'::regclass,
        'public.rental_payments'::regclass,
        'public.rental_order_refunds'::regclass
      )
      and constraint_row.confdeltype = 'c'
  ) then
    raise exception 'An unexpected ON DELETE CASCADE references rental_orders; inspect dependent data first';
  end if;

  if exists (
    select 1
    from pg_constraint constraint_row
    where constraint_row.contype = 'f'
      and constraint_row.conrelid = 'public.rental_order_audit_log'::regclass
      and constraint_row.confrelid = 'public.rental_orders'::regclass
  ) then
    raise exception 'Rental audit log has an order foreign key; hard-delete audit would not be retained';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'rental_orders'
      and column_name in ('id','order_number','customer_name','total_amount',
                          'deposit_amount','payment_status','order_status')
    group by table_schema,table_name
    having count(*) = 7
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'revenue_records'
      and column_name in ('id','order_id','amount_recognized','revenue_type','notes','is_test')
    group by table_schema,table_name
    having count(*) = 6
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'accounting_journal_entries'
      and column_name in ('id','source_type','source_id','description')
    group by table_schema,table_name
    having count(*) = 4
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'accounting_journal_lines'
      and column_name in ('id','journal_entry_id','account_id','debit','credit')
    group by table_schema,table_name
    having count(*) = 5
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'accounting_accounts'
      and column_name in ('id','account_code','is_cash')
    group by table_schema,table_name
    having count(*) = 3
  ) then
    raise exception 'Required columns for atomic rental deletion are missing';
  end if;

  select count(*)::integer
    into v_function_count
    from pg_proc function_row
    join pg_namespace namespace_row on namespace_row.oid = function_row.pronamespace
    where namespace_row.nspname = 'public'
      and function_row.proname = 'hard_delete_erroneous_rental_order';
  if v_function_count <> 1 then
    raise exception 'Expected exactly one public hard_delete_erroneous_rental_order overload';
  end if;

  select function_row.oid::regprocedure as signature,
         function_row.proargnames as argument_names,
         function_row.prosecdef as security_definer,
         function_row.proconfig as function_settings,
         pg_get_userbyid(function_row.proowner) as function_owner,
         function_row.oid as function_oid
    into v_function
    from pg_proc function_row
    join pg_namespace namespace_row on namespace_row.oid = function_row.pronamespace
    where namespace_row.nspname = 'public'
      and function_row.proname = 'hard_delete_erroneous_rental_order';

  if v_function.signature::text <>
       'hard_delete_erroneous_rental_order(uuid,text,text,boolean,boolean,boolean,boolean,boolean)'
     or v_function.argument_names[1:8] <> array[
       'p_order_id',
       'p_reason',
       'p_order_number_confirmation',
       'p_confirm_erroneous_test_data',
       'p_confirm_no_external_cash_movement',
       'p_confirm_deposit_test_data',
       'p_confirm_reports_unpublished',
       'p_confirm_equipment_returned'
     ]::text[]
     or not v_function.security_definer
     or not (coalesce(v_function.function_settings,'{}'::text[])
             @> array['search_path=""']::text[])
     or v_function.function_owner <> 'postgres'
     or not has_function_privilege('authenticated',v_function.function_oid,'EXECUTE')
     or has_function_privilege('anon',v_function.function_oid,'EXECUTE') then
    raise exception 'Production hard-delete signature/security/owner/EXECUTE privileges differ from the audited 8-argument contract';
  end if;
end
$$;

alter table public.revenue_records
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
  if (old.debit > 0 or old.credit > 0)
     and exists (
       select 1
       from public.accounting_accounts account
       where account.id = old.account_id
         and account.is_cash
     )
     and not (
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
         join public.accounting_journal_lines line
           on line.id = old.id
          and line.journal_entry_id = entry.id
         join public.accounting_accounts account
           on account.id = line.account_id
         join public.rental_order_audit_log audit
           on audit.order_id = revenue.order_id
          and audit.action = 'hard_delete'
          and audit.actor_id = revenue.test_classified_by
          and audit.reason = revenue.test_classification_reason
         where entry.id = old.journal_entry_id
           and entry.source_type = 'rental_advance_receipt'
           and revenue.is_test
           and revenue.test_classified_by is not null
           and revenue.test_classified_at is not null
           and nullif(btrim(revenue.test_classification_reason),'') is not null
           and audit.financial_summary->'simulated_advance_revenue_ids'
             @> to_jsonb(array[revenue.id])
           and exists (
             select 1
             from jsonb_array_elements(
               coalesce(audit.financial_summary->'journal_entries','[]'::jsonb)
             ) entry_snapshot
             where entry_snapshot->>'id' = entry.id::text
               and entry_snapshot->>'source_type' = entry.source_type
               and entry_snapshot->>'source_id' = entry.source_id::text
               and exists (
                 select 1
                 from jsonb_array_elements(
                   coalesce(entry_snapshot->'lines','[]'::jsonb)
                 ) line_snapshot
                 where line_snapshot->>'id' = line.id::text
                   and line_snapshot->>'account_code' = account.account_code
                   and (line_snapshot->>'debit')::numeric = line.debit
                   and (line_snapshot->>'credit')::numeric = line.credit
               )
           )
           and coalesce(
             (audit.financial_summary->>'journal_entries_count')::integer,0
           ) = jsonb_array_length(
             coalesce(audit.financial_summary->'journal_entries','[]'::jsonb)
           )
           and coalesce(
             (audit.financial_summary->>'journal_created')::boolean,true
           ) = false
       )
     ) then
    raise exception 'A posted cash/bank movement exists; use an accounting correction instead of deleting its journal';
  end if;
  return old;
end
$$;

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
  v_revenue_ids uuid[] := array[]::uuid[];
  v_deposit_ids uuid[] := array[]::uuid[];
  v_penalty_ids uuid[] := array[]::uuid[];
  v_advance_journal_ids uuid[] := array[]::uuid[];
  v_other_journal_ids uuid[] := array[]::uuid[];
  v_deposit_total numeric(14,2) := 0;
  v_penalty_total numeric(14,2) := 0;
  v_deposit_count integer := 0;
  v_penalty_count integer := 0;
  v_advance_journal_count integer := 0;
  v_journal_line_count integer := 0;
  v_item_count integer := 0;
  v_revenue_snapshot jsonb := '[]'::jsonb;
  v_penalty_snapshot jsonb := '[]'::jsonb;
  v_journal_snapshot jsonb := '[]'::jsonb;
  v_summary jsonb;
  v_audit_id uuid;
  v_classified_at timestamptz := clock_timestamp();
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may permanently delete an erroneous rental order';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A deletion reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true
     or p_confirm_deposit_test_data is distinct from true then
    raise exception 'Confirm that the order and deposit are test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order
    from public.rental_orders
    where id = p_order_id
    for update;
  if not found then
    raise exception 'Rental order was not found';
  end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.order_status not in ('booked','cancelled','completed') then
    raise exception 'Only booked, cancelled, or completed rentals can use this audited hard-delete flow';
  end if;
  if v_order.deposit_amount < 0 then
    raise exception 'A negative deposit amount must be reconciled before deletion';
  end if;
  if v_order.deposit_amount > 0
     and p_confirm_deposit_test_data is distinct from true then
    raise exception 'Confirm that the recorded deposit is simulation-only before hard deletion';
  end if;

  if exists (
    select 1 from public.rental_order_refunds refund
    where refund.order_id = p_order_id
  ) then
    raise exception 'An actual rental refund exists; reconcile its cash movement instead of hard-deleting this rental';
  end if;
  if exists (
    select 1 from public.rental_payments payment
    where payment.order_id = p_order_id
  ) then
    raise exception 'A rental payment exists; reconcile the cash movement instead of hard-deleting this rental';
  end if;

  perform 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
    order by revenue.id
    for update;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0)::numeric(14,2),
         count(*)::integer
    into v_deposit_ids,v_deposit_total,v_deposit_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in (
        'dp / booking deposit',
        'dp booking'
      );

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0)::numeric(14,2),
         count(*)::integer
    into v_penalty_ids,v_penalty_total,v_penalty_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'overdue_penalty'
      and lower(btrim(coalesce(revenue.notes,''))) = 'overdue fee';

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[])
    into v_revenue_ids
    from public.revenue_records revenue
    where revenue.order_id = p_order_id;

  if exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and not (
        revenue.id = any(v_deposit_ids)
        or revenue.id = any(v_penalty_ids)
      )
  ) then
    raise exception 'An unrecognized revenue record exists; reconcile before deleting the rental';
  end if;

  if exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and (
        revenue.amount_recognized <= 0
        or revenue.is_test
        or revenue.test_classified_by is not null
        or revenue.test_classified_at is not null
        or revenue.test_classification_reason is not null
      )
  ) then
    raise exception 'Revenue is already classified or has invalid amounts; reconcile before retrying';
  end if;

  if v_order.deposit_amount = 0 and v_deposit_count > 0 then
    raise exception 'Deposit revenue exists while rental deposit_amount is zero';
  end if;
  if v_order.deposit_amount > 0
     and (v_deposit_count = 0 or v_deposit_total <> v_order.deposit_amount) then
    raise exception 'Approved deposit revenue must reconcile exactly to deposit_amount';
  end if;
  if v_penalty_count > 0
     and (
       exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_penalty_ids)
           and lower(btrim(coalesce(revenue.notes,''))) <> 'overdue fee'
       )
       or v_penalty_total <= 0
     ) then
    raise exception 'Overdue penalty records are not an approved positive test category';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[]),
         count(*)::integer
    into v_advance_journal_ids,v_advance_journal_count
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_advance_receipt'
      and entry.source_id = any(v_deposit_ids);

  if exists (
    select 1
    from public.accounting_journal_entries entry
    where (
      entry.source_id = p_order_id
      or entry.source_id = any(v_revenue_ids)
      or position(lower(v_order.order_number) in lower(coalesce(entry.description,''))) > 0
    )
    and not (
      entry.source_type = 'rental_advance_receipt'
      and entry.source_id = any(v_deposit_ids)
    )
  ) then
    raise exception 'An unexpected or manual journal references this rental; reconcile it before deletion';
  end if;

  if v_advance_journal_count not in (0,v_deposit_count) then
    raise exception 'Deposit journals are incomplete or mixed with unjournaled deposits';
  end if;

  if v_advance_journal_count > 0 and exists (
    select 1
    from public.accounting_journal_entries entry
    join public.revenue_records revenue
      on revenue.id = entry.source_id
    where entry.id = any(v_advance_journal_ids)
      and (
        (select count(*) from public.accounting_journal_lines line
         where line.journal_entry_id = entry.id) <> 2
        or not exists (
          select 1
          from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '1101'
            and account.is_cash
            and line.debit = revenue.amount_recognized
            and line.credit = 0
        )
        or not exists (
          select 1
          from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '2101'
            and not account.is_cash
            and line.debit = 0
            and line.credit = revenue.amount_recognized
        )
      )
  ) then
    raise exception 'A deposit journal does not match its exact cash and liability source';
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    where entry.source_id = any(v_penalty_ids)
  ) then
    raise exception 'A journal references an overdue penalty; reconcile its accounting separately';
  end if;

  if v_advance_journal_count > 0 then
    perform 1
      from public.accounting_journal_entries entry
      where entry.id = any(v_advance_journal_ids)
      order by entry.id
      for update;
    perform 1
      from public.accounting_journal_lines line
      where line.journal_entry_id = any(v_advance_journal_ids)
      order by line.id
      for update;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,
    'amount',revenue.amount_recognized,
    'revenue_type',revenue.revenue_type,
    'notes',revenue.notes,
    'is_test',true,
    'classified_by',auth.uid(),
    'classified_at',to_char(v_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',btrim(p_reason)
  ) order by revenue.id),'[]'::jsonb)
    into v_revenue_snapshot
    from public.revenue_records revenue
    where revenue.id = any(v_deposit_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,
    'amount',revenue.amount_recognized,
    'revenue_type',revenue.revenue_type,
    'notes',revenue.notes,
    'is_test',true,
    'classified_by',auth.uid(),
    'classified_at',to_char(v_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',btrim(p_reason)
  ) order by revenue.id),'[]'::jsonb)
    into v_penalty_snapshot
    from public.revenue_records revenue
    where revenue.id = any(v_penalty_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',entry.id,
    'source_type',entry.source_type,
    'source_id',entry.source_id,
    'lines',(
      select coalesce(jsonb_agg(jsonb_build_object(
        'id',line.id,
        'account_code',account.account_code,
        'debit',line.debit,
        'credit',line.credit
      ) order by line.id),'[]'::jsonb)
      from public.accounting_journal_lines line
      join public.accounting_accounts account on account.id = line.account_id
      where line.journal_entry_id = entry.id
    )
  ) order by entry.id),'[]'::jsonb)
    into v_journal_snapshot
    from public.accounting_journal_entries entry
    where entry.id = any(v_advance_journal_ids);

  select count(*)::integer
    into v_journal_line_count
    from public.accounting_journal_lines line
    where line.journal_entry_id = any(v_advance_journal_ids);
  select count(*)::integer
    into v_item_count
    from public.rental_order_items order_item
    where order_item.order_id = p_order_id;

  v_summary := jsonb_build_object(
    'rental_order_items_deleted',v_item_count,
    'revenue_records_deleted',cardinality(v_revenue_ids),
    'revenue_record_total',coalesce(v_deposit_total,0)+coalesce(v_penalty_total,0),
    'legacy_deposit_revenue_ids',to_jsonb(v_deposit_ids),
    'legacy_deposit_records',v_revenue_snapshot,
    'legacy_deposit_amount',v_deposit_total,
    'legacy_deposit_records_classified',v_deposit_count,
    'legacy_penalty_revenue_ids',to_jsonb(v_penalty_ids),
    'legacy_penalty_records',v_penalty_snapshot,
    'legacy_penalty_amount',v_penalty_total,
    'legacy_penalty_records_classified',v_penalty_count,
    'simulated_advance_revenue_ids',to_jsonb(v_deposit_ids),
    'journal_entries',v_journal_snapshot,
    'journal_entries_count',v_advance_journal_count,
    'journal_entries_deleted',v_advance_journal_count,
    'journal_lines_deleted',v_journal_line_count,
    'journal_created',false,
    'inventory_master_preserved',true,
    'equipment_maintenances_preserved',true,
    'accounting_master_and_periods_preserved',true
  );

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'hard_delete',
    v_order.order_status,'deleted',v_order.total_amount,0,
    btrim(p_reason),auth.uid(),v_summary
  ) returning id into v_audit_id;

  update public.revenue_records
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = v_classified_at,
        test_classification_reason = btrim(p_reason)
    where id = any(v_revenue_ids);

  delete from public.accounting_journal_lines line
    where line.journal_entry_id = any(v_advance_journal_ids);
  delete from public.accounting_journal_entries entry
    where entry.id = any(v_advance_journal_ids);

  delete from public.revenue_records revenue
    where revenue.order_id = p_order_id;
  delete from public.rental_order_items order_item
    where order_item.order_id = p_order_id;

  update public.rental_orders
    set deposit_amount = 0,
        payment_status = 'unpaid'
    where id = p_order_id;
  delete from public.rental_orders
    where id = p_order_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'deleted',v_summary
  );
end
$$;

commit;
notify pgrst, 'reload schema';
