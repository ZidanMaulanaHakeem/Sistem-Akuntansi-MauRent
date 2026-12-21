-- General, audited transaction-date corrections with separate as-issued and
-- as-adjusted report bases. Date-only corrections never create balancing-no-op
-- journal pairs; rental recognition remains derived from service end date.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.rental_order_refunds') is null
     or to_regclass('public.equipment_maintenances') is null
     or to_regclass('public.rental_transaction_date_audit_log') is null
     or to_regclass('public.rental_accounting_date_adjustments') is null
     or to_regclass('public.accounting_periods') is null
     or to_regclass('public.accounting_period_audit_log') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regprocedure('public.current_app_role()') is null then
    raise exception 'Apply rental transaction-period and estimated-date migrations first';
  end if;
  if exists (
    select 1
    from (values
      ('accounting_periods','is_published'),
      ('revenue_records','transaction_date_is_estimated'),
      ('revenue_records','transaction_date_estimate_reason'),
      ('rental_payments','paid_at_is_estimated'),
      ('rental_payments','paid_at_estimate_reason'),
      ('rental_order_refunds','revenue_record_id')
    ) as required(table_name,column_name)
    where not exists (
      select 1 from information_schema.columns actual
      where actual.table_schema='public'
        and actual.table_name=required.table_name
        and actual.column_name=required.column_name
    )
  ) then
    raise exception 'Apply migrations 2400 and 2500 with the required period and date-evidence columns first';
  end if;
end $$;

alter table public.rental_order_refunds
  add column if not exists refunded_at_is_estimated boolean not null default false,
  add column if not exists refunded_at_estimate_reason text;
alter table public.equipment_maintenances
  add column if not exists completion_date_is_estimated boolean not null default false,
  add column if not exists completion_date_estimate_reason text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.rental_order_refunds'::regclass
      and conname='rental_order_refunds_date_estimate_check'
  ) then
    alter table public.rental_order_refunds
      add constraint rental_order_refunds_date_estimate_check
      check (
        (refunded_at_is_estimated and nullif(btrim(refunded_at_estimate_reason),'') is not null)
        or (not refunded_at_is_estimated and refunded_at_estimate_reason is null)
      );
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.equipment_maintenances'::regclass
      and conname='equipment_maintenances_completion_estimate_check'
  ) then
    alter table public.equipment_maintenances
      add constraint equipment_maintenances_completion_estimate_check
      check (
        (completion_date_is_estimated and nullif(btrim(completion_date_estimate_reason),'') is not null)
        or (not completion_date_is_estimated and completion_date_estimate_reason is null)
      );
  end if;
end $$;

alter table public.rental_transaction_date_audit_log
  drop constraint if exists rental_transaction_date_audit_log_source_type_check;
alter table public.rental_transaction_date_audit_log
  add constraint rental_transaction_date_audit_log_source_type_check
  check (source_type in ('deposit','settlement','refund','penalty','maintenance','rental_income'));
alter table public.rental_transaction_date_audit_log
  alter column order_id drop not null,
  alter column order_number drop not null,
  alter column actor_id drop not null;

create table if not exists public.rental_transaction_date_adjustment_queue (
  id uuid primary key default gen_random_uuid(),
  audit_log_id uuid not null unique
    references public.rental_transaction_date_audit_log(id) on delete restrict,
  source_type text not null,
  source_id uuid not null,
  original_journal_entry_id uuid not null
    references public.accounting_journal_entries(id) on delete restrict,
  status text not null default 'pending_approval'
    check (status in ('pending_approval','approved','posted','rejected','legacy_posted')),
  adjustment_date date,
  reversal_journal_entry_id uuid
    references public.accounting_journal_entries(id) on delete restrict,
  replacement_journal_entry_id uuid
    references public.accounting_journal_entries(id) on delete restrict,
  reason text not null,
  approved_by uuid references auth.users(id),
  approved_at timestamptz,
  approval_reason text,
  posting_reason text,
  actor_id uuid references auth.users(id),
  created_at timestamptz not null default now(),
  posted_at timestamptz,
  posted_by uuid references auth.users(id),
  rejected_by uuid references auth.users(id),
  rejected_at timestamptz,
  rejection_reason text
);
alter table public.rental_transaction_date_adjustment_queue
  add column if not exists approved_by uuid references auth.users(id),
  add column if not exists approved_at timestamptz,
  add column if not exists approval_reason text,
  add column if not exists rejected_by uuid references auth.users(id),
  add column if not exists rejected_at timestamptz,
  add column if not exists rejection_reason text;
alter table public.rental_transaction_date_adjustment_queue
  alter column status set default 'pending_approval';
alter table public.rental_transaction_date_adjustment_queue
  drop constraint if exists rental_transaction_date_adjustment_queue_check,
  drop constraint if exists rental_transaction_date_adjustment_queue_status_check;
update public.rental_transaction_date_adjustment_queue
  set status='pending_approval' where status='pending';
update public.rental_transaction_date_adjustment_queue
  set status='legacy_posted'
  where status='posted'
    and (approved_by is null or approved_at is null
      or reversal_journal_entry_id is not null
      or replacement_journal_entry_id is not null);
alter table public.rental_transaction_date_adjustment_queue
  drop constraint if exists rental_transaction_date_adjustment_queue_state_check;
alter table public.rental_transaction_date_adjustment_queue
  add constraint rental_transaction_date_adjustment_queue_state_check
  check (
    (status='pending_approval'
      and adjustment_date is null and approved_by is null and approved_at is null
      and approval_reason is null and posted_at is null and posted_by is null
      and posting_reason is null and rejected_by is null and rejected_at is null
      and rejection_reason is null
      and reversal_journal_entry_id is null and replacement_journal_entry_id is null)
    or
    (status='approved'
      and adjustment_date is not null and approved_by is not null and approved_at is not null
      and nullif(btrim(approval_reason),'') is not null
      and posted_at is null and posted_by is null and posting_reason is null
      and rejected_by is null and rejected_at is null and rejection_reason is null
      and reversal_journal_entry_id is null and replacement_journal_entry_id is null)
    or
    (status='posted'
      and adjustment_date is not null and approved_by is not null and approved_at is not null
      and nullif(btrim(approval_reason),'') is not null
      and posted_at is not null and posted_by is not null
      and nullif(btrim(posting_reason),'') is not null
      and rejected_by is null and rejected_at is null and rejection_reason is null
      and reversal_journal_entry_id is null and replacement_journal_entry_id is null)
    or
    (status='rejected'
      and adjustment_date is null and approved_by is null and approved_at is null
      and approval_reason is null and posted_at is null and posted_by is null
      and posting_reason is null and rejected_by is not null and rejected_at is not null
      and nullif(btrim(rejection_reason),'') is not null
      and reversal_journal_entry_id is null and replacement_journal_entry_id is null)
    or
    (status='legacy_posted'
      and posted_at is not null and posted_by is not null
      and reversal_journal_entry_id is not null
      and replacement_journal_entry_id is not null)
  );
alter table public.rental_transaction_date_adjustment_queue enable row level security;
drop policy if exists rental_transaction_date_adjustment_financial_read
  on public.rental_transaction_date_adjustment_queue;
create policy rental_transaction_date_adjustment_financial_read
  on public.rental_transaction_date_adjustment_queue
  for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
create unique index if not exists idx_rental_transaction_date_adjustment_pending_source
  on public.rental_transaction_date_adjustment_queue(source_type,source_id)
  where status in ('pending_approval','approved');
revoke all on public.rental_transaction_date_adjustment_queue
  from public,anon,authenticated;
grant select on public.rental_transaction_date_adjustment_queue to authenticated;

create table if not exists public.accounting_period_report_snapshots (
  id uuid primary key default gen_random_uuid(),
  period_start date not null unique
    references public.accounting_periods(period_start) on delete restrict,
  period_end date not null,
  published_at timestamptz not null,
  published_by uuid references auth.users(id),
  snapshot jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.accounting_period_report_snapshots enable row level security;
drop policy if exists accounting_period_report_snapshots_financial_read
  on public.accounting_period_report_snapshots;
create policy accounting_period_report_snapshots_financial_read
  on public.accounting_period_report_snapshots
  for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.accounting_period_report_snapshots
  from public,anon,authenticated;
grant select on public.accounting_period_report_snapshots to authenticated;

create or replace function public.publish_accounting_period(
  p_period_start date,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_period public.accounting_periods%rowtype;
  v_snapshot jsonb;
  v_published_at timestamptz := now();
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may publish an accounting period';
  end if;
  if p_period_start is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason)) > 500 then
    raise exception 'Period start and a reason (max 500 characters) are required';
  end if;
  select * into v_period from public.accounting_periods
    where period_start=p_period_start for update;
  if not found then raise exception 'Accounting period was not found'; end if;
  if v_period.is_published then
    raise exception 'Accounting period has already been published';
  end if;
  if exists (
    select 1
    from public.rental_transaction_date_adjustment_queue queue
    join public.rental_transaction_date_audit_log audit
      on audit.id=queue.audit_log_id
    where queue.status in ('pending_approval','approved')
      and (
        audit.new_transaction_date between v_period.period_start and v_period.period_end
        or queue.adjustment_date between v_period.period_start and v_period.period_end
      )
  ) then
    raise exception 'Pending transaction-date corrections must be resolved before period publication';
  end if;
  if to_regclass('public.rental_recognition_adjustment_queue') is not null
     and exists (
       select 1 from public.rental_recognition_adjustment_queue
       where service_end_date between v_period.period_start and v_period.period_end
         and status='pending'
     ) then
    raise exception 'Pending rental recognition adjustments must be resolved before period publication';
  end if;
  if exists (
    select entry.id
    from public.accounting_journal_entries entry
    left join public.accounting_journal_lines line
      on line.journal_entry_id=entry.id
    where entry.entry_date between v_period.period_start and v_period.period_end
    group by entry.id
    having count(line.journal_entry_id)<2
       or coalesce(sum(line.debit),0)<>coalesce(sum(line.credit),0)
  ) then
    raise exception 'Unbalanced or incomplete journal entries must be reconciled before period publication';
  end if;

  select jsonb_build_object(
    'period_start',v_period.period_start,
    'period_end',v_period.period_end,
    'basis','as_issued',
    'journals',coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'entry_id',entry.id,
          'entry_number',entry.entry_number,
          'entry_date',entry.entry_date,
          'description',entry.description,
          'source_type',entry.source_type,
          'source_id',entry.source_id,
          'posted_at',entry.posted_at,
          'posted_by',entry.posted_by,
          'lines',coalesce((
            select jsonb_agg(jsonb_build_object(
              'line_id',line.id,'account_id',account.id,
              'account_code',account.account_code,'account_name',account.name,
              'account_type',account.account_type,
              'normal_balance',account.normal_balance,'is_cash',account.is_cash,
              'description',line.description,'debit',line.debit,'credit',line.credit
            ) order by account.account_code,line.id)
            from public.accounting_journal_lines line
            join public.accounting_accounts account on account.id=line.account_id
            where line.journal_entry_id=entry.id
          ),'[]'::jsonb)
        ) order by entry.entry_date,entry.entry_number
      )
      from public.accounting_journal_entries entry
      where entry.entry_date between v_period.period_start and v_period.period_end
    ),'[]'::jsonb),
    'trial_balance',coalesce((
      select jsonb_agg(jsonb_build_object(
        'account_id',account.id,'account_code',account.account_code,
        'account_name',account.name,'account_type',account.account_type,
        'normal_balance',account.normal_balance,'is_cash',account.is_cash,
        'debit',coalesce(balance.debit,0),'credit',coalesce(balance.credit,0)
      ) order by account.account_code)
      from public.accounting_accounts account
      left join (
        select line.account_id,sum(line.debit) as debit,sum(line.credit) as credit
        from public.accounting_journal_lines line
        join public.accounting_journal_entries entry on entry.id=line.journal_entry_id
        where entry.entry_date<=v_period.period_end
        group by line.account_id
      ) balance on balance.account_id=account.id
    ),'[]'::jsonb)
  ) into v_snapshot;

  insert into public.accounting_period_report_snapshots(
    period_start,period_end,published_at,published_by,snapshot
  ) values (
    v_period.period_start,v_period.period_end,v_published_at,auth.uid(),v_snapshot
  );
  update public.accounting_periods
    set is_open=false,closed_at=coalesce(closed_at,v_published_at),
        closed_by=coalesce(closed_by,auth.uid()),
        is_published=true,published_at=v_published_at,published_by=auth.uid()
    where period_start=p_period_start;
  insert into public.accounting_period_audit_log(
    period_start,period_end,action,old_is_open,new_is_open,
    old_is_published,new_is_published,reason,actor_id
  ) values (
    v_period.period_start,v_period.period_end,'published',
    v_period.is_open,false,v_period.is_published,true,btrim(p_reason),auth.uid()
  );
end $$;
revoke all on function public.publish_accounting_period(date,text)
  from public,anon,authenticated;
grant execute on function public.publish_accounting_period(date,text)
  to authenticated;

drop index if exists public.idx_rental_transaction_date_adjustment_pending_source;
create unique index idx_rental_transaction_date_adjustment_pending_source
  on public.rental_transaction_date_adjustment_queue(source_type,source_id)
  where status in ('pending_approval','approved');

create or replace function public.update_rental_transaction_date(
  p_source_type text,
  p_source_id uuid,
  p_new_date date,
  p_is_estimated boolean,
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
  v_order_id uuid;
  v_order_number text;
  v_old_date date;
  v_old_recognition_date date;
  v_new_recognition_date date;
  v_related_date date;
  v_old_estimated boolean;
  v_old_reason text;
  v_journal_source_type text;
  v_journal public.accounting_journal_entries%rowtype;
  v_journal_count integer;
  v_period_open boolean;
  v_period_published boolean;
  v_old_accounting_date date;
  v_new_accounting_date date;
  v_reason text;
  v_requires_adjustment boolean := false;
  v_audit_id uuid;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may change historical transaction dates';
  end if;
  if p_source_id is null or p_new_date is null or p_new_date > current_date
     or p_is_estimated is null then
    raise exception 'A valid non-future transaction date and estimate status are required';
  end if;
  if nullif(btrim(p_reason),'') is null or length(btrim(p_reason)) > 500 then
    raise exception 'A date-correction reason of 1 to 500 characters is required';
  end if;
  v_reason := btrim(p_reason);

  if p_source_type = 'deposit' then
    select revenue.order_id,revenue.transaction_date,
           revenue.recognition_date,revenue.transaction_date_is_estimated,
           revenue.transaction_date_estimate_reason,rental.order_number
      into v_order_id,v_old_date,v_old_recognition_date,v_old_estimated,
           v_old_reason,v_order_number
      from public.revenue_records revenue
      join public.rental_orders rental on rental.id=revenue.order_id
      where revenue.id=p_source_id
        and revenue.revenue_type in ('unearned_revenue','earned_revenue')
        and lower(btrim(coalesce(revenue.notes,''))) in
          ('dp / booking deposit','booking deposit','uang muka sewa diterima','dp booking')
      for update of revenue;
    v_journal_source_type := 'rental_advance_receipt';
  elsif p_source_type = 'penalty' then
    select revenue.order_id,revenue.transaction_date,
           revenue.recognition_date,revenue.transaction_date_is_estimated,
           revenue.transaction_date_estimate_reason,rental.order_number
      into v_order_id,v_old_date,v_old_recognition_date,v_old_estimated,
           v_old_reason,v_order_number
      from public.revenue_records revenue
      join public.rental_orders rental on rental.id=revenue.order_id
      where revenue.id=p_source_id and revenue.revenue_type='overdue_penalty'
      for update of revenue;
    v_journal_source_type := 'rental_penalty_assessed';
  elsif p_source_type = 'settlement' then
    select payment.order_id,payment.paid_at,payment.paid_at_is_estimated,
           payment.paid_at_estimate_reason,rental.order_number
      into v_order_id,v_old_date,v_old_estimated,v_old_reason,v_order_number
      from public.rental_payments payment
      join public.rental_orders rental on rental.id=payment.order_id
      where payment.id=p_source_id and not payment.is_test
      for update of payment;
    v_journal_source_type := 'rental_payment';
  elsif p_source_type = 'refund' then
    select refund.order_id,refund.refunded_at,refund.refunded_at_is_estimated,
           refund.refunded_at_estimate_reason,rental.order_number
      into v_order_id,v_old_date,v_old_estimated,v_old_reason,v_order_number
      from public.rental_order_refunds refund
      join public.rental_orders rental on rental.id=refund.order_id
      where refund.id=p_source_id
      for update of refund;
    v_journal_source_type := 'rental_advance_refund';
  elsif p_source_type = 'maintenance' then
    select maintenance.completion_date,maintenance.completion_date_is_estimated,
           maintenance.completion_date_estimate_reason
      into v_old_date,v_old_estimated,v_old_reason
      from public.equipment_maintenances maintenance
      where maintenance.id=p_source_id and maintenance.status='completed'
      for update;
    v_journal_source_type := 'maintenance_completion';
  else
    raise exception 'Unsupported transaction-date source type';
  end if;

  if v_old_date is null then
    raise exception 'Transaction source was not found or is not eligible for date correction';
  end if;
  if p_source_type <> 'maintenance' then
    select * into v_order from public.rental_orders where id=v_order_id for update;
    if not found then raise exception 'The related rental order was not found'; end if;
    if p_source_type='deposit' and p_new_date>v_order.end_date then
      raise exception 'Deposit receipt date cannot be after rental service end';
    elsif p_source_type='deposit' and exists (
      select 1
      from public.rental_order_refunds refund
      where refund.revenue_record_id=p_source_id
        and refund.refunded_at<p_new_date
    ) then
      raise exception 'Deposit receipt date cannot be after an existing refund';
    elsif p_source_type='penalty' and p_new_date<v_order.end_date then
      raise exception 'Penalty assessment date cannot precede rental service end';
    elsif p_source_type='refund' then
      select transaction_date into v_related_date
      from public.revenue_records
      where id=(select revenue_record_id from public.rental_order_refunds where id=p_source_id);
      if v_related_date is not null and p_new_date<v_related_date then
        raise exception 'Refund date cannot precede the related deposit receipt';
      end if;
    end if;
    if p_source_type='deposit' then
      v_new_recognition_date := v_order.end_date;
    end if;
  else
    select count(*) into v_journal_count
      from public.accounting_journal_entries
      where source_id=p_source_id and source_type<>v_journal_source_type;
    if v_journal_count>0 then
      raise exception 'An unrecognized journal references this maintenance ticket';
    end if;
    select count(*) into v_journal_count
      from public.accounting_journal_entries
      where source_id=p_source_id and source_type=v_journal_source_type;
    if v_journal_count>1 then raise exception 'Maintenance completion journals are duplicated'; end if;
  end if;

  select count(*) into v_journal_count
    from public.accounting_journal_entries
    where source_type=v_journal_source_type and source_id=p_source_id;
  if v_journal_count>1 then raise exception 'Transaction source has duplicate journals'; end if;
  if v_journal_count=1 then
    select * into v_journal from public.accounting_journal_entries
      where source_type=v_journal_source_type and source_id=p_source_id for update;
    v_old_accounting_date := v_journal.entry_date;
    v_new_accounting_date := v_old_accounting_date;
    if v_old_date is distinct from p_new_date
       and v_journal.entry_date is distinct from p_new_date then
      select is_open,is_published into v_period_open,v_period_published
        from public.accounting_periods
        where p_new_date between period_start and period_end
        for update;
      if not found then raise exception 'No accounting period covers the new transaction date'; end if;
      v_requires_adjustment := not v_period_open or v_period_published;

      select is_open,is_published into v_period_open,v_period_published
        from public.accounting_periods
        where v_journal.entry_date between period_start and period_end
        for update;
      if not found then raise exception 'No accounting period covers the existing journal date'; end if;
      v_requires_adjustment :=
        v_requires_adjustment or not v_period_open or v_period_published;

      if v_requires_adjustment then
        v_new_accounting_date := v_journal.entry_date;
      else
        update public.accounting_journal_entries
          set entry_date=p_new_date where id=v_journal.id;
        v_new_accounting_date := p_new_date;
      end if;
    end if;
  else
    v_old_accounting_date := null;
    v_new_accounting_date := null;
  end if;

  if exists (
    select 1
    from public.rental_transaction_date_adjustment_queue
    where source_type=v_journal_source_type and source_id=p_source_id
      and status in ('pending_approval','approved')
  ) then
    raise exception 'This transaction already has an unresolved date-correction request';
  end if;

  if not v_requires_adjustment then
    if p_source_type in ('deposit','penalty') then
      update public.revenue_records
        set transaction_date=p_new_date,
            transaction_date_is_estimated=p_is_estimated,
            transaction_date_estimate_reason=case when p_is_estimated then btrim(p_reason) else null end
        where id=p_source_id;
    elsif p_source_type='settlement' then
      update public.rental_payments
        set paid_at=p_new_date,paid_at_is_estimated=p_is_estimated,
            paid_at_estimate_reason=case when p_is_estimated then btrim(p_reason) else null end
        where id=p_source_id;
    elsif p_source_type='refund' then
      update public.rental_order_refunds
        set refunded_at=p_new_date,refunded_at_is_estimated=p_is_estimated,
            refunded_at_estimate_reason=case when p_is_estimated then btrim(p_reason) else null end
        where id=p_source_id;
    else
      update public.equipment_maintenances
        set completion_date=p_new_date,completion_date_is_estimated=p_is_estimated,
            completion_date_estimate_reason=case when p_is_estimated then btrim(p_reason) else null end
        where id=p_source_id;
    end if;
  end if;

  if v_old_date is distinct from p_new_date
     or v_old_estimated is distinct from p_is_estimated
     or v_old_reason is distinct from case when p_is_estimated then btrim(p_reason) else null end then
    insert into public.rental_transaction_date_audit_log(
      order_id,order_number,source_type,source_id,
      old_transaction_date,new_transaction_date,
      old_accounting_date,new_accounting_date,
      old_recognition_date,new_recognition_date,
      old_is_estimated,new_is_estimated,reason,actor_id
    ) values (
      v_order_id,v_order_number,p_source_type,p_source_id,
      v_old_date,p_new_date,v_old_accounting_date,v_new_accounting_date,
      v_old_recognition_date,v_new_recognition_date,
      v_old_estimated,p_is_estimated,v_reason,auth.uid()
    ) returning id into v_audit_id;
    if v_requires_adjustment and v_journal_count=1 then
      insert into public.rental_transaction_date_adjustment_queue(
        audit_log_id,source_type,source_id,original_journal_entry_id,
        reason,actor_id
      ) values (
        v_audit_id,v_journal_source_type,p_source_id,v_journal.id,
        v_reason,auth.uid()
      );
      insert into public.rental_accounting_date_adjustments(
        source_type,source_id,transaction_date,accounting_date,reason,actor_id
      ) values (
        v_journal_source_type,p_source_id,p_new_date,v_journal.entry_date,
        'Koreksi tanggal menunggu jurnal penyesuaian pada periode terbuka: '||v_reason,
        auth.uid()
      )
      on conflict (source_type,source_id) do update
        set transaction_date=excluded.transaction_date,
            accounting_date=excluded.accounting_date,
            reason=excluded.reason,actor_id=excluded.actor_id,created_at=now();
    end if;
  end if;

  return jsonb_build_object(
    'source_type',p_source_type,'source_id',p_source_id,
    'old_date',v_old_date,'new_date',p_new_date,
    'accounting_date',v_new_accounting_date,
    'adjustment_required',v_requires_adjustment,
    'audit_id',v_audit_id,
    'is_estimated',p_is_estimated
  );
end $$;

create or replace function public.approve_rental_transaction_date_adjustment(
  p_audit_log_id uuid,
  p_adjustment_date date,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_queue public.rental_transaction_date_adjustment_queue%rowtype;
  v_period public.accounting_periods%rowtype;
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may approve a closed-period date correction';
  end if;
  if p_audit_log_id is null or p_adjustment_date is null
     or p_adjustment_date>current_date
     or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'An open adjustment-period date and approval reason are required';
  end if;
  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id for update;
  if not found then raise exception 'Transaction-date correction request was not found'; end if;
  if v_queue.status='approved' then
    if v_queue.adjustment_date=p_adjustment_date
       and v_queue.approved_by=auth.uid()
       and v_queue.approval_reason=btrim(p_reason) then
      return jsonb_build_object('status','approved','adjustment_date',v_queue.adjustment_date);
    end if;
    raise exception 'This correction request has already been approved';
  end if;
  if v_queue.status<>'pending_approval' then
    raise exception 'Only a pending correction request can be approved';
  end if;
  select * into v_period
    from public.accounting_periods
    where p_adjustment_date between period_start and period_end
    for update;
  if not found or not v_period.is_open or v_period.is_published then
    raise exception 'Approval date must belong to an open, unpublished accounting period';
  end if;
  update public.rental_transaction_date_adjustment_queue
    set status='approved',adjustment_date=p_adjustment_date,
        approved_by=auth.uid(),approved_at=now(),approval_reason=btrim(p_reason)
    where id=v_queue.id;
  return jsonb_build_object('status','approved','adjustment_date',p_adjustment_date);
end $$;

create or replace function public.reject_rental_transaction_date_adjustment(
  p_audit_log_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue public.rental_transaction_date_adjustment_queue%rowtype;
begin
  if coalesce(public.current_app_role(),'')<>'admin' then
    raise exception 'Only Admin may reject a closed-period date correction';
  end if;
  if p_audit_log_id is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'A correction request and rejection reason are required';
  end if;
  select * into v_queue from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id for update;
  if not found then raise exception 'Transaction-date correction request was not found'; end if;
  if v_queue.status='rejected' then return; end if;
  if v_queue.status<>'pending_approval' then
    raise exception 'Only a pending correction request can be rejected';
  end if;
  update public.rental_transaction_date_adjustment_queue
    set status='rejected',rejected_by=auth.uid(),rejected_at=now(),
        rejection_reason=btrim(p_reason)
    where id=v_queue.id;
end $$;

create or replace function public.post_rental_transaction_date_adjustment(
  p_audit_log_id uuid,
  p_adjustment_date date,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_queue public.rental_transaction_date_adjustment_queue%rowtype;
  v_audit public.rental_transaction_date_audit_log%rowtype;
  v_original public.accounting_journal_entries%rowtype;
  v_period public.accounting_periods%rowtype;
  v_line_count integer;
  v_debit numeric(14,2);
  v_credit numeric(14,2);
begin
  if coalesce(v_role,'')<>'finance' then
    raise exception 'Only Finance may apply an approved date correction';
  end if;
  if p_audit_log_id is null or p_adjustment_date is null
     or p_adjustment_date>current_date
     or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'An approved adjustment date and posting reason are required';
  end if;
  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id for update;
  if not found then raise exception 'Transaction-date correction request was not found'; end if;
  if v_queue.status='posted' then
    return jsonb_build_object(
      'status','posted','adjustment_date',v_queue.adjustment_date,
      'effective_transaction_date',(select new_transaction_date
        from public.rental_transaction_date_audit_log where id=p_audit_log_id),
      'ledger_journal_created',false
    );
  end if;
  if v_queue.status<>'approved' then
    raise exception 'An Admin approval is required before applying this correction';
  end if;
  if v_queue.approved_by=auth.uid() then
    raise exception 'The Finance poster must be a different person from the Admin approver';
  end if;
  if v_queue.adjustment_date is distinct from p_adjustment_date then
    raise exception 'Posting date must match the date approved by Admin';
  end if;
  select * into v_period
    from public.accounting_periods
    where p_adjustment_date between period_start and period_end for update;
  if not found or not v_period.is_open or v_period.is_published then
    raise exception 'The approved adjustment period is no longer open and unpublished';
  end if;
  select * into v_audit from public.rental_transaction_date_audit_log
    where id=v_queue.audit_log_id;
  if not found then raise exception 'Correction audit record was not found'; end if;
  select * into v_original from public.accounting_journal_entries
    where id=v_queue.original_journal_entry_id for update;
  if not found then raise exception 'Original journal entry was not found'; end if;
  if v_original.entry_date is distinct from v_audit.old_accounting_date then
    raise exception 'Original journal changed after the correction request; reconcile before applying';
  end if;
  select count(*),coalesce(sum(debit),0),coalesce(sum(credit),0)
    into v_line_count,v_debit,v_credit
    from public.accounting_journal_lines
    where journal_entry_id=v_original.id;
  if v_line_count<2 or v_debit<=0 or v_debit<>v_credit then
    raise exception 'Original journal is incomplete or unbalanced; reconcile before applying';
  end if;

  if v_audit.source_type in ('deposit','penalty') then
    update public.revenue_records
      set transaction_date=v_audit.new_transaction_date,
          transaction_date_is_estimated=v_audit.new_is_estimated,
          transaction_date_estimate_reason=case
            when v_audit.new_is_estimated then v_audit.reason else null end
      where id=v_audit.source_id
        and transaction_date is not distinct from v_audit.old_transaction_date
        and transaction_date_is_estimated=v_audit.old_is_estimated;
  elsif v_audit.source_type='settlement' then
    update public.rental_payments
      set paid_at=v_audit.new_transaction_date,
          paid_at_is_estimated=v_audit.new_is_estimated,
          paid_at_estimate_reason=case
            when v_audit.new_is_estimated then v_audit.reason else null end
      where id=v_audit.source_id
        and paid_at is not distinct from v_audit.old_transaction_date
        and paid_at_is_estimated=v_audit.old_is_estimated;
  elsif v_audit.source_type='refund' then
    update public.rental_order_refunds
      set refunded_at=v_audit.new_transaction_date,
          refunded_at_is_estimated=v_audit.new_is_estimated,
          refunded_at_estimate_reason=case
            when v_audit.new_is_estimated then v_audit.reason else null end
      where id=v_audit.source_id
        and refunded_at is not distinct from v_audit.old_transaction_date
        and refunded_at_is_estimated=v_audit.old_is_estimated;
  elsif v_audit.source_type='maintenance' then
    update public.equipment_maintenances
      set completion_date=v_audit.new_transaction_date,
          completion_date_is_estimated=v_audit.new_is_estimated,
          completion_date_estimate_reason=case
            when v_audit.new_is_estimated then v_audit.reason else null end
      where id=v_audit.source_id
        and completion_date is not distinct from v_audit.old_transaction_date
        and completion_date_is_estimated=v_audit.old_is_estimated;
  elsif v_audit.source_type='rental_income' then
    if v_original.source_type not in ('rental_completion','rental_completion_adjustment')
       or not exists (
         select 1 from public.rental_orders
         where id=v_original.source_id and end_date=v_audit.new_recognition_date
       ) then
      raise exception 'Rental completion correction does not match the order service end date';
    end if;
    update public.revenue_records
      set transaction_date=case
            when notes='Rental completion revenue' then v_audit.new_transaction_date
            else transaction_date
          end,
          recognition_date=v_audit.new_recognition_date
      where order_id=v_original.source_id and revenue_type='earned_revenue';
  else
    raise exception 'Unsupported audited transaction-date source';
  end if;
  if not found then raise exception 'The audited transaction source no longer exists'; end if;

  update public.rental_transaction_date_adjustment_queue
    set status='posted',posting_reason=btrim(p_reason),posted_at=now(),posted_by=auth.uid()
    where id=v_queue.id;
  insert into public.rental_accounting_date_adjustments(
    source_type,source_id,transaction_date,accounting_date,reason,actor_id
  ) values (
    v_queue.source_type,v_queue.source_id,v_audit.new_transaction_date,
    p_adjustment_date,btrim(p_reason),auth.uid()
  )
  on conflict (source_type,source_id) do update
    set transaction_date=excluded.transaction_date,
        accounting_date=excluded.accounting_date,
        reason=excluded.reason,actor_id=excluded.actor_id,created_at=now();

  return jsonb_build_object(
    'status','posted','adjustment_date',p_adjustment_date,
    'effective_transaction_date',v_audit.new_transaction_date,
    'ledger_journal_created',false
  );
end $$;

revoke all on function public.approve_rental_transaction_date_adjustment(uuid,date,text)
  from public,anon;
revoke all on function public.reject_rental_transaction_date_adjustment(uuid,text)
  from public,anon;
revoke all on function public.post_rental_transaction_date_adjustment(uuid,date,text)
  from public,anon;
grant execute on function public.approve_rental_transaction_date_adjustment(uuid,date,text)
  to authenticated;
grant execute on function public.reject_rental_transaction_date_adjustment(uuid,text)
  to authenticated;
grant execute on function public.post_rental_transaction_date_adjustment(uuid,date,text)
  to authenticated;

do $$
declare
  v_order record;
  v_revenue record;
  v_entry record;
  v_revenue_count integer;
  v_entry_count integer;
  v_audit_id uuid;
  v_target_period_open boolean;
  v_target_period_published boolean;
  v_existing_period_open boolean;
  v_existing_period_published boolean;
begin
  for v_order in
    select id,order_number,end_date
    from public.rental_orders
    where order_status='completed' and end_date is not null
    order by id
    for update
  loop
    select count(*) into v_revenue_count
      from public.revenue_records
      where order_id=v_order.id and revenue_type='earned_revenue'
        and notes='Rental completion revenue';
    if v_revenue_count>1 then
      raise exception 'Duplicate completion revenue rows exist for order %; reconcile before applying general date policy',v_order.order_number;
    end if;
    select count(*) into v_entry_count
      from public.accounting_journal_entries
      where source_id=v_order.id
        and source_type in ('rental_completion','rental_completion_adjustment');
    if v_entry_count>1 then
      raise exception 'Duplicate completion journals exist for order %; reconcile before applying general date policy',v_order.order_number;
    end if;

    for v_revenue in
      select id,transaction_date,recognition_date,revenue_type,notes,
             transaction_date_is_estimated
      from public.revenue_records
      where order_id=v_order.id and revenue_type='earned_revenue'
      for update
    loop
      if v_revenue.recognition_date is distinct from v_order.end_date
         or (v_revenue.notes='Rental completion revenue'
             and v_revenue.transaction_date is distinct from v_order.end_date) then
        insert into public.rental_transaction_date_audit_log(
          order_id,order_number,source_type,source_id,
          old_transaction_date,new_transaction_date,
          old_recognition_date,new_recognition_date,
          old_is_estimated,new_is_estimated,reason,actor_id
        ) values (
          v_order.id,v_order.order_number,
          'rental_income',
          v_revenue.id,v_revenue.transaction_date,
          case when v_revenue.notes='Rental completion revenue' then v_order.end_date else v_revenue.transaction_date end,
          v_revenue.recognition_date,v_order.end_date,
          v_revenue.transaction_date_is_estimated,v_revenue.transaction_date_is_estimated,
          'Backfill migration 2600: pengakuan pendapatan diselaraskan dengan tanggal akhir jasa rental',null
        );
        update public.revenue_records
          set transaction_date=case
                when notes='Rental completion revenue' then v_order.end_date
                else transaction_date
              end,
              recognition_date=v_order.end_date
          where id=v_revenue.id;
      end if;
    end loop;

    for v_entry in
      select id,source_type,entry_date
      from public.accounting_journal_entries
      where source_id=v_order.id
        and source_type='rental_completion'
      for update
    loop
      if v_entry.entry_date is distinct from v_order.end_date
         and not exists (
           select 1
           from public.rental_transaction_date_adjustment_queue queued
           where queued.source_type=v_entry.source_type
             and queued.source_id=v_entry.id
             and queued.original_journal_entry_id=v_entry.id
         ) then
        select is_open,is_published into v_target_period_open,v_target_period_published
          from public.accounting_periods
          where v_order.end_date between period_start and period_end
          for update;
        if not found then
          raise exception 'No accounting period covers service end date for order %',v_order.order_number;
        end if;
        if v_target_period_open and not v_target_period_published then
          select is_open,is_published into v_existing_period_open,v_existing_period_published
            from public.accounting_periods
            where v_entry.entry_date between period_start and period_end
            for update;
          if not found then
            raise exception 'No accounting period covers existing completion journal for order %',v_order.order_number;
          end if;
        end if;

        if v_target_period_open and not v_target_period_published
           and v_existing_period_open and not v_existing_period_published then
          update public.accounting_journal_entries
            set entry_date=v_order.end_date where id=v_entry.id;
        else
          insert into public.rental_accounting_date_adjustments(
            source_type,source_id,transaction_date,accounting_date,reason,actor_id
          ) values (
            v_entry.source_type,v_entry.id,v_order.end_date,v_entry.entry_date,
            'Legacy completion date differs from service end; closed/published journal preserved',null
          )
          on conflict (source_type,source_id) do update
            set transaction_date=excluded.transaction_date,
                accounting_date=excluded.accounting_date,
                reason=excluded.reason,actor_id=excluded.actor_id,created_at=now();
        end if;

        insert into public.rental_transaction_date_audit_log(
          order_id,order_number,source_type,source_id,
          old_transaction_date,new_transaction_date,
          old_accounting_date,new_accounting_date,
          old_recognition_date,new_recognition_date,
          old_is_estimated,new_is_estimated,reason,actor_id
        ) values (
          v_order.id,v_order.order_number,'rental_income',v_entry.id,
          v_order.end_date,v_order.end_date,v_entry.entry_date,
          case
            when v_target_period_open and not v_target_period_published
             and v_existing_period_open and not v_existing_period_published
            then v_order.end_date else v_entry.entry_date
          end,
          v_order.end_date,v_order.end_date,false,false,
          'Backfill migration 2600: tanggal jurnal completion dibandingkan dengan akhir jasa; periode tertutup tidak ditulis ulang',null
        ) returning id into v_audit_id;
        if not (
          v_target_period_open and not v_target_period_published
          and v_existing_period_open and not v_existing_period_published
        ) then
          insert into public.rental_accounting_date_adjustments(
            source_type,source_id,transaction_date,accounting_date,reason,actor_id
          ) values (
            v_entry.source_type,v_entry.id,v_order.end_date,v_entry.entry_date,
            'Legacy completion date requires an explicitly posted correction',
            null
          )
          on conflict (source_type,source_id) do update
            set transaction_date=excluded.transaction_date,
                accounting_date=excluded.accounting_date,
                reason=excluded.reason,actor_id=excluded.actor_id,created_at=now();
          insert into public.rental_transaction_date_adjustment_queue(
            audit_log_id,source_type,source_id,original_journal_entry_id,
            reason,actor_id
          ) values (
            v_audit_id,v_entry.source_type,v_entry.id,v_entry.id,
            'Backfill: legacy completion journal differs from rental service end',
            null
          );
        end if;
      end if;
    end loop;
  end loop;
end $$;

drop function if exists public.reconcile_mr_2026_0012_dates(date,boolean,text,date,boolean,text);

revoke all on function public.update_rental_transaction_date(text,uuid,date,boolean,text)
  from public,anon;
grant execute on function public.update_rental_transaction_date(text,uuid,date,boolean,text)
  to authenticated;

create or replace function public.rental_transaction_date_policy_version()
returns text
language sql
security definer
set search_path = ''
as $$ select 'general-v3'::text $$;
revoke all on function public.rental_transaction_date_policy_version()
  from public,anon;
grant execute on function public.rental_transaction_date_policy_version()
  to authenticated;

commit;
notify pgrst, 'reload schema';
