-- Allow an explicitly audited classification of legacy simulated deposits
-- that have revenue records but no posted advance-receipt journal.
-- This migration does not create, repair, or backfill accounting journals.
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
    raise exception 'Apply MauRent migrations through 20261104160000 before this migration';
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
    'rental_completion_classified_test'
  ));

create or replace function public.has_audited_test_journal_line(
  p_journal_entry_id uuid,
  p_journal_line_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_entry public.accounting_journal_entries%rowtype;
  v_line public.accounting_journal_lines%rowtype;
  v_order_id uuid;
  v_action text;
  v_source_ids_key text;
begin
  select * into v_entry
    from public.accounting_journal_entries
    where id = p_journal_entry_id;
  if not found then return false; end if;

  select * into v_line
    from public.accounting_journal_lines
    where id = p_journal_line_id
      and journal_entry_id = p_journal_entry_id;
  if not found then return false; end if;

  if v_entry.source_type = 'rental_payment' then
    select payment.order_id into v_order_id
      from public.rental_payments payment
      where payment.id = v_entry.source_id
        and payment.is_test
        and payment.test_classified_by is not null
        and payment.test_classified_at is not null
        and nullif(btrim(payment.test_classification_reason),'') is not null;
    v_action := 'payments_classified_test';
    v_source_ids_key := 'payment_ids';
  elsif v_entry.source_type = 'rental_advance_receipt' then
    select revenue.order_id into v_order_id
      from public.revenue_records revenue
      where revenue.id = v_entry.source_id
        and revenue.is_test
        and revenue.test_classified_by is not null
        and revenue.test_classified_at is not null
        and nullif(btrim(revenue.test_classification_reason),'') is not null;
    v_action := 'legacy_advance_journals_classified_test';
    v_source_ids_key := 'legacy_advance_revenue_ids';
  elsif v_entry.source_type = 'rental_completion' then
    v_order_id := v_entry.source_id;
    v_action := 'rental_completion_classified_test';
    v_source_ids_key := 'completion_journal_entry_ids';
  else
    return false;
  end if;
  if v_order_id is null then return false; end if;

  return exists (
    select 1
    from public.rental_order_audit_log audit
    join public.accounting_accounts account
      on account.id = v_line.account_id
    where audit.order_id = v_order_id
      and audit.action = v_action
      and audit.actor_id is not null
      and nullif(btrim(audit.reason),'') is not null
      and audit.financial_summary->'journal_entries' @>
        jsonb_build_array(jsonb_build_object(
          'id',v_entry.id,
          'source_type',v_entry.source_type,
          'source_id',v_entry.source_id
        ))
      and audit.financial_summary->v_source_ids_key @>
        jsonb_build_array(to_jsonb(v_entry.source_id))
      and exists (
        select 1
        from jsonb_array_elements(
          coalesce(audit.financial_summary->'journal_entries','[]'::jsonb)
        ) snapshot
        where snapshot->>'id' = v_entry.id::text
          and snapshot->>'source_type' = v_entry.source_type
          and snapshot->>'source_id' = v_entry.source_id::text
          and exists (
            select 1
            from jsonb_array_elements(
              coalesce(snapshot->'lines','[]'::jsonb)
            ) line_snapshot
            where line_snapshot->>'id' = v_line.id::text
              and line_snapshot->>'account_code' = account.account_code
              and (line_snapshot->>'debit')::numeric = v_line.debit
              and (line_snapshot->>'credit')::numeric = v_line.credit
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
      and case v_entry.source_type
        when 'rental_payment' then exists (
          select 1 from public.rental_payments payment
          where payment.id = v_entry.source_id
            and payment.test_classified_by = audit.actor_id
            and payment.test_classification_reason = audit.reason
            and audit.financial_summary->'payment_records' @>
              jsonb_build_array(jsonb_build_object(
                'id',payment.id,
                'amount',payment.amount,
                'is_test',true,
                'classified_by',payment.test_classified_by,
                'classified_at',to_char(payment.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
                'reason',payment.test_classification_reason
              ))
        )
        when 'rental_advance_receipt' then exists (
          select 1 from public.revenue_records revenue
          where revenue.id = v_entry.source_id
            and revenue.test_classified_by = audit.actor_id
            and revenue.test_classification_reason = audit.reason
            and audit.financial_summary->'legacy_advance_records' @>
              jsonb_build_array(jsonb_build_object(
                'id',revenue.id,
                'amount',revenue.amount_recognized,
                'is_test',true,
                'classified_by',revenue.test_classified_by,
                'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
                'reason',revenue.test_classification_reason
              ))
        )
        when 'rental_completion' then
          coalesce(
            (audit.financial_summary->>'journal_created')::boolean,false
          ) = false
          and audit.financial_summary->'completion_journal_entry_ids'
            = to_jsonb(array[v_entry.id])
          and audit.financial_summary->'completion_revenue_record_ids' = (
            select to_jsonb(coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]))
            from public.revenue_records revenue
            where revenue.order_id = v_order_id
              and revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
          )
          and audit.financial_summary->'completion_revenue_records' = (
            select coalesce(jsonb_agg(jsonb_build_object(
              'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
              'classified_by',revenue.test_classified_by,
              'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
              'reason',revenue.test_classification_reason
            ) order by revenue.id),'[]'::jsonb)
            from public.revenue_records revenue
            where revenue.order_id = v_order_id
              and revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
          )
          and coalesce((audit.financial_summary->>'completion_revenue_amount')::numeric,0) = (
            select coalesce(sum(revenue.amount_recognized),0)
            from public.revenue_records revenue
            where revenue.order_id = v_order_id
              and revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
          )
          and coalesce((audit.financial_summary->>'completion_revenue_count')::integer,0) = (
            select count(*)::integer
            from public.revenue_records revenue
            where revenue.order_id = v_order_id
              and revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
          )
          and not exists (
            select 1
            from public.revenue_records revenue
            where revenue.order_id = v_order_id
              and revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
              and (
                not revenue.is_test
                or revenue.test_classified_by is distinct from audit.actor_id
                or revenue.test_classification_reason is distinct from audit.reason
                or revenue.test_classified_at is null
              )
          )
        else false
      end
  );
end $$;

revoke all on function public.has_audited_test_journal_line(uuid,uuid)
  from public, anon, authenticated;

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
  ) and not public.has_audited_test_journal_line(
    old.journal_entry_id,old.id
  ) then
    raise exception 'Cash/bank journal deletion requires a matching, complete test-classification audit';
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
  v_payment_metadata jsonb;
  v_journal_snapshot jsonb;
  v_audit_id uuid;
  v_receivable numeric(14,2);
  v_paid numeric(14,2);
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify rental payments as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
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
         coalesce(sum(amount),0),count(*)::integer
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
          select 1 from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '1101'
            and line.debit = payment.amount and line.credit = 0
        )
        or not exists (
          select 1 from public.accounting_journal_lines line
          join public.accounting_accounts account on account.id = line.account_id
          where line.journal_entry_id = entry.id
            and account.account_code = '1201'
            and line.debit = 0 and line.credit = payment.amount
        )
      )
  ) then
    raise exception 'A payment journal does not match its cash/receivable source; reconcile before classification';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[]),
         count(*)::integer
    into v_journal_ids,v_journal_count
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_payment'
      and entry.source_id = any(v_payment_ids);
  select count(*)::integer into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);

  update public.rental_payments
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = now(),
        test_classification_reason = btrim(p_reason)
    where id = any(v_payment_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',payment.id,
    'amount',payment.amount,
    'is_test',payment.is_test,
    'classified_by',payment.test_classified_by,
    'classified_at',to_char(payment.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',payment.test_classification_reason
  ) order by payment.id),'[]'::jsonb)
    into v_payment_metadata
    from public.rental_payments payment
    where payment.id = any(v_payment_ids);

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
    where entry.id = any(v_journal_ids);

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,'payments_classified_test',
    v_order.order_status,v_order.order_status,v_order.total_amount,v_payment_total,
    btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'payment_ids',to_jsonb(v_payment_ids),
      'payment_count',v_payment_count,
      'payment_amount',v_payment_total,
      'payment_records',v_payment_metadata,
      'journal_entries_count',v_journal_count,
      'journal_entries_removed',v_journal_count,
      'journal_entries',v_journal_snapshot,
      'journal_lines_removed',v_line_count,
      'journal_created',false,
      'cash_movement_attested_absent',true
    )
  ) returning id into v_audit_id;

  delete from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
  delete from public.accounting_journal_entries
    where id = any(v_journal_ids);

  select coalesce(sum(line.debit-line.credit),0)
    into v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line on line.journal_entry_id = entry.id
    join public.accounting_accounts account on account.id = line.account_id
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

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'payment_count',v_payment_count,
    'audit_log_id',v_audit_id
  );
end $$;

revoke all on function public.classify_rental_payments_as_test(
  uuid,uuid[],text,text,boolean,boolean,boolean
) from public, anon, authenticated;
grant execute on function public.classify_rental_payments_as_test(
  uuid,uuid[],text,text,boolean,boolean,boolean
) to authenticated;

create or replace function public.classify_legacy_rental_deposit_as_test(
  p_order_id uuid,
  p_order_number_confirmation text,
  p_reason text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
  p_confirm_deposit_test_data boolean,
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
  v_revenue_ids uuid[];
  v_revenue_total numeric(14,2);
  v_revenue_count integer;
  v_classified_count integer;
  v_audit_id uuid;
  v_audit_actor uuid;
  v_audit_reason text;
  v_audit_summary jsonb;
  v_revenue_metadata jsonb;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify a legacy rental deposit as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A classification reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_deposit_test_data is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that the order and deposit are test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order
    from public.rental_orders
    where id = p_order_id
    for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.deposit_amount <= 0 then
    raise exception 'A positive recorded deposit is required for legacy classification';
  end if;
  if exists (
    select 1 from public.rental_payments where order_id = p_order_id
  ) then
    raise exception 'Rental payments exist; reconcile or classify them through the separate payment workflow first';
  end if;
  if exists (
    select 1 from public.rental_order_refunds where order_id = p_order_id
  ) then
    raise exception 'A rental refund exists; reconcile its cash movement before classifying the deposit';
  end if;

  perform 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in (
        'dp / booking deposit',
        'dp booking'
      )
    order by revenue.id
    for update;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer,
         (count(*) filter (where revenue.is_test))::integer
    into v_revenue_ids,v_revenue_total,v_revenue_count,v_classified_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in (
        'dp / booking deposit',
        'dp booking'
      );

  if v_revenue_count = 0
     or v_revenue_total <> v_order.deposit_amount
     or exists (
       select 1 from public.revenue_records revenue
       where revenue.id = any(v_revenue_ids)
         and (
           revenue.amount_recognized <= 0
           or lower(btrim(coalesce(revenue.notes,''))) not in (
             'dp / booking deposit',
             'dp booking'
           )
         )
     ) then
    raise exception 'DP revenue records with an approved deposit note must be positive and match the order deposit exactly';
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    where entry.source_id = p_order_id
       or entry.source_id = any(v_revenue_ids)
       or exists (
         select 1
         from public.revenue_records revenue
         where revenue.order_id = p_order_id
           and entry.source_id = revenue.id
       )
  ) then
    raise exception 'A journal references this order or any of its revenue records; reconcile instead of using the legacy no-journal path';
  end if;

  if v_classified_count > 0 then
    if v_classified_count <> v_revenue_count
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_revenue_ids)
           and (
             revenue.test_classified_by is null
             or revenue.test_classified_at is null
             or nullif(btrim(revenue.test_classification_reason),'') is null
           )
       ) then
      raise exception 'Legacy deposit records are only partially or inconsistently classified; reconcile before retrying';
    end if;

    select coalesce(jsonb_agg(jsonb_build_object(
      'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
      'classified_by',revenue.test_classified_by,
      'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
      'reason',revenue.test_classification_reason
    ) order by revenue.id),'[]'::jsonb)
      into v_revenue_metadata
      from public.revenue_records revenue where revenue.id = any(v_revenue_ids);

    select audit.id,audit.actor_id,audit.reason,audit.financial_summary
      into v_audit_id,v_audit_actor,v_audit_reason,v_audit_summary
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'legacy_deposit_classified_test'
        and audit.financial_summary->'legacy_deposit_revenue_ids' = to_jsonb(v_revenue_ids)
      order by audit.occurred_at desc,audit.id desc
      limit 1;
    if v_audit_id is null
       or v_audit_actor is null
       or nullif(btrim(v_audit_reason),'') is null
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_revenue_ids)
           and (
             revenue.test_classified_by is distinct from v_audit_actor
             or revenue.test_classification_reason is distinct from v_audit_reason
           )
       )
       or coalesce((v_audit_summary->>'legacy_deposit_amount')::numeric,0)
          <> v_order.deposit_amount then
      raise exception 'Existing legacy classification lacks a matching audit record; reconcile before retrying';
    end if;
    if coalesce((v_audit_summary->>'legacy_deposit_revenue_records_classified')::integer,0)
         <> v_revenue_count
       or v_audit_summary->'legacy_deposit_records' is distinct from v_revenue_metadata
       or coalesce((v_audit_summary->>'advance_journals_found')::integer,-1) <> 0
       or coalesce((v_audit_summary->>'journal_created')::boolean,true) then
      raise exception 'Existing legacy classification audit metadata is incomplete or inconsistent';
    end if;
    return jsonb_build_object(
      'order_id',p_order_id,
      'order_number',v_order.order_number,
      'audit_log_id',v_audit_id,
      'revenue_record_count',v_revenue_count,
      'deposit_amount',v_revenue_total,
      'already_classified',true
    );
  end if;

  if exists (
    select 1 from public.revenue_records revenue
    where revenue.id = any(v_revenue_ids)
      and (
        revenue.test_classified_by is not null
        or revenue.test_classified_at is not null
        or revenue.test_classification_reason is not null
      )
  ) then
    raise exception 'Unclassified deposit records contain classification metadata; reconcile before retrying';
  end if;

  update public.revenue_records
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = now(),
        test_classification_reason = btrim(p_reason)
    where id = any(v_revenue_ids)
      and not is_test;
  if not found then
    raise exception 'No unclassified legacy deposit records were updated';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
    'classified_by',revenue.test_classified_by,
    'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',revenue.test_classification_reason
  ) order by revenue.id),'[]'::jsonb)
    into v_revenue_metadata
    from public.revenue_records revenue where revenue.id = any(v_revenue_ids);

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,
    'legacy_deposit_classified_test',v_order.order_status,v_order.order_status,
    v_order.total_amount,0,btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'legacy_deposit_revenue_ids',to_jsonb(v_revenue_ids),
      'legacy_deposit_revenue_records_classified',v_revenue_count,
      'legacy_deposit_amount',v_revenue_total,
      'legacy_deposit_records',v_revenue_metadata,
      'advance_journals_found',0,
      'journal_created',false
    )
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',v_order.id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'revenue_record_count',v_revenue_count,
    'deposit_amount',v_revenue_total,
    'already_classified',false
  );
end $$;

revoke all on function public.classify_legacy_rental_deposit_as_test(
  uuid,text,text,boolean,boolean,boolean,boolean
) from public, anon, authenticated;
grant execute on function public.classify_legacy_rental_deposit_as_test(
  uuid,text,text,boolean,boolean,boolean,boolean
) to authenticated;

create or replace function public.classify_legacy_rental_penalty_as_test(
  p_order_id uuid,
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
  v_penalty_ids uuid[];
  v_penalty_total numeric(14,2);
  v_penalty_count integer;
  v_classified_count integer;
  v_penalty_metadata jsonb;
  v_audit_id uuid;
  v_audit_actor uuid;
  v_audit_reason text;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify a legacy overdue penalty as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A classification reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that the penalty is test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order
    from public.rental_orders
    where id = p_order_id
    for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if exists (
    select 1 from public.rental_payments where order_id = p_order_id
  ) then
    raise exception 'Rental payments exist; reconcile or classify them through the separate payment workflow first';
  end if;
  if exists (
    select 1 from public.rental_order_refunds where order_id = p_order_id
  ) then
    raise exception 'A rental refund exists; reconcile its cash movement before classifying the penalty';
  end if;

  perform 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'overdue_penalty'
    order by revenue.id
    for update;

  if exists (
    select 1 from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'overdue_penalty'
      and lower(btrim(coalesce(revenue.notes,''))) <> 'overdue fee'
  ) then
    raise exception 'An overdue penalty has an unexpected note; reconcile it instead of classifying it';
  end if;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer,
         (count(*) filter (where revenue.is_test))::integer
    into v_penalty_ids,v_penalty_total,v_penalty_count,v_classified_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'overdue_penalty'
      and lower(btrim(coalesce(revenue.notes,''))) = 'overdue fee';

  if v_penalty_count = 0
     or exists (
       select 1 from public.revenue_records revenue
       where revenue.id = any(v_penalty_ids)
         and revenue.amount_recognized <= 0
     ) then
    raise exception 'Positive legacy overdue penalty records with the approved note are required';
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    where entry.source_id = any(v_penalty_ids)
  ) then
    raise exception 'A journal references an overdue penalty; reconcile its accounting separately';
  end if;

  if v_classified_count > 0 then
    if v_classified_count <> v_penalty_count
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_penalty_ids)
           and (
             revenue.test_classified_by is null
             or revenue.test_classified_at is null
             or nullif(btrim(revenue.test_classification_reason),'') is null
           )
       ) then
      raise exception 'Legacy penalty records are only partially or inconsistently classified; reconcile before retrying';
    end if;

    select coalesce(
      jsonb_agg(jsonb_build_object(
        'id',revenue.id,
        'amount',revenue.amount_recognized,
        'is_test',revenue.is_test,
        'classified_by',revenue.test_classified_by,
        'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
        'reason',revenue.test_classification_reason
      ) order by revenue.id),
      '[]'::jsonb
    )
      into v_penalty_metadata
      from public.revenue_records revenue
      where revenue.id = any(v_penalty_ids);

    select audit.id,audit.actor_id,audit.reason
      into v_audit_id,v_audit_actor,v_audit_reason
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'legacy_penalty_classified_test'
        and audit.financial_summary->'legacy_penalty_revenue_ids'
            = to_jsonb(v_penalty_ids)
        and coalesce(
          (audit.financial_summary->>'legacy_penalty_amount')::numeric,0
        ) = v_penalty_total
        and coalesce(
          (audit.financial_summary->>'legacy_penalty_records_classified')::integer,0
        ) = v_penalty_count
        and audit.financial_summary->'legacy_penalty_records'
            = v_penalty_metadata
      order by audit.occurred_at desc,audit.id desc
      limit 1;
    if v_audit_id is null
       or v_audit_actor is null
       or nullif(btrim(v_audit_reason),'') is null
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_penalty_ids)
           and (
             revenue.test_classified_by is distinct from v_audit_actor
             or revenue.test_classification_reason is distinct from v_audit_reason
           )
       ) then
      raise exception 'Existing legacy penalty classification lacks a complete matching audit record';
    end if;
    return jsonb_build_object(
      'order_id',p_order_id,
      'order_number',v_order.order_number,
      'audit_log_id',v_audit_id,
      'revenue_record_count',v_penalty_count,
      'penalty_amount',v_penalty_total,
      'already_classified',true
    );
  end if;

  if exists (
    select 1 from public.revenue_records revenue
    where revenue.id = any(v_penalty_ids)
      and (
        revenue.test_classified_by is not null
        or revenue.test_classified_at is not null
        or revenue.test_classification_reason is not null
      )
  ) then
    raise exception 'Unclassified penalty records contain classification metadata; reconcile before retrying';
  end if;

  update public.revenue_records
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = now(),
        test_classification_reason = btrim(p_reason)
    where id = any(v_penalty_ids)
      and not is_test;
  if not found then
    raise exception 'No unclassified legacy penalty records were updated';
  end if;

  select coalesce(
    jsonb_agg(jsonb_build_object(
      'id',revenue.id,
      'amount',revenue.amount_recognized,
      'is_test',revenue.is_test,
      'classified_by',revenue.test_classified_by,
      'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
      'reason',revenue.test_classification_reason
    ) order by revenue.id),
    '[]'::jsonb
  )
    into v_penalty_metadata
    from public.revenue_records revenue
    where revenue.id = any(v_penalty_ids);

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,
    resulting_status,total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,
    'legacy_penalty_classified_test',v_order.order_status,v_order.order_status,
    v_order.total_amount,0,btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'legacy_penalty_revenue_ids',to_jsonb(v_penalty_ids),
      'legacy_penalty_records_classified',v_penalty_count,
      'legacy_penalty_amount',v_penalty_total,
      'legacy_penalty_records',v_penalty_metadata,
      'journal_created',false
    )
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',p_order_id,
    'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,
    'revenue_record_count',v_penalty_count,
    'penalty_amount',v_penalty_total,
    'already_classified',false
  );
end $$;

revoke all on function public.classify_legacy_rental_penalty_as_test(
  uuid,text,text,boolean,boolean,boolean
) from public, anon, authenticated;
grant execute on function public.classify_legacy_rental_penalty_as_test(
  uuid,text,text,boolean,boolean,boolean
) to authenticated;

create or replace function public.classify_legacy_advance_journals_as_test(
  p_order_id uuid,
  p_order_number_confirmation text,
  p_reason text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_external_cash_movement boolean,
  p_confirm_deposit_test_data boolean,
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
  v_revenue_ids uuid[];
  v_revenue_total numeric(14,2);
  v_revenue_count integer;
  v_classified_count integer;
  v_journal_ids uuid[];
  v_journal_count integer;
  v_revenue_metadata jsonb;
  v_journal_snapshot jsonb;
  v_audit_id uuid;
  v_audit_actor uuid;
  v_audit_reason text;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify rental advance journals as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A classification reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_deposit_test_data is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that the deposit is test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.deposit_amount <= 0 then
    raise exception 'A positive recorded deposit is required';
  end if;
  if exists (select 1 from public.rental_order_refunds where order_id = p_order_id) then
    raise exception 'A refund exists; reconcile it before classifying advance journals';
  end if;
  if exists (
    select 1 from public.rental_payments payment
    where payment.order_id = p_order_id
      and (
        not payment.is_test
        or payment.test_classified_by is null
        or payment.test_classified_at is null
        or nullif(btrim(payment.test_classification_reason),'') is null
        or not exists (
          select 1 from public.rental_order_audit_log audit
          where audit.order_id = p_order_id
            and audit.action = 'payments_classified_test'
            and audit.actor_id = payment.test_classified_by
            and audit.reason = payment.test_classification_reason
            and audit.financial_summary->'payment_ids' @> to_jsonb(array[payment.id])
            and audit.financial_summary->'payment_records' @>
              jsonb_build_array(jsonb_build_object(
                'id',payment.id,'amount',payment.amount,'is_test',true,
                'classified_by',payment.test_classified_by,
                'classified_at',to_char(payment.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
                'reason',payment.test_classification_reason
              ))
            and coalesce((audit.financial_summary->>'journal_created')::boolean,true) = false
        )
      )
  ) then
    raise exception 'A payment exists without a complete test-classification audit';
  end if;

  perform 1 from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in ('dp / booking deposit','dp booking')
    order by revenue.id for update;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer,
         (count(*) filter (where revenue.is_test))::integer
    into v_revenue_ids,v_revenue_total,v_revenue_count,v_classified_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in ('dp / booking deposit','dp booking');
  if v_revenue_count = 0 or v_revenue_total <> v_order.deposit_amount
     or exists (
       select 1 from public.revenue_records revenue
       where revenue.id = any(v_revenue_ids)
         and revenue.amount_recognized <= 0
     ) then
    raise exception 'Deposit records must be positive and match deposit_amount exactly';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries entry
    where entry.source_id = any(v_revenue_ids)
      and entry.source_type <> 'rental_advance_receipt'
  ) then
    raise exception 'An unrecognized journal source references a deposit record';
  end if;
  if exists (
    select 1 from public.revenue_records revenue
    where revenue.id = any(v_revenue_ids)
      and not exists (
        select 1 from public.accounting_journal_entries entry
        where entry.source_type = 'rental_advance_receipt'
          and entry.source_id = revenue.id
      )
  ) then
    raise exception 'This RPC only classifies deposits with existing advance journals';
  end if;
  if exists (
    select 1
    from public.accounting_journal_entries entry
    join public.revenue_records revenue on revenue.id = entry.source_id
    where entry.source_type = 'rental_advance_receipt'
      and revenue.id = any(v_revenue_ids)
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
    raise exception 'An advance journal does not match cash and deposit liability accounts';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[]),
         count(*)::integer
    into v_journal_ids,v_journal_count
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_advance_receipt'
      and entry.source_id = any(v_revenue_ids);
  if v_journal_count <> v_revenue_count then
    raise exception 'Every deposit record must have exactly one validated advance journal';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
    'classified_by',revenue.test_classified_by,
    'classified_at',case when revenue.test_classified_at is null then null else
      to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US') end,
    'reason',revenue.test_classification_reason
  ) order by revenue.id),'[]'::jsonb)
    into v_revenue_metadata
    from public.revenue_records revenue where revenue.id = any(v_revenue_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',entry.id,'source_type',entry.source_type,'source_id',entry.source_id,
    'lines',(
      select coalesce(jsonb_agg(jsonb_build_object(
        'id',line.id,'account_code',account.account_code,
        'debit',line.debit,'credit',line.credit
      ) order by line.id),'[]'::jsonb)
      from public.accounting_journal_lines line
      join public.accounting_accounts account on account.id = line.account_id
      where line.journal_entry_id = entry.id
    )
  ) order by entry.id),'[]'::jsonb)
    into v_journal_snapshot
    from public.accounting_journal_entries entry where entry.id = any(v_journal_ids);

  if v_classified_count > 0 then
    if v_classified_count <> v_revenue_count
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_revenue_ids)
           and (
             revenue.test_classified_by is null
             or revenue.test_classified_at is null
             or nullif(btrim(revenue.test_classification_reason),'') is null
           )
       ) then
      raise exception 'Deposit records are only partially classified; reconcile before retrying';
    end if;
    select audit.id,audit.actor_id,audit.reason into v_audit_id,v_audit_actor,v_audit_reason
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'legacy_advance_journals_classified_test'
        and audit.financial_summary->'legacy_advance_revenue_ids' = to_jsonb(v_revenue_ids)
        and coalesce((audit.financial_summary->>'legacy_advance_amount')::numeric,0) = v_revenue_total
        and coalesce((audit.financial_summary->>'legacy_advance_revenue_records_classified')::integer,0) = v_revenue_count
        and audit.financial_summary->'legacy_advance_records' = v_revenue_metadata
        and audit.financial_summary->'journal_entries' = v_journal_snapshot
        and coalesce((audit.financial_summary->>'journal_entries_count')::integer,0) = v_journal_count
        and coalesce((audit.financial_summary->>'journal_created')::boolean,true) = false
      order by audit.occurred_at desc,audit.id desc limit 1;
    if v_audit_id is null or v_audit_actor is null
       or nullif(btrim(v_audit_reason),'') is null
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_revenue_ids)
           and (
             revenue.test_classified_by is distinct from v_audit_actor
             or revenue.test_classification_reason is distinct from v_audit_reason
           )
       ) then
      raise exception 'Existing advance classification lacks a complete matching audit';
    end if;
    return jsonb_build_object(
      'order_id',p_order_id,'order_number',v_order.order_number,
      'audit_log_id',v_audit_id,'revenue_record_count',v_revenue_count,
      'deposit_amount',v_revenue_total,'already_classified',true
    );
  end if;
  if exists (
    select 1 from public.revenue_records revenue
    where revenue.id = any(v_revenue_ids)
      and (
        revenue.test_classified_by is not null
        or revenue.test_classified_at is not null
        or revenue.test_classification_reason is not null
      )
  ) then
    raise exception 'Unclassified deposit records contain classification metadata';
  end if;

  update public.revenue_records
    set is_test = true,
        test_classified_by = auth.uid(),
        test_classified_at = now(),
        test_classification_reason = btrim(p_reason)
    where id = any(v_revenue_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
    'classified_by',revenue.test_classified_by,
    'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',revenue.test_classification_reason
  ) order by revenue.id),'[]'::jsonb)
    into v_revenue_metadata
    from public.revenue_records revenue where revenue.id = any(v_revenue_ids);

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,resulting_status,
    total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,
    'legacy_advance_journals_classified_test',v_order.order_status,v_order.order_status,
    v_order.total_amount,0,btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'legacy_advance_revenue_ids',to_jsonb(v_revenue_ids),
      'legacy_advance_revenue_records_classified',v_revenue_count,
      'legacy_advance_amount',v_revenue_total,
      'legacy_advance_records',v_revenue_metadata,
      'journal_entries_count',v_journal_count,
      'journal_entries',v_journal_snapshot,
      'journal_created',false
    )
  ) returning id into v_audit_id;

  return jsonb_build_object(
    'order_id',p_order_id,'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,'revenue_record_count',v_revenue_count,
    'deposit_amount',v_revenue_total,'already_classified',false
  );
end $$;

revoke all on function public.classify_legacy_advance_journals_as_test(
  uuid,text,text,boolean,boolean,boolean,boolean
) from public, anon, authenticated;
grant execute on function public.classify_legacy_advance_journals_as_test(
  uuid,text,text,boolean,boolean,boolean,boolean
) to authenticated;

create or replace function public.classify_rental_completion_as_test(
  p_order_id uuid,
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
  v_journal_ids uuid[];
  v_journal_count integer;
  v_journal_snapshot jsonb;
  v_audit_id uuid;
  v_debits numeric(14,2);
  v_credits numeric(14,2);
  v_invalid_lines integer;
  v_receivable_amount numeric(14,2);
  v_completion_revenue_ids uuid[];
  v_completion_revenue_total numeric(14,2);
  v_completion_revenue_count integer;
  v_completion_revenue_classified integer;
  v_completion_revenue_metadata jsonb;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may classify a rental completion journal as test data';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A classification reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that the completion is test data, no actual cash moved, and no official report was published';
  end if;
  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_number is distinct from btrim(p_order_number_confirmation) then
    raise exception 'The order number confirmation does not match';
  end if;
  if v_order.order_status <> 'completed' then
    raise exception 'Only a completed rental can have a completion journal';
  end if;
  if exists (
    select 1 from public.rental_payments
    where order_id = p_order_id and not is_test
  ) or exists (
    select 1 from public.rental_order_refunds where order_id = p_order_id
  ) then
    raise exception 'Actual or unclassified payments/refunds exist; reconcile them before classifying completion';
  end if;
  if exists (
    select 1
    from public.rental_payments payment
    where payment.order_id = p_order_id
      and not exists (
        select 1 from public.rental_order_audit_log audit
        where audit.order_id = p_order_id
          and audit.action = 'payments_classified_test'
          and audit.actor_id = payment.test_classified_by
          and audit.reason = payment.test_classification_reason
          and audit.financial_summary->'payment_ids' @> to_jsonb(array[payment.id])
          and coalesce((audit.financial_summary->>'payment_count')::integer,0)
              = jsonb_array_length(audit.financial_summary->'payment_ids')
          and audit.financial_summary->'payment_records' @>
            jsonb_build_array(jsonb_build_object(
              'id',payment.id,
              'amount',payment.amount,
              'is_test',true,
              'classified_by',payment.test_classified_by,
              'classified_at',to_char(payment.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
              'reason',payment.test_classification_reason
            ))
          and coalesce((audit.financial_summary->>'journal_created')::boolean,true) = false
      )
  ) then
    raise exception 'A test payment has no matching classification audit';
  end if;
  if exists (
    select 1 from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type <> 'overdue_penalty'
      and not (
        revenue.revenue_type = 'earned_revenue'
        and revenue.notes = 'Rental completion revenue'
      )
      and not revenue.is_test
  ) then
    raise exception 'Unclassified revenue exists; classify and audit each source before completion';
  end if;
  if exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and not (
        revenue.revenue_type = 'earned_revenue'
        and revenue.notes = 'Rental completion revenue'
      )
      and (
        not revenue.is_test
        or revenue.test_classified_by is null
        or revenue.test_classified_at is null
        or nullif(btrim(revenue.test_classification_reason),'') is null
        or not exists (
          select 1
          from public.rental_order_audit_log audit
          where audit.order_id = p_order_id
            and audit.actor_id = revenue.test_classified_by
            and audit.reason = revenue.test_classification_reason
            and case
              when revenue.revenue_type = 'overdue_penalty' then
                audit.action = 'legacy_penalty_classified_test'
                and audit.financial_summary->'legacy_penalty_revenue_ids'
                    @> to_jsonb(array[revenue.id])
              when revenue.revenue_type in ('unearned_revenue','earned_revenue')
                   and lower(btrim(coalesce(revenue.notes,'')))
                     in ('dp / booking deposit','dp booking')
                   and exists (
                     select 1 from public.accounting_journal_entries entry
                     where entry.source_type = 'rental_advance_receipt'
                       and entry.source_id = revenue.id
                   ) then
                audit.action = 'legacy_advance_journals_classified_test'
                and audit.financial_summary->'legacy_advance_revenue_ids'
                    @> to_jsonb(array[revenue.id])
              when revenue.revenue_type in ('unearned_revenue','earned_revenue')
                   and lower(btrim(coalesce(revenue.notes,'')))
                     in ('dp / booking deposit','dp booking') then
                audit.action = 'legacy_deposit_classified_test'
                and audit.financial_summary->'legacy_deposit_revenue_ids'
                    @> to_jsonb(array[revenue.id])
              else false
            end
        )
      )
  ) then
    raise exception 'Revenue classification evidence is incomplete or does not match its source';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[]),
         count(*)::integer
    into v_journal_ids,v_journal_count
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_completion'
      and entry.source_id = p_order_id;
  if v_journal_count <> 1 then
    raise exception 'Exactly one rental completion journal is required';
  end if;

  select coalesce(sum(line.debit),0),coalesce(sum(line.credit),0),
         count(*) filter (where
           (account.account_code in ('2101','1201') and line.debit > 0 and line.credit = 0)
           or (account.account_code = '4101' and line.credit > 0 and line.debit = 0)
         )::integer
    into v_debits,v_credits,v_invalid_lines
    from public.accounting_journal_lines line
    join public.accounting_accounts account on account.id = line.account_id
    where line.journal_entry_id = any(v_journal_ids);
  if v_debits <= 0 or v_debits <> v_credits or v_credits <> v_order.total_amount
     or v_invalid_lines <> (
       select count(*) from public.accounting_journal_lines
       where journal_entry_id = any(v_journal_ids)
     ) then
    raise exception 'Completion journal does not match the rental completion structure and total';
  end if;

  select coalesce(sum(line.debit),0)
    into v_receivable_amount
    from public.accounting_journal_lines line
    join public.accounting_accounts account on account.id = line.account_id
    where line.journal_entry_id = any(v_journal_ids)
      and account.account_code = '1201';
  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer,
         (count(*) filter (where revenue.is_test))::integer
    into v_completion_revenue_ids,v_completion_revenue_total,
         v_completion_revenue_count,v_completion_revenue_classified
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'earned_revenue'
      and revenue.notes = 'Rental completion revenue';
  if v_completion_revenue_total <> v_receivable_amount then
    raise exception 'Completion revenue records do not match the receivable portion of the completion journal';
  end if;
  if v_completion_revenue_classified > 0 and (
    v_completion_revenue_classified <> v_completion_revenue_count
    or exists (
      select 1 from public.revenue_records revenue
      where revenue.id = any(v_completion_revenue_ids)
        and (
          revenue.test_classified_by is null
          or revenue.test_classified_at is null
          or nullif(btrim(revenue.test_classification_reason),'') is null
        )
    )
  ) then
    raise exception 'Completion revenue is partially or inconsistently classified';
  end if;
  if v_completion_revenue_classified = 0 and exists (
    select 1 from public.revenue_records revenue
    where revenue.id = any(v_completion_revenue_ids)
      and (
        revenue.test_classified_by is not null
        or revenue.test_classified_at is not null
        or revenue.test_classification_reason is not null
      )
  ) then
    raise exception 'Unclassified completion revenue contains classification metadata';
  end if;
  if v_completion_revenue_classified = 0 and v_completion_revenue_count > 0 then
    update public.revenue_records
      set is_test = true,
          test_classified_by = auth.uid(),
          test_classified_at = now(),
          test_classification_reason = btrim(p_reason)
      where id = any(v_completion_revenue_ids);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
    'classified_by',revenue.test_classified_by,
    'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
    'reason',revenue.test_classification_reason
  ) order by revenue.id),'[]'::jsonb)
    into v_completion_revenue_metadata
    from public.revenue_records revenue
    where revenue.id = any(v_completion_revenue_ids);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',entry.id,'source_type',entry.source_type,'source_id',entry.source_id,
    'lines',(
      select coalesce(jsonb_agg(jsonb_build_object(
        'id',line.id,'account_code',account.account_code,
        'debit',line.debit,'credit',line.credit
      ) order by line.id),'[]'::jsonb)
      from public.accounting_journal_lines line
      join public.accounting_accounts account on account.id = line.account_id
      where line.journal_entry_id = entry.id
    )
  ) order by entry.id),'[]'::jsonb)
    into v_journal_snapshot
    from public.accounting_journal_entries entry where entry.id = any(v_journal_ids);

  select audit.id into v_audit_id
    from public.rental_order_audit_log audit
    where audit.order_id = p_order_id
      and audit.action = 'rental_completion_classified_test'
      and audit.actor_id is not null
      and nullif(btrim(audit.reason),'') is not null
      and audit.financial_summary->'completion_journal_entry_ids' = to_jsonb(v_journal_ids)
      and audit.financial_summary->'journal_entries' = v_journal_snapshot
      and audit.financial_summary->'completion_revenue_record_ids' = to_jsonb(v_completion_revenue_ids)
      and coalesce((audit.financial_summary->>'completion_revenue_amount')::numeric,0) = v_completion_revenue_total
      and coalesce((audit.financial_summary->>'completion_revenue_count')::integer,0) = v_completion_revenue_count
      and audit.financial_summary->'completion_revenue_records' = v_completion_revenue_metadata
      and coalesce((audit.financial_summary->>'journal_entries_count')::integer,0) = v_journal_count
      and coalesce((audit.financial_summary->>'completion_total')::numeric,0) = v_credits
      and coalesce((audit.financial_summary->>'journal_created')::boolean,true) = false
    order by audit.occurred_at desc,audit.id desc
    limit 1;
  if v_audit_id is not null then
    return jsonb_build_object(
      'order_id',p_order_id,'order_number',v_order.order_number,
      'audit_log_id',v_audit_id,'already_classified',true
    );
  end if;
  if v_completion_revenue_classified > 0 then
    raise exception 'Existing completion revenue classification lacks a complete matching audit';
  end if;

  insert into public.rental_order_audit_log(
    order_id,order_number,customer_name,action,previous_status,resulting_status,
    total_amount,recorded_payments,reason,actor_id,financial_summary
  ) values (
    v_order.id,v_order.order_number,v_order.customer_name,
    'rental_completion_classified_test',v_order.order_status,v_order.order_status,
    v_order.total_amount,0,btrim(p_reason),auth.uid(),
    jsonb_build_object(
      'completion_journal_entry_ids',to_jsonb(v_journal_ids),
      'journal_entries_count',v_journal_count,
      'journal_entries',v_journal_snapshot,
      'completion_total',v_credits,
      'completion_revenue_record_ids',to_jsonb(v_completion_revenue_ids),
      'completion_revenue_amount',v_completion_revenue_total,
      'completion_revenue_count',v_completion_revenue_count,
      'completion_revenue_records',v_completion_revenue_metadata,
      'journal_created',false
    )
  ) returning id into v_audit_id;
  return jsonb_build_object(
    'order_id',p_order_id,'order_number',v_order.order_number,
    'audit_log_id',v_audit_id,'already_classified',false
  );
end $$;

revoke all on function public.classify_rental_completion_as_test(
  uuid,text,text,boolean,boolean,boolean
) from public, anon, authenticated;
grant execute on function public.classify_rental_completion_as_test(
  uuid,text,text,boolean,boolean,boolean
) to authenticated;

drop function if exists public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean
);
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
  v_order public.rental_orders%rowtype;
  v_revenue_ids uuid[];
  v_payment_ids uuid[];
  v_advance_revenue_ids uuid[];
  v_legacy_revenue_ids uuid[];
  v_penalty_ids uuid[];
  v_journal_ids uuid[];
  v_payment_total numeric(14,2);
  v_revenue_total numeric(14,2);
  v_advance_total numeric(14,2);
  v_journaled_advance_total numeric(14,2);
  v_legacy_advance_total numeric(14,2);
  v_penalty_total numeric(14,2);
  v_penalty_metadata jsonb;
  v_completion_ids uuid[];
  v_completion_snapshot jsonb;
  v_completion_revenue_metadata jsonb;
  v_line_summary jsonb;
  v_audit_id uuid;
  v_existing_order_number text;
  v_existing_reason text;
  v_existing_summary jsonb;
  v_line_count integer;
  v_revenue_count integer;
  v_payment_count integer;
  v_advance_count integer;
  v_journaled_advance_count integer;
  v_legacy_advance_count integer;
  v_penalty_count integer;
  v_penalty_classified_count integer;
  v_item_count integer;
  v_inventory_released integer := 0;
  v_inventory_item record;
  v_summary jsonb;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may permanently delete an erroneous rental order';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'A deletion reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that this is erroneous test data, no actual cash moved, and no official report was published';
  end if;

  select * into v_order
    from public.rental_orders
    where id = p_order_id
    for update;
  if not found then
    select audit.id,audit.order_number,audit.reason,audit.financial_summary
      into v_audit_id,v_existing_order_number,v_existing_reason,v_existing_summary
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'hard_delete'
      order by audit.occurred_at desc,audit.id desc
      limit 1;
    if not found then raise exception 'Rental order was not found'; end if;
    if v_existing_order_number is distinct from btrim(p_order_number_confirmation)
       or v_existing_reason is distinct from btrim(p_reason) then
      raise exception 'The order number or reason does not match the recorded deletion';
    end if;
    if p_confirm_deposit_test_data is distinct from true
       or p_confirm_penalty_test_data is distinct from true
       or p_confirm_equipment_returned is distinct from true then
      raise exception 'All recorded hard-delete confirmations are required for an idempotent retry';
    end if;
    return jsonb_build_object(
      'order_id',p_order_id,
      'order_number',v_existing_order_number,
      'audit_log_id',v_audit_id,
      'deleted',v_existing_summary,
      'already_deleted',true
    );
  end if;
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
  select coalesce(array_agg(id order by id),array[]::uuid[]),count(*)::integer
    into v_revenue_ids,v_revenue_count
    from public.revenue_records
    where order_id = p_order_id;
  select coalesce(array_agg(id order by id),array[]::uuid[]),
         coalesce(sum(amount),0),count(*)::integer
    into v_payment_ids,v_payment_total,v_payment_count
    from public.rental_payments
    where order_id = p_order_id;
  if exists (
    select 1 from public.rental_payments
    where order_id = p_order_id and not is_test
  ) then
    raise exception 'An actual or unclassified rental payment exists; classify only proven simulation payments or use accounting correction';
  end if;
  if exists (
    select 1
    from public.rental_payments payment
    where payment.order_id = p_order_id
      and not exists (
        select 1
        from public.rental_order_audit_log audit
        where audit.order_id = p_order_id
          and audit.action = 'payments_classified_test'
          and audit.actor_id = payment.test_classified_by
          and audit.reason = payment.test_classification_reason
          and audit.financial_summary->'payment_ids' @> to_jsonb(array[payment.id])
          and coalesce((audit.financial_summary->>'payment_count')::integer,0)
              = jsonb_array_length(audit.financial_summary->'payment_ids')
          and audit.financial_summary->'payment_records' @>
            jsonb_build_array(jsonb_build_object(
              'id',payment.id,
              'amount',payment.amount,
              'is_test',true,
              'classified_by',payment.test_classified_by,
              'classified_at',to_char(payment.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
              'reason',payment.test_classification_reason
            ))
          and coalesce((audit.financial_summary->>'journal_created')::boolean,true) = false
      )
  ) then
    raise exception 'A test payment lacks a complete matching classification audit';
  end if;

  select coalesce(array_agg(distinct entry.source_id order by entry.source_id),array[]::uuid[])
    into v_advance_revenue_ids
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_advance_receipt'
      and entry.source_id = any(v_revenue_ids);
  select coalesce(sum(revenue.amount_recognized),0),count(*)::integer
    into v_journaled_advance_total,v_journaled_advance_count
    from public.revenue_records revenue
    where revenue.id = any(v_advance_revenue_ids)
      and revenue.order_id = p_order_id;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer
    into v_legacy_revenue_ids,v_legacy_advance_total,v_legacy_advance_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type in ('unearned_revenue','earned_revenue')
      and lower(btrim(coalesce(revenue.notes,''))) in (
          'dp / booking deposit',
          'dp booking'
      )
      and not exists (
          select 1
          from public.accounting_journal_entries entry
          where entry.source_id = revenue.id
      );

  if v_legacy_advance_count > 0 and (
    exists (
      select 1 from public.revenue_records revenue
      where revenue.id = any(v_legacy_revenue_ids)
        and (
          not revenue.is_test
          or revenue.amount_recognized <= 0
          or revenue.revenue_type not in ('unearned_revenue','earned_revenue')
          or lower(btrim(coalesce(revenue.notes,''))) not in (
            'dp / booking deposit',
            'dp booking'
          )
          or revenue.test_classified_by is null
          or revenue.test_classified_at is null
          or nullif(btrim(revenue.test_classification_reason),'') is null
        )
    )
    or not exists (
      select 1
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'legacy_deposit_classified_test'
        and audit.financial_summary->'legacy_deposit_revenue_ids'
            = to_jsonb(v_legacy_revenue_ids)
        and coalesce(
          (audit.financial_summary->>'legacy_deposit_amount')::numeric,0
        ) = v_legacy_advance_total
        and coalesce(
          (audit.financial_summary->>'legacy_deposit_revenue_records_classified')::integer,0
        ) = v_legacy_advance_count
        and audit.financial_summary->'legacy_deposit_records' = (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
            'classified_by',revenue.test_classified_by,
            'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
            'reason',revenue.test_classification_reason
          ) order by revenue.id),'[]'::jsonb)
          from public.revenue_records revenue
          where revenue.id = any(v_legacy_revenue_ids)
        )
        and coalesce(
          (audit.financial_summary->>'advance_journals_found')::integer,-1
        ) = 0
        and coalesce(
          (audit.financial_summary->>'journal_created')::boolean,true
        ) = false
        and audit.actor_id is not null
        and nullif(btrim(audit.reason),'') is not null
        and not exists (
          select 1
          from public.revenue_records revenue
          where revenue.id = any(v_legacy_revenue_ids)
            and (
              revenue.test_classified_by is distinct from audit.actor_id
              or revenue.test_classification_reason is distinct from audit.reason
            )
        )
    )
    or exists (
      select 1 from public.accounting_journal_entries entry
      where entry.source_id = any(v_legacy_revenue_ids)
    )
  ) then
    raise exception 'A journal-missing deposit requires a complete audited legacy test classification and must have no linked journal';
  end if;

  select coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]),
         coalesce(sum(revenue.amount_recognized),0),
         count(*)::integer,
         (count(*) filter (where revenue.is_test))::integer
    into v_penalty_ids,v_penalty_total,v_penalty_count,v_penalty_classified_count
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'overdue_penalty';

  if v_penalty_count > 0 then
    if p_confirm_penalty_test_data is distinct from true then
      raise exception 'Confirm that every overdue penalty is simulation-only before hard deletion';
    end if;
    if exists (
      select 1 from public.revenue_records revenue
      where revenue.id = any(v_penalty_ids)
        and (
          lower(btrim(coalesce(revenue.notes,''))) <> 'overdue fee'
          or revenue.amount_recognized <= 0
        )
    ) then
      raise exception 'An overdue penalty has an unexpected note or amount; reconcile it instead of deleting the order';
    end if;
    if exists (
      select 1 from public.accounting_journal_entries entry
      where entry.source_id = any(v_penalty_ids)
    ) then
      raise exception 'A journal references an overdue penalty; reconcile its accounting separately';
    end if;
    if v_penalty_classified_count <> v_penalty_count
       or exists (
         select 1 from public.revenue_records revenue
         where revenue.id = any(v_penalty_ids)
           and (
             not revenue.is_test
             or revenue.test_classified_by is null
             or revenue.test_classified_at is null
             or nullif(btrim(revenue.test_classification_reason),'') is null
           )
       ) then
      raise exception 'Every overdue penalty must have a complete audited legacy test classification before deletion';
    end if;

    select coalesce(
      jsonb_agg(jsonb_build_object(
        'id',revenue.id,
        'amount',revenue.amount_recognized,
        'is_test',revenue.is_test,
        'classified_by',revenue.test_classified_by,
        'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
        'reason',revenue.test_classification_reason
      ) order by revenue.id),
      '[]'::jsonb
    )
      into v_penalty_metadata
      from public.revenue_records revenue
      where revenue.id = any(v_penalty_ids);

    if not exists (
      select 1
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'legacy_penalty_classified_test'
        and audit.financial_summary->'legacy_penalty_revenue_ids'
            = to_jsonb(v_penalty_ids)
        and coalesce(
          (audit.financial_summary->>'legacy_penalty_amount')::numeric,0
        ) = v_penalty_total
        and coalesce(
          (audit.financial_summary->>'legacy_penalty_records_classified')::integer,0
        ) = v_penalty_count
        and audit.financial_summary->'legacy_penalty_records'
            = v_penalty_metadata
        and audit.actor_id is not null
        and nullif(btrim(audit.reason),'') is not null
        and not exists (
          select 1
          from public.revenue_records revenue
          where revenue.id = any(v_penalty_ids)
            and (
              revenue.test_classified_by is distinct from audit.actor_id
              or revenue.test_classification_reason is distinct from audit.reason
            )
        )
    ) then
      raise exception 'Overdue penalty classification is missing a complete matching audit record';
    end if;
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    join public.revenue_records revenue on revenue.id = entry.source_id
    where entry.source_type = 'rental_advance_receipt'
      and revenue.order_id = p_order_id
      and (
        revenue.revenue_type not in ('unearned_revenue','earned_revenue')
        or lower(btrim(coalesce(revenue.notes,''))) not in (
          'dp / booking deposit',
          'dp booking'
        )
        or revenue.amount_recognized <= 0
      )
  ) then
    raise exception 'An advance journal is linked to a non-deposit or non-positive revenue record; reconcile before deletion';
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

  if exists (
    select 1
    from public.accounting_journal_entries entry
    join public.revenue_records revenue on revenue.id = entry.source_id
    where entry.source_type = 'rental_advance_receipt'
      and revenue.order_id = p_order_id
      and (
        not revenue.is_test
        or revenue.test_classified_by is null
        or revenue.test_classified_at is null
        or nullif(btrim(revenue.test_classification_reason),'') is null
        or not exists (
          select 1
          from public.rental_order_audit_log audit
          where audit.order_id = p_order_id
            and audit.action = 'legacy_advance_journals_classified_test'
            and audit.actor_id = revenue.test_classified_by
            and audit.reason = revenue.test_classification_reason
            and audit.financial_summary->'legacy_advance_revenue_ids'
                @> to_jsonb(array[revenue.id])
            and coalesce(
              (audit.financial_summary->>'legacy_advance_amount')::numeric,0
            ) = v_journaled_advance_total
            and coalesce(
              (audit.financial_summary->>'legacy_advance_revenue_records_classified')::integer,0
            ) = v_journaled_advance_count
            and coalesce(
              (audit.financial_summary->>'journal_created')::boolean,true
            ) = false
        )
      )
  ) then
    raise exception 'A journaled deposit lacks a complete explicit classification audit';
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line on line.journal_entry_id = entry.id
    join public.revenue_records revenue on revenue.id = entry.source_id
    where entry.source_type = 'rental_advance_receipt'
      and revenue.order_id = p_order_id
      and not public.has_audited_test_journal_line(entry.id,line.id)
  ) then
    raise exception 'A journaled deposit line lacks matching audit evidence';
  end if;

  v_advance_total := v_journaled_advance_total + v_legacy_advance_total;
  v_advance_count := v_journaled_advance_count + v_legacy_advance_count;
  if v_order.deposit_amount > 0 then
    if v_advance_count = 0 or v_advance_total <> v_order.deposit_amount then
      raise exception 'Deposit records and verified journal/classification sources do not reconcile; reconcile the rental before deletion';
    end if;
  elsif v_advance_count > 0 then
    raise exception 'Deposit records or journals exist while the rental deposit is zero; reconcile before deletion';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[])
    into v_completion_ids
    from public.accounting_journal_entries entry
    where entry.source_type = 'rental_completion'
      and entry.source_id = p_order_id;
  if cardinality(v_completion_ids) = 0 and exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and revenue.revenue_type = 'earned_revenue'
      and revenue.notes = 'Rental completion revenue'
  ) then
    raise exception 'Completion revenue without its source journal must be reconciled before deletion';
  end if;
  if cardinality(v_completion_ids) > 0 then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id',entry.id,'source_type',entry.source_type,'source_id',entry.source_id,
      'lines',(
        select coalesce(jsonb_agg(jsonb_build_object(
          'id',line.id,'account_code',account.account_code,
          'debit',line.debit,'credit',line.credit
        ) order by line.id),'[]'::jsonb)
        from public.accounting_journal_lines line
        join public.accounting_accounts account on account.id = line.account_id
        where line.journal_entry_id = entry.id
      )
    ) order by entry.id),'[]'::jsonb)
      into v_completion_snapshot
      from public.accounting_journal_entries entry
      where entry.id = any(v_completion_ids);

    select coalesce(jsonb_agg(jsonb_build_object(
      'id',revenue.id,'amount',revenue.amount_recognized,'is_test',revenue.is_test,
      'classified_by',revenue.test_classified_by,
      'classified_at',to_char(revenue.test_classified_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
      'reason',revenue.test_classification_reason
    ) order by revenue.id),'[]'::jsonb)
      into v_completion_revenue_metadata
      from public.revenue_records revenue
      where revenue.order_id = p_order_id
        and revenue.revenue_type = 'earned_revenue'
        and revenue.notes = 'Rental completion revenue';

    if not exists (
      select 1
      from public.rental_order_audit_log audit
      where audit.order_id = p_order_id
        and audit.action = 'rental_completion_classified_test'
        and audit.actor_id is not null
        and nullif(btrim(audit.reason),'') is not null
        and audit.financial_summary->'completion_journal_entry_ids'
            = to_jsonb(v_completion_ids)
        and audit.financial_summary->'journal_entries' = v_completion_snapshot
        and audit.financial_summary->'completion_revenue_record_ids' = (
          select to_jsonb(coalesce(array_agg(revenue.id order by revenue.id),array[]::uuid[]))
          from public.revenue_records revenue
          where revenue.order_id = p_order_id
            and revenue.revenue_type = 'earned_revenue'
            and revenue.notes = 'Rental completion revenue'
        )
        and audit.financial_summary->'completion_revenue_records' = v_completion_revenue_metadata
        and coalesce(
          (audit.financial_summary->>'completion_revenue_amount')::numeric,0
        ) = (
          select coalesce(sum(revenue.amount_recognized),0)
          from public.revenue_records revenue
          where revenue.order_id = p_order_id
            and revenue.revenue_type = 'earned_revenue'
            and revenue.notes = 'Rental completion revenue'
        )
        and coalesce(
          (audit.financial_summary->>'completion_revenue_count')::integer,0
        ) = (
          select count(*)::integer
          from public.revenue_records revenue
          where revenue.order_id = p_order_id
            and revenue.revenue_type = 'earned_revenue'
            and revenue.notes = 'Rental completion revenue'
        )
        and coalesce(
          (audit.financial_summary->>'journal_entries_count')::integer,0
        ) = cardinality(v_completion_ids)
        and coalesce(
          (audit.financial_summary->>'completion_total')::numeric,0
        ) = v_order.total_amount
        and coalesce(
          (audit.financial_summary->>'journal_created')::boolean,true
        ) = false
    ) then
      raise exception 'Rental completion journal lacks a complete matching classification audit';
    end if;
  end if;

  if exists (
    select 1
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line on line.journal_entry_id = entry.id
    where entry.source_type = 'rental_completion'
      and entry.source_id = p_order_id
      and not public.has_audited_test_journal_line(entry.id,line.id)
  ) then
    raise exception 'A rental completion journal lacks a matching explicit classification audit';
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
      or (entry.source_type = 'rental_advance_receipt'
          and entry.source_id = any(v_revenue_ids))
      or (entry.source_type = 'rental_payment' and entry.source_id = any(v_payment_ids))
    )
  ) then
    raise exception 'Unexpected or manual journal sources reference this order; reconcile them before deletion';
  end if;

  if exists (
    select 1
    from public.revenue_records revenue
    where revenue.order_id = p_order_id
      and (
        revenue.is_test is distinct from true
        or revenue.test_classified_by is null
        or revenue.test_classified_at is null
        or nullif(btrim(revenue.test_classification_reason),'') is null
        or not coalesce(
          (
            (
              revenue.revenue_type in ('unearned_revenue','earned_revenue')
              and lower(btrim(coalesce(revenue.notes,''))) in (
                'dp / booking deposit',
                'dp booking'
              )
            )
            or (
              revenue.revenue_type = 'overdue_penalty'
              and lower(btrim(coalesce(revenue.notes,''))) = 'overdue fee'
            )
            or (
              revenue.revenue_type = 'earned_revenue'
              and revenue.notes = 'Rental completion revenue'
            )
          ),
          false
        )
      )
  ) then
    raise exception 'Every revenue record must match an approved test category and have complete classification metadata';
  end if;

  select coalesce(array_agg(entry.id order by entry.id),array[]::uuid[])
    into v_journal_ids
    from public.accounting_journal_entries entry
    where (entry.source_type = 'rental_completion' and entry.source_id = p_order_id)
       or (entry.source_type = 'rental_advance_receipt'
           and entry.source_id = any(v_revenue_ids))
       or (entry.source_type = 'rental_payment' and entry.source_id = any(v_payment_ids));
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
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
    'legacy_deposit_records_classified_as_test',v_legacy_advance_count,
    'legacy_deposit_amount_classified_as_test',v_legacy_advance_total,
    'legacy_penalty_records_classified_as_test',v_penalty_count,
    'legacy_penalty_amount_classified_as_test',v_penalty_total,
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
  uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
) from public, anon;
grant execute on function public.hard_delete_erroneous_rental_order(
  uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean
) to authenticated;

commit;
notify pgrst, 'reload schema';
