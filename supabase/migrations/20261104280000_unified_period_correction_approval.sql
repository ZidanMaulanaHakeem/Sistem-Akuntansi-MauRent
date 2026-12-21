-- Unify closed-period corrections under an Admin-request / dual-Finance
-- approval-and-posting workflow, and require explicit maintenance dates.
begin;

do $$
begin
  if to_regclass('public.rental_transaction_date_adjustment_queue') is null
     or to_regclass('public.rental_transaction_date_audit_log') is null
     or to_regclass('public.rental_accounting_date_adjustments') is null
     or to_regclass('public.equipment_maintenances') is null
     or to_regclass('public.accounting_periods') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regprocedure('public.current_app_role()') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null then
    raise exception 'Apply migrations 2400-2700 and accounting prerequisites first';
  end if;
end $$;

alter table public.rental_transaction_date_adjustment_queue
  alter column original_journal_entry_id drop not null;

create table if not exists public.rental_transaction_date_workflow_audit (
  id uuid primary key default gen_random_uuid(),
  queue_id uuid not null references public.rental_transaction_date_adjustment_queue(id) on delete restrict,
  audit_log_id uuid not null references public.rental_transaction_date_audit_log(id) on delete restrict,
  event_type text not null check (event_type in (
    'requested','re_requested','legacy_approval_reset','approved','rejected','posted'
  )),
  actor_id uuid references auth.users(id),
  reason text not null,
  occurred_at timestamptz not null default now()
);
alter table public.rental_transaction_date_workflow_audit enable row level security;
drop policy if exists rental_transaction_date_workflow_audit_financial_read
  on public.rental_transaction_date_workflow_audit;
create policy rental_transaction_date_workflow_audit_financial_read
  on public.rental_transaction_date_workflow_audit
  for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.rental_transaction_date_workflow_audit
  from public,anon,authenticated;
grant select on public.rental_transaction_date_workflow_audit to authenticated;

insert into public.rental_transaction_date_workflow_audit(
  queue_id,audit_log_id,event_type,actor_id,reason,occurred_at
)
select queue.id,queue.audit_log_id,'legacy_approval_reset',
       queue.approved_by,
       coalesce(queue.approval_reason,'Approval reset because migration 2800 requires Finance approval'),
       coalesce(queue.approved_at,now())
from public.rental_transaction_date_adjustment_queue queue
where queue.status='approved'
  and not exists (
    select 1 from public.users_profile profile
    where profile.id=queue.approved_by and profile.role='finance'
  )
on conflict do nothing;

update public.rental_transaction_date_adjustment_queue
  set status='pending_approval',adjustment_date=null,
      approved_by=null,approved_at=null,approval_reason=null
where status='approved'
  and not exists (
    select 1 from public.users_profile profile
    where profile.id=rental_transaction_date_adjustment_queue.approved_by
      and profile.role='finance'
  );

create or replace function public.audit_rental_transaction_date_workflow()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event text;
  v_actor uuid;
  v_reason text;
begin
  if tg_op='INSERT' then
    v_event:='requested';
    v_actor:=new.actor_id;
    v_reason:=new.reason;
  elsif new.status is distinct from old.status then
    v_event:=case new.status
      when 'approved' then 'approved'
      when 'rejected' then 'rejected'
      when 'posted' then 'posted'
      else null end;
    if v_event is null then return new; end if;
    v_actor:=case new.status
      when 'approved' then new.approved_by
      when 'rejected' then new.rejected_by
      when 'posted' then new.posted_by end;
    v_reason:=case new.status
      when 'approved' then new.approval_reason
      when 'rejected' then new.rejection_reason
      when 'posted' then new.posting_reason end;
  else
    return new;
  end if;
  insert into public.rental_transaction_date_workflow_audit(
    queue_id,audit_log_id,event_type,actor_id,reason
  ) values (new.id,new.audit_log_id,v_event,v_actor,coalesce(v_reason,''));
  return new;
end $$;
revoke all on function public.audit_rental_transaction_date_workflow()
  from public,anon,authenticated;
drop trigger if exists trg_audit_rental_transaction_date_workflow
  on public.rental_transaction_date_adjustment_queue;
create trigger trg_audit_rental_transaction_date_workflow
after insert or update on public.rental_transaction_date_adjustment_queue
for each row execute function public.audit_rental_transaction_date_workflow();

create or replace function public.prevent_mutation_of_transaction_date_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Transaction-date workflow audit records are immutable';
end $$;
revoke all on function public.prevent_mutation_of_transaction_date_audit()
  from public,anon,authenticated;
drop trigger if exists trg_immutable_transaction_date_workflow_audit
  on public.rental_transaction_date_workflow_audit;
create trigger trg_immutable_transaction_date_workflow_audit
before update or delete on public.rental_transaction_date_workflow_audit
for each row execute function public.prevent_mutation_of_transaction_date_audit();
drop trigger if exists trg_immutable_rental_transaction_date_audit_log
  on public.rental_transaction_date_audit_log;
create trigger trg_immutable_rental_transaction_date_audit_log
before update or delete on public.rental_transaction_date_audit_log
for each row execute function public.prevent_mutation_of_transaction_date_audit();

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
  if coalesce(v_role,'') <> 'finance' then
    raise exception 'Only Finance may approve a closed-period date correction';
  end if;
  if p_audit_log_id is null or p_adjustment_date is null
     or p_adjustment_date > current_date
     or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason)) > 500 then
    raise exception 'An open adjustment-period date and approval reason are required';
  end if;

  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id
    for update;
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
  if v_queue.actor_id is null or v_queue.actor_id=auth.uid() then
    raise exception 'The Finance approver must differ from the Admin requester';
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
  if coalesce(public.current_app_role(),'')<>'finance' then
    raise exception 'Only Finance may reject a closed-period date correction';
  end if;
  if p_audit_log_id is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'A correction request and rejection reason are required';
  end if;

  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id
    for update;
  if not found then raise exception 'Transaction-date correction request was not found'; end if;
  if v_queue.status='rejected' then return; end if;
  if v_queue.status<>'pending_approval' then
    raise exception 'Only a pending correction request can be rejected';
  end if;
  if v_queue.actor_id is null or v_queue.actor_id=auth.uid() then
    raise exception 'The Finance reviewer must differ from the Admin requester';
  end if;

  update public.rental_transaction_date_adjustment_queue
    set status='rejected',rejected_by=auth.uid(),rejected_at=now(),
        rejection_reason=btrim(p_reason)
    where id=v_queue.id;
end $$;

do $$
begin
  if to_regprocedure('public.post_rental_transaction_date_adjustment(uuid,date,text)') is not null
     and to_regprocedure('public.post_rental_transaction_date_adjustment_legacy_2600(uuid,date,text)') is null then
    alter function public.post_rental_transaction_date_adjustment(uuid,date,text)
      rename to post_rental_transaction_date_adjustment_legacy_2600;
  end if;
end $$;

revoke all on function public.post_rental_transaction_date_adjustment_legacy_2600(uuid,date,text)
  from public,anon,authenticated;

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
  v_queue public.rental_transaction_date_adjustment_queue%rowtype;
  v_audit public.rental_transaction_date_audit_log%rowtype;
  v_maintenance public.equipment_maintenances%rowtype;
  v_order public.rental_orders%rowtype;
  v_recognition_queue public.rental_recognition_adjustment_queue%rowtype;
  v_period public.accounting_periods%rowtype;
  v_existing_entry uuid;
  v_approver_role text;
  v_advance numeric(14,2);
  v_receivable numeric(14,2);
  v_lines jsonb := '[]'::jsonb;
begin
  if coalesce(public.current_app_role(),'')<>'finance' then
    raise exception 'Only Finance may post an approved date correction';
  end if;
  if p_audit_log_id is null or p_adjustment_date is null
     or p_adjustment_date>current_date
     or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'An approved adjustment date and posting reason are required';
  end if;

  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id
    for update;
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
    raise exception 'A Finance approval is required before posting this correction';
  end if;
  if v_queue.actor_id is null or v_queue.actor_id=auth.uid()
     or v_queue.approved_by is null or v_queue.approved_by=auth.uid() then
    raise exception 'The Finance poster must differ from both requester and approver';
  end if;
  select role into v_approver_role
    from public.users_profile where id=v_queue.approved_by;
  if v_approver_role is distinct from 'finance' then
    raise exception 'The correction must be approved by a Finance user';
  end if;
  if v_queue.adjustment_date is distinct from p_adjustment_date then
    raise exception 'Posting date must match the date approved by Finance';
  end if;

  select * into v_period
    from public.accounting_periods
    where p_adjustment_date between period_start and period_end
    for update;
  if not found or not v_period.is_open or v_period.is_published then
    raise exception 'The approved adjustment period is no longer open and unpublished';
  end if;

  if v_queue.original_journal_entry_id is not null then
    return public.post_rental_transaction_date_adjustment_legacy_2600(
      p_audit_log_id,p_adjustment_date,p_reason
    );
  end if;

  select * into v_audit
    from public.rental_transaction_date_audit_log
    where id=v_queue.audit_log_id;
  if not found or v_audit.new_transaction_date is null then
    raise exception 'Correction audit does not match the request';
  end if;

  if v_queue.source_type='maintenance_completion'
     and v_audit.source_type='maintenance'
     and v_audit.source_id=v_queue.source_id then
    select * into v_maintenance
      from public.equipment_maintenances
      where id=v_queue.source_id
      for update;
    if not found or v_maintenance.status<>'completed'
       or v_maintenance.completion_date is distinct from v_audit.new_transaction_date
       or v_maintenance.cost<=0 then
      raise exception 'Maintenance source changed or is not eligible for journal posting';
    end if;
    select id into v_existing_entry
      from public.accounting_journal_entries
      where source_type='maintenance_completion' and source_id=v_maintenance.id
      for update;
    if v_existing_entry is not null then
      raise exception 'Maintenance completion already has a journal; reconcile before posting';
    end if;
    perform public.post_accounting_entry(
      p_adjustment_date,'Biaya maintenance selesai',
      'maintenance_completion',v_maintenance.id,
      jsonb_build_array(
        jsonb_build_object('account_code','5101','debit',v_maintenance.cost,'credit',0),
        jsonb_build_object('account_code','2201','debit',0,'credit',v_maintenance.cost)
      )
    );
  elsif v_queue.source_type='rental_completion'
        and v_audit.source_type='rental_income'
        and v_audit.source_id=v_queue.source_id then
    select * into v_order
      from public.rental_orders
      where id=v_queue.source_id
      for update;
    if not found or v_order.order_status<>'completed'
       or v_order.end_date is distinct from v_audit.new_transaction_date
       or v_order.total_amount<=0 then
      raise exception 'Rental completion source changed or is not eligible for posting';
    end if;
    select id into v_existing_entry
      from public.accounting_journal_entries
      where source_type in ('rental_completion','rental_completion_adjustment')
        and source_id=v_order.id
      for update;
    if v_existing_entry is not null then
      raise exception 'Rental completion already has a journal; reconcile before posting';
    end if;
    select coalesce(sum(amount_recognized),0) into v_advance
      from public.revenue_records
      where order_id=v_order.id and revenue_type='unearned_revenue'
        and transaction_date<=current_date;
    if v_advance<>v_order.deposit_amount or v_advance>v_order.total_amount then
      raise exception 'Customer advances do not reconcile with the rental deposit';
    end if;
    v_receivable:=v_order.total_amount-v_advance;
    if v_advance>0 then
      v_lines:=v_lines||jsonb_build_array(
        jsonb_build_object('account_code','2101','debit',v_advance,'credit',0)
      );
    end if;
    if v_receivable>0 then
      v_lines:=v_lines||jsonb_build_array(
        jsonb_build_object('account_code','1201','debit',v_receivable,'credit',0)
      );
    end if;
    v_lines:=v_lines||jsonb_build_array(
      jsonb_build_object('account_code','4101','debit',0,'credit',v_order.total_amount)
    );
    perform public.post_accounting_entry(
      p_adjustment_date,
      'Koreksi periode pendapatan rental '||v_order.order_number,
      'rental_completion_adjustment',v_order.id,v_lines
    );
    update public.revenue_records
      set revenue_type='earned_revenue',recognition_date=v_order.end_date
      where order_id=v_order.id and revenue_type='unearned_revenue';
    if v_receivable>0 then
      insert into public.revenue_records(
        order_id,transaction_date,recognition_date,amount_recognized,revenue_type,notes
      ) values (
        v_order.id,v_order.end_date,v_order.end_date,v_receivable,
        'earned_revenue','Rental completion revenue'
      )
      on conflict (order_id)
        where revenue_type='earned_revenue'
          and notes='Rental completion revenue'
        do nothing;
    end if;
    select * into v_recognition_queue
      from public.rental_recognition_adjustment_queue
      where order_id=v_order.id and status='pending'
      for update;
    if not found then
      raise exception 'Pending rental recognition request was not found';
    end if;
    update public.rental_recognition_adjustment_queue
      set status='posted',adjustment_date=p_adjustment_date,
          adjustment_reason=btrim(p_reason),
          journal_entry_id=(select id from public.accounting_journal_entries
            where source_type='rental_completion_adjustment' and source_id=v_order.id),
          posted_at=now(),posted_by=auth.uid()
      where id=v_recognition_queue.id;
    update public.rental_orders
      set payment_status=case
        when v_receivable<=0 then 'fully_paid'
        when v_advance>0 then 'partially_paid'
        else 'unpaid'
      end
      where id=v_order.id;
  else
    raise exception 'A no-journal correction is only valid for a deferred rental or maintenance completion';
  end if;

  update public.rental_transaction_date_adjustment_queue
    set status='posted',posting_reason=btrim(p_reason),
        posted_at=now(),posted_by=auth.uid()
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
    'ledger_journal_created',true
  );
end $$;

revoke all on function public.approve_rental_transaction_date_adjustment(uuid,date,text)
  from public,anon,authenticated;
revoke all on function public.reject_rental_transaction_date_adjustment(uuid,text)
  from public,anon,authenticated;
revoke all on function public.post_rental_transaction_date_adjustment(uuid,date,text)
  from public,anon,authenticated;
grant execute on function public.approve_rental_transaction_date_adjustment(uuid,date,text)
  to authenticated;
grant execute on function public.reject_rental_transaction_date_adjustment(uuid,text)
  to authenticated;
grant execute on function public.post_rental_transaction_date_adjustment(uuid,date,text)
  to authenticated;

create or replace function public.re_request_rental_transaction_date_adjustment(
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
    raise exception 'Only Admin may re-confirm a legacy correction request';
  end if;
  if p_audit_log_id is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'A correction request and Admin confirmation reason are required';
  end if;
  select * into v_queue
    from public.rental_transaction_date_adjustment_queue
    where audit_log_id=p_audit_log_id
    for update;
  if not found or v_queue.status<>'pending_approval' then
    raise exception 'Only a pending legacy correction can be re-confirmed';
  end if;
  if v_queue.actor_id is not null then
    raise exception 'This request already has a verified requester';
  end if;
  update public.rental_transaction_date_adjustment_queue
    set actor_id=auth.uid(),reason=btrim(p_reason),created_at=now()
    where id=v_queue.id;
  insert into public.rental_transaction_date_workflow_audit(
    queue_id,audit_log_id,event_type,actor_id,reason
  ) values (
    v_queue.id,v_queue.audit_log_id,'re_requested',auth.uid(),btrim(p_reason)
  );
end $$;
revoke all on function public.re_request_rental_transaction_date_adjustment(uuid,text)
  from public,anon,authenticated;
grant execute on function public.re_request_rental_transaction_date_adjustment(uuid,text)
  to authenticated;

create or replace function public.post_maintenance_completion_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_period public.accounting_periods%rowtype;
  v_audit_id uuid;
  v_existing_entry uuid;
begin
  if old.status='completed' or new.status<>'completed' or new.cost<=0 then
    return new;
  end if;
  if new.completion_date is null then
    raise exception 'Maintenance completion date is required before completion can be posted';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type='maintenance_completion' and source_id=new.id
  ) then
    raise exception 'Maintenance completion already has a journal; reconcile before changing status';
  end if;

  select * into v_period
    from public.accounting_periods
    where new.completion_date between period_start and period_end
    for update;
  if not found then
    raise exception 'No accounting period covers the maintenance completion date';
  end if;

  if v_period.is_open and not v_period.is_published then
    if new.completion_date_is_estimated then
      insert into public.rental_transaction_date_audit_log(
        order_id,order_number,source_type,source_id,
        old_transaction_date,new_transaction_date,
        old_accounting_date,new_accounting_date,
        old_recognition_date,new_recognition_date,
        old_is_estimated,new_is_estimated,reason,actor_id
      ) values (
        null,null,'maintenance',new.id,null,new.completion_date,
        null,new.completion_date,null,null,false,true,
        btrim(new.completion_date_estimate_reason),auth.uid()
      );
    end if;
    perform public.post_accounting_entry(
      new.completion_date,'Biaya maintenance selesai',
      'maintenance_completion',new.id,
      jsonb_build_array(
        jsonb_build_object('account_code','5101','debit',new.cost,'credit',0),
        jsonb_build_object('account_code','2201','debit',0,'credit',new.cost)
      )
    );
    return new;
  end if;

  if coalesce(public.current_app_role(),'')<>'admin' then
    raise exception 'Only Admin may request maintenance completion in a closed period';
  end if;
  if exists (
    select 1 from public.rental_transaction_date_adjustment_queue
    where source_type='maintenance_completion' and source_id=new.id
      and status in ('pending_approval','approved','posted')
  ) then
    raise exception 'Maintenance completion already has a period-correction request';
  end if;

  insert into public.rental_transaction_date_audit_log(
    order_id,order_number,source_type,source_id,
    old_transaction_date,new_transaction_date,
    old_accounting_date,new_accounting_date,
    old_recognition_date,new_recognition_date,
    old_is_estimated,new_is_estimated,reason,actor_id
  ) values (
    null,null,'maintenance',new.id,null,new.completion_date,
    null,null,null,null,false,new.completion_date_is_estimated,
    coalesce(
      nullif(btrim(new.completion_date_estimate_reason),''),
      'Admin requested maintenance completion posting in a closed period'
    ),
    auth.uid()
  ) returning id into v_audit_id;
  insert into public.rental_transaction_date_adjustment_queue(
    audit_log_id,source_type,source_id,original_journal_entry_id,
    reason,actor_id
  ) values (
    v_audit_id,'maintenance_completion',new.id,null,
    'Maintenance completion date requires approval and posting in an open period',
    auth.uid()
  );
  return new;
end $$;

revoke all on function public.post_maintenance_completion_entry()
  from public,anon,authenticated;

create or replace function public.set_maintenance_status(
  p_id uuid,
  p_status text,
  p_completion_date date,
  p_completion_date_is_estimated boolean,
  p_completion_date_estimate_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_maintenance public.equipment_maintenances%rowtype;
  v_item public.inventory_items%rowtype;
  v_delta integer := 0;
  v_booked_units integer := 0;
begin
  if coalesce(v_role,'') not in ('admin','crew_technician') then
    raise exception 'Not authorized to change maintenance status';
  end if;
  if p_status is null or p_status not in ('scheduled','in_progress','completed') then
    raise exception 'Use cancel_maintenance_ticket to cancel a maintenance ticket';
  end if;
  if (p_status='completed' and (p_completion_date is null or p_completion_date>current_date))
     or (p_status<>'completed' and p_completion_date is not null) then
    raise exception 'A valid non-future completion date is required only when completing maintenance';
  end if;
  if p_status='completed' and p_completion_date_is_estimated is distinct from true
     and p_completion_date_estimate_reason is not null then
    raise exception 'An estimate reason is only valid for an estimated completion date';
  end if;
  if p_status='completed' and p_completion_date_is_estimated then
    if v_role<>'admin' or nullif(btrim(p_completion_date_estimate_reason),'') is null
       or length(btrim(p_completion_date_estimate_reason))>500 then
      raise exception 'Only Admin may provide an estimated completion date with a reason';
    end if;
  elsif p_completion_date_estimate_reason is not null then
    raise exception 'A completion estimate reason requires an estimated date';
  end if;

  select * into v_maintenance
    from public.equipment_maintenances where id=p_id for update;
  if not found then raise exception 'Maintenance ticket was not found'; end if;
  if v_maintenance.status=p_status then
    if p_status='completed' and (
      v_maintenance.completion_date is distinct from p_completion_date
      or v_maintenance.completion_date_is_estimated is distinct from p_completion_date_is_estimated
      or v_maintenance.completion_date_estimate_reason is distinct from
        case when p_completion_date_is_estimated then btrim(p_completion_date_estimate_reason) else null end
    ) then
      raise exception 'Completed maintenance dates must be changed through the audited date-correction workflow';
    end if;
    return;
  end if;
  if v_maintenance.status in ('completed','cancelled') then
    raise exception 'Completed or cancelled maintenance tickets cannot be reopened';
  end if;

  if v_maintenance.status='in_progress' then
    v_delta := -v_maintenance.units;
  elsif p_status='in_progress' then
    v_delta := v_maintenance.units;
  end if;
  select * into v_item
    from public.inventory_items where id=v_maintenance.item_id for update;
  if not found then raise exception 'Maintenance inventory item was not found'; end if;
  if v_delta>0 then
    select coalesce(sum(roi.qty),0)::integer into v_booked_units
      from public.rental_order_items roi
      join public.rental_orders ro on ro.id=roi.order_id
      where roi.item_id=v_item.id and ro.order_status='booked'
        and v_maintenance.scheduled_date between ro.start_date and ro.end_date;
    if v_item.rented_stock+v_item.maintenance_stock+v_delta+v_booked_units>v_item.total_stock then
      raise exception 'Maintenance units exceed stock available for existing bookings';
    end if;
  end if;
  if v_delta<0 and v_item.maintenance_stock<abs(v_delta) then
    raise exception 'Inventory maintenance count must be reconciled before this status change';
  end if;
  if v_delta<>0 then
    update public.inventory_items
      set maintenance_stock=maintenance_stock+v_delta where id=v_item.id;
  end if;
  update public.equipment_maintenances
    set status=p_status,
        completion_date=case when p_status='completed' then p_completion_date else null end,
        completion_date_is_estimated=case when p_status='completed' then p_completion_date_is_estimated else false end,
        completion_date_estimate_reason=case
          when p_status='completed' and p_completion_date_is_estimated
          then btrim(p_completion_date_estimate_reason) else null end
    where id=p_id;
end $$;

create or replace function public.set_maintenance_status(
  p_id uuid,p_status text,p_completion_date date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.set_maintenance_status(p_id,p_status,p_completion_date,false,null);
end $$;

create or replace function public.set_maintenance_status(p_id uuid,p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Explicit maintenance completion date is required; use set_maintenance_status(uuid,text,date)';
end $$;

revoke all on function public.set_maintenance_status(uuid,text,date,boolean,text)
  from public,anon,authenticated;
revoke all on function public.set_maintenance_status(uuid,text,date)
  from public,anon,authenticated;
revoke all on function public.set_maintenance_status(uuid,text)
  from public,anon,authenticated;
grant execute on function public.set_maintenance_status(uuid,text,date,boolean,text)
  to authenticated;
grant execute on function public.set_maintenance_status(uuid,text,date)
  to authenticated;

create or replace function public.post_rental_completion_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_advance numeric(14,2);
  v_revenue numeric(14,2);
  v_receivable numeric(14,2);
  v_lines jsonb;
  v_period public.accounting_periods%rowtype;
  v_audit_id uuid;
begin
  if old.order_status='completed' or new.order_status<>'completed'
     or new.accounting_started_at is null then
    return new;
  end if;
  if new.end_date>current_date then
    raise exception 'Rental cannot be completed before its service end date';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id=new.id
  ) then
    raise exception 'Rental completion already has a journal; reconcile before changing status';
  end if;
  select * into v_period
    from public.accounting_periods
    where new.end_date between period_start and period_end
    for update;
  if not found then
    raise exception 'No accounting period covers the rental service end date';
  end if;

  if not v_period.is_open or v_period.is_published then
    insert into public.rental_recognition_adjustment_queue(
      order_id,order_number,service_end_date,total_amount
    ) values (new.id,new.order_number,new.end_date,new.total_amount)
    on conflict (order_id) do nothing;
    insert into public.rental_transaction_date_audit_log(
      order_id,order_number,source_type,source_id,
      old_transaction_date,new_transaction_date,
      old_accounting_date,new_accounting_date,
      old_recognition_date,new_recognition_date,
      old_is_estimated,new_is_estimated,reason,actor_id
    ) values (
      new.id,new.order_number,'rental_income',new.id,null,new.end_date,
      null,null,null,new.end_date,false,false,
      'Rental completion requires Finance approval and posting in an open period',
      auth.uid()
    ) returning id into v_audit_id;
    insert into public.rental_transaction_date_adjustment_queue(
      audit_log_id,source_type,source_id,original_journal_entry_id,reason,actor_id
    ) values (
      v_audit_id,'rental_completion',new.id,null,
      'Rental completion recognition in a closed period',auth.uid()
    );
    return new;
  end if;

  v_revenue:=new.total_amount;
  if v_revenue<=0 then return new; end if;
  select coalesce(sum(amount_recognized),0) into v_advance
    from public.revenue_records
    where order_id=new.id and revenue_type='unearned_revenue'
      and transaction_date<=current_date;
  if v_advance<>new.deposit_amount or v_advance>v_revenue then
    raise exception 'Customer advance records do not reconcile with the rental deposit';
  end if;
  v_receivable:=v_revenue-v_advance;
  v_lines:='[]'::jsonb;
  if v_advance>0 then
    v_lines:=v_lines||jsonb_build_array(
      jsonb_build_object('account_code','2101','debit',v_advance,'credit',0)
    );
  end if;
  if v_receivable>0 then
    v_lines:=v_lines||jsonb_build_array(
      jsonb_build_object('account_code','1201','debit',v_receivable,'credit',0)
    );
  end if;
  v_lines:=v_lines||jsonb_build_array(
    jsonb_build_object('account_code','4101','debit',0,'credit',v_revenue)
  );
  perform public.post_accounting_entry(
    new.end_date,'Pendapatan rental selesai','rental_completion',new.id,v_lines
  );
  update public.revenue_records
    set revenue_type='earned_revenue',recognition_date=new.end_date
    where order_id=new.id and revenue_type='unearned_revenue'
      and transaction_date<=current_date;
  if v_receivable>0 then
    insert into public.revenue_records(
      order_id,transaction_date,recognition_date,
      amount_recognized,revenue_type,notes
    ) values (
      new.id,new.end_date,new.end_date,v_receivable,
      'earned_revenue','Rental completion revenue'
    )
    on conflict (order_id)
      where revenue_type='earned_revenue'
        and notes='Rental completion revenue'
      do nothing;
  end if;
  return new;
end $$;

create or replace function public.request_rental_completion_period_adjustment(
  p_order_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.rental_orders%rowtype;
  v_recognition public.rental_recognition_adjustment_queue%rowtype;
  v_audit_id uuid;
begin
  if coalesce(public.current_app_role(),'')<>'admin' then
    raise exception 'Only Admin may request a closed-period rental completion correction';
  end if;
  if p_order_id is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason))>500 then
    raise exception 'Rental order and a request reason are required';
  end if;
  select * into v_order from public.rental_orders where id=p_order_id for update;
  if not found or v_order.order_status<>'completed' then
    raise exception 'Completed rental was not found';
  end if;
  select * into v_recognition
    from public.rental_recognition_adjustment_queue
    where order_id=p_order_id and status='pending'
    for update;
  if not found then raise exception 'Pending rental recognition request was not found'; end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id=p_order_id
  ) then
    raise exception 'Rental completion already has a journal; reconcile the existing entry';
  end if;
  if exists (
    select 1 from public.rental_transaction_date_adjustment_queue
    where source_type='rental_completion' and source_id=p_order_id
      and status in ('pending_approval','approved','posted')
  ) then
    raise exception 'Rental completion already has a unified correction request';
  end if;
  insert into public.rental_transaction_date_audit_log(
    order_id,order_number,source_type,source_id,
    old_transaction_date,new_transaction_date,
    old_accounting_date,new_accounting_date,
    old_recognition_date,new_recognition_date,
    old_is_estimated,new_is_estimated,reason,actor_id
  ) values (
    v_order.id,v_order.order_number,'rental_income',v_order.id,null,v_order.end_date,
    null,null,null,v_order.end_date,false,false,btrim(p_reason),auth.uid()
  ) returning id into v_audit_id;
  insert into public.rental_transaction_date_adjustment_queue(
    audit_log_id,source_type,source_id,original_journal_entry_id,reason,actor_id
  ) values (
    v_audit_id,'rental_completion',v_order.id,null,btrim(p_reason),auth.uid()
  );
  return v_audit_id;
end $$;

revoke all on function public.request_rental_completion_period_adjustment(uuid,text)
  from public,anon,authenticated;
grant execute on function public.request_rental_completion_period_adjustment(uuid,text)
  to authenticated;

create or replace function public.post_rental_completion_period_adjustment(
  p_order_id uuid,p_adjustment_date date,p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Use the unified Admin request, Finance approval, and separate Finance posting workflow';
end $$;
revoke all on function public.post_rental_completion_period_adjustment(uuid,date,text)
  from public,anon,authenticated;

create or replace function public.prevent_mutation_of_closed_period_journals()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_entry_date date;
  v_open boolean;
  v_published boolean;
begin
  if tg_table_name='accounting_journal_entries' then
    if tg_op='INSERT' then
      v_entry_date:=new.entry_date;
    else
      v_entry_date:=old.entry_date;
    end if;
  else
    if tg_op='INSERT' then
      select entry_date into v_entry_date
        from public.accounting_journal_entries where id=new.journal_entry_id;
    else
      select entry_date into v_entry_date
        from public.accounting_journal_entries where id=old.journal_entry_id;
    end if;
  end if;
  if v_entry_date is null then
    if tg_op='DELETE' and tg_table_name='accounting_journal_lines' then
      return old;
    end if;
    raise exception 'Journal entry date could not be verified';
  end if;
  select is_open,is_published into v_open,v_published
    from public.accounting_periods
    where v_entry_date between period_start and period_end
    for share;
  if not found or not v_open or v_published then
    raise exception 'Journal entries in closed or published periods are immutable';
  end if;
  if tg_table_name='accounting_journal_entries' and tg_op='UPDATE'
     and new.entry_date is distinct from old.entry_date then
    select is_open,is_published into v_open,v_published
      from public.accounting_periods
      where new.entry_date between period_start and period_end
      for share;
    if not found or not v_open or v_published then
      raise exception 'Journal entries cannot be moved into a closed or published period';
    end if;
  elsif tg_table_name='accounting_journal_lines' and tg_op='UPDATE'
        and new.journal_entry_id is distinct from old.journal_entry_id then
    select entry.entry_date into v_entry_date
      from public.accounting_journal_entries entry
      where entry.id=new.journal_entry_id;
    if v_entry_date is null then raise exception 'New journal entry was not found'; end if;
    select is_open,is_published into v_open,v_published
      from public.accounting_periods
      where v_entry_date between period_start and period_end
      for share;
    if not found or not v_open or v_published then
      raise exception 'Journal lines cannot be moved into a closed or published period';
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;

revoke all on function public.prevent_mutation_of_closed_period_journals()
  from public,anon,authenticated;
drop trigger if exists trg_protect_closed_period_journal_entries
  on public.accounting_journal_entries;
create trigger trg_protect_closed_period_journal_entries
before insert or update or delete on public.accounting_journal_entries
for each row execute function public.prevent_mutation_of_closed_period_journals();
drop trigger if exists trg_protect_closed_period_journal_lines
  on public.accounting_journal_lines;
create trigger trg_protect_closed_period_journal_lines
before insert or update or delete on public.accounting_journal_lines
for each row execute function public.prevent_mutation_of_closed_period_journals();

create or replace function public.prevent_mutation_of_published_report_snapshots()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Published as-issued report snapshots are immutable';
end $$;
revoke all on function public.prevent_mutation_of_published_report_snapshots()
  from public,anon,authenticated;
drop trigger if exists trg_immutable_accounting_period_report_snapshots
  on public.accounting_period_report_snapshots;
create trigger trg_immutable_accounting_period_report_snapshots
before update or delete on public.accounting_period_report_snapshots
for each row execute function public.prevent_mutation_of_published_report_snapshots();

create or replace function public.rental_transaction_date_policy_version()
returns text
language sql
security definer
set search_path = ''
as $$ select 'unified-approval-v4'::text $$;
revoke all on function public.rental_transaction_date_policy_version()
  from public,anon;
grant execute on function public.rental_transaction_date_policy_version()
  to authenticated;

commit;
notify pgrst,'reload schema';
