-- Add auditable maintenance cancellation and Admin-only deletion of erroneous
-- test tickets. Review and test in staging before production deployment.
begin;

create table if not exists public.maintenance_audit_log (
  id uuid primary key default gen_random_uuid(),
  maintenance_id uuid not null,
  item_name text not null,
  maintenance_type text not null,
  title text not null,
  action text not null check (action in ('cancel','hard_delete')),
  previous_status text not null,
  resulting_status text not null,
  cost numeric(14,2) not null default 0,
  reason text not null,
  actor_id uuid references auth.users(id),
  occurred_at timestamptz not null default now(),
  financial_summary jsonb not null default '{}'::jsonb
);

create index if not exists idx_maintenance_audit_log_ticket_time
  on public.maintenance_audit_log(maintenance_id, occurred_at desc);

alter table public.maintenance_audit_log enable row level security;
drop policy if exists maintenance_audit_log_admin_read
  on public.maintenance_audit_log;
create policy maintenance_audit_log_admin_read
  on public.maintenance_audit_log for select to authenticated
  using (public.current_app_role() = 'admin');
revoke all on public.maintenance_audit_log from public, anon, authenticated;
grant select on public.maintenance_audit_log to authenticated;

-- Cancellation is audited and must use its dedicated RPC.
create or replace function public.set_maintenance_status(p_id uuid, p_status text)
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
  if coalesce(v_role, '') not in ('admin', 'crew_technician') then
    raise exception 'Not authorized to change maintenance status';
  end if;
  if p_status not in ('scheduled', 'in_progress', 'completed') then
    raise exception 'Use cancel_maintenance_ticket to cancel a maintenance ticket';
  end if;

  select * into v_maintenance from public.equipment_maintenances
    where id = p_id for update;
  if not found then raise exception 'Maintenance ticket was not found'; end if;
  if v_maintenance.status = p_status then return; end if;
  if v_maintenance.status in ('completed', 'cancelled') then
    raise exception 'Completed or cancelled maintenance tickets cannot be reopened';
  end if;

  if v_maintenance.status = 'in_progress' then
    v_delta := -v_maintenance.units;
  elsif p_status = 'in_progress' then
    v_delta := v_maintenance.units;
  end if;

  select * into v_item from public.inventory_items
    where id = v_maintenance.item_id for update;
  if v_delta > 0 then
    select coalesce(sum(roi.qty), 0)::integer into v_booked_units
      from public.rental_order_items roi
      join public.rental_orders ro on ro.id = roi.order_id
      where roi.item_id = v_item.id
        and ro.order_status = 'booked'
        and v_maintenance.scheduled_date between ro.start_date and ro.end_date;
    if v_item.rented_stock + v_item.maintenance_stock + v_delta + v_booked_units > v_item.total_stock then
      raise exception 'Maintenance units exceed stock available for existing bookings';
    end if;
  end if;
  if v_delta < 0 and v_item.maintenance_stock < abs(v_delta) then
    raise exception 'Inventory maintenance count must be reconciled before this status change';
  end if;

  if v_delta <> 0 then
    update public.inventory_items
      set maintenance_stock = maintenance_stock + v_delta
      where id = v_item.id;
  end if;
  update public.equipment_maintenances
    set status = p_status,
        completion_date = case when p_status = 'completed' then current_date else null end
    where id = p_id;
end $$;

create or replace function public.cancel_maintenance_ticket(
  p_id uuid,
  p_reason text,
  p_maintenance_id_confirmation text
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
  v_released integer := 0;
begin
  if coalesce(v_role, '') not in ('admin', 'crew_technician') then
    raise exception 'Not authorized to cancel maintenance';
  end if;
  if nullif(btrim(p_reason), '') is null or char_length(p_reason) > 500 then
    raise exception 'A cancellation reason of 1 to 500 characters is required';
  end if;

  select * into v_maintenance from public.equipment_maintenances
    where id = p_id for update;
  if not found then raise exception 'Maintenance ticket was not found'; end if;
  if v_maintenance.id::text is distinct from btrim(p_maintenance_id_confirmation) then
    raise exception 'Maintenance ID confirmation does not match';
  end if;
  if v_maintenance.status not in ('scheduled', 'in_progress', 'completed') then
    raise exception 'This maintenance ticket cannot be cancelled';
  end if;

  select * into v_item from public.inventory_items
    where id = v_maintenance.item_id for update;
  if not found then raise exception 'Related inventory item was not found'; end if;

  if v_maintenance.status = 'in_progress' then
    v_released := v_maintenance.units;
    if v_item.maintenance_stock < v_released then
      raise exception 'Inventory maintenance count must be reconciled before cancellation';
    end if;
    update public.inventory_items
      set maintenance_stock = maintenance_stock - v_released
      where id = v_item.id;
  end if;

  update public.equipment_maintenances
    set status = 'cancelled'
    where id = p_id;
  insert into public.maintenance_audit_log(
    maintenance_id,item_name,maintenance_type,title,action,
    previous_status,resulting_status,cost,reason,actor_id,financial_summary
  ) values (
    v_maintenance.id,v_item.name,v_maintenance.maintenance_type,v_maintenance.title,
    'cancel',v_maintenance.status,'cancelled',v_maintenance.cost,btrim(p_reason),
    auth.uid(),
    jsonb_build_object(
      'journal_entries',0,
      'inventory_units_released',v_released,
      'cost_preserved',true
    )
  );
end $$;

create or replace function public.hard_delete_erroneous_maintenance_ticket(
  p_id uuid,
  p_reason text,
  p_maintenance_id_confirmation text,
  p_confirm_erroneous_test_data boolean,
  p_confirm_no_actual_cost_or_payable boolean,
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
  v_maintenance public.equipment_maintenances%rowtype;
  v_item public.inventory_items%rowtype;
  v_journal_ids uuid[];
  v_line_count integer;
  v_journal_count integer;
  v_inventory_released integer := 0;
  v_account_net jsonb;
  v_summary jsonb;
  v_audit_id uuid;
begin
  if coalesce(v_role, '') <> 'admin' then
    raise exception 'Only Admin may permanently delete an erroneous maintenance ticket';
  end if;
  if nullif(btrim(p_reason), '') is null or char_length(p_reason) > 500 then
    raise exception 'A deletion reason of 1 to 500 characters is required';
  end if;
  if p_confirm_erroneous_test_data is distinct from true
     or p_confirm_no_actual_cost_or_payable is distinct from true
     or p_confirm_no_external_cash_movement is distinct from true
     or p_confirm_reports_unpublished is distinct from true then
    raise exception 'Confirm that this is erroneous test data with no actual cost, payable, cash movement, or published official report';
  end if;

  select * into v_maintenance from public.equipment_maintenances
    where id = p_id for update;
  if not found then raise exception 'Maintenance ticket was not found'; end if;
  if v_maintenance.id::text is distinct from btrim(p_maintenance_id_confirmation) then
    raise exception 'Maintenance ID confirmation does not match';
  end if;

  select * into v_item from public.inventory_items
    where id = v_maintenance.item_id for update;
  if not found then raise exception 'Related inventory item was not found'; end if;
  if v_maintenance.status = 'in_progress' then
    v_inventory_released := v_maintenance.units;
    if v_item.maintenance_stock < v_inventory_released then
      raise exception 'Inventory maintenance count must be reconciled before deletion';
    end if;
  end if;

  if exists (
    select 1 from public.accounting_journal_entries
    where source_id = p_id and source_type <> 'maintenance_completion'
  ) then
    raise exception 'Unexpected or manual journal sources reference this ticket; reconcile them before deletion';
  end if;

  select coalesce(array_agg(id), array[]::uuid[]),count(*)
    into v_journal_ids,v_journal_count
    from public.accounting_journal_entries
    where source_type = 'maintenance_completion' and source_id = p_id;
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
  select coalesce(jsonb_object_agg(summary.account_code,summary.net_balance),'{}'::jsonb)
    into v_account_net
    from (
      select account.account_code,
             sum(line.debit-line.credit)::numeric(14,2) as net_balance
      from public.accounting_journal_lines line
      join public.accounting_accounts account on account.id = line.account_id
      where line.journal_entry_id = any(v_journal_ids)
      group by account.account_code
    ) summary;

  v_summary := jsonb_build_object(
    'maintenance_ticket_deleted',true,
    'journal_entries_deleted',v_journal_count,
    'journal_lines_deleted',v_line_count,
    'removed_journal_net_by_account',v_account_net,
    'inventory_units_released',v_inventory_released,
    'inventory_master_preserved',true
  );
  insert into public.maintenance_audit_log(
    maintenance_id,item_name,maintenance_type,title,action,
    previous_status,resulting_status,cost,reason,actor_id,financial_summary
  ) values (
    v_maintenance.id,v_item.name,v_maintenance.maintenance_type,v_maintenance.title,
    'hard_delete',v_maintenance.status,'deleted',v_maintenance.cost,btrim(p_reason),
    auth.uid(),v_summary
  ) returning id into v_audit_id;

  if v_inventory_released > 0 then
    update public.inventory_items
      set maintenance_stock = maintenance_stock - v_inventory_released
      where id = v_item.id;
  end if;
  delete from public.accounting_journal_lines
    where journal_entry_id = any(v_journal_ids);
  delete from public.accounting_journal_entries
    where id = any(v_journal_ids);
  delete from public.equipment_maintenances where id = p_id;

  return jsonb_build_object(
    'maintenance_id',v_maintenance.id,
    'audit_log_id',v_audit_id,
    'deleted',v_summary
  );
end $$;

revoke all on function public.set_maintenance_status(uuid,text)
  from public, anon;
grant execute on function public.set_maintenance_status(uuid,text)
  to authenticated;
revoke all on function public.cancel_maintenance_ticket(uuid,text,text)
  from public, anon;
grant execute on function public.cancel_maintenance_ticket(uuid,text,text)
  to authenticated;
revoke all on function public.hard_delete_erroneous_maintenance_ticket(
  uuid,text,text,boolean,boolean,boolean,boolean
) from public, anon;
grant execute on function public.hard_delete_erroneous_maintenance_ticket(
  uuid,text,text,boolean,boolean,boolean,boolean
) to authenticated;

commit;
notify pgrst, 'reload schema';
