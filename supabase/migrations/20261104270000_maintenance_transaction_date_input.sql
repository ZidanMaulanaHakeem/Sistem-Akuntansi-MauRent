begin;

do $$
begin
  if to_regclass('public.equipment_maintenances') is null
     or to_regclass('public.inventory_items') is null
     or to_regclass('public.accounting_periods') is null
     or to_regclass('public.rental_accounting_date_adjustments') is null
     or to_regprocedure('public.current_app_role()') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null
     or not exists (
       select 1 from information_schema.columns
       where table_schema='public' and table_name='equipment_maintenances'
         and column_name='completion_date_is_estimated'
     ) then
    raise exception 'Maintenance date prerequisites are missing; apply migrations 2400, 2500, 2600, and accounting migrations first';
  end if;
end $$;

create or replace function public.post_maintenance_completion_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_transaction_date date := new.completion_date;
  v_accounting_date date;
begin
  if old.status = 'completed' or new.status <> 'completed'
     or new.cost <= 0 then
    return new;
  end if;
  if v_transaction_date is null then
    raise exception 'Maintenance completion date is required before completion can be posted';
  end if;

  v_accounting_date := v_transaction_date;
  if not exists (
    select 1 from public.accounting_periods
    where v_accounting_date between period_start and period_end
      and is_open and not is_published
  ) then
    v_accounting_date := current_date;
    if not exists (
      select 1 from public.accounting_periods
      where v_accounting_date between period_start and period_end
        and is_open and not is_published
    ) then
      raise exception 'Maintenance completion period is closed and no open adjustment period exists';
    end if;
    insert into public.rental_accounting_date_adjustments(
      source_type,source_id,transaction_date,accounting_date,reason,actor_id
    ) values (
      'maintenance_completion',new.id,v_transaction_date,v_accounting_date,
      'Maintenance selesai pada periode tertutup; jurnal diposting pada periode terbuka',
      auth.uid()
    )
    on conflict (source_type,source_id) do update
      set transaction_date=excluded.transaction_date,
          accounting_date=excluded.accounting_date,
          reason=excluded.reason,
          actor_id=excluded.actor_id,
          created_at=now();
  end if;

  perform public.post_accounting_entry(
    v_accounting_date,
    'Biaya maintenance selesai',
    'maintenance_completion',
    new.id,
    jsonb_build_array(
      jsonb_build_object('account_code','5101','debit',new.cost,'credit',0),
      jsonb_build_object('account_code','2201','debit',0,'credit',new.cost)
    )
  );
  return new;
end $$;

revoke all on function public.post_maintenance_completion_entry()
  from public, anon, authenticated;

create or replace function public.set_maintenance_status(
  p_id uuid,
  p_status text,
  p_completion_date date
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

  select * into v_maintenance
  from public.equipment_maintenances
  where id=p_id
  for update;
  if not found then raise exception 'Maintenance ticket was not found'; end if;
  if v_maintenance.status=p_status then
    if p_status='completed' and v_maintenance.completion_date is distinct from p_completion_date then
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
  from public.inventory_items
  where id=v_maintenance.item_id
  for update;
  if not found then raise exception 'Maintenance inventory item was not found'; end if;
  if v_delta>0 then
    select coalesce(sum(roi.qty),0)::integer into v_booked_units
    from public.rental_order_items roi
    join public.rental_orders ro on ro.id=roi.order_id
    where roi.item_id=v_item.id
      and ro.order_status='booked'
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
    set maintenance_stock=maintenance_stock+v_delta
    where id=v_item.id;
  end if;
  update public.equipment_maintenances
  set status=p_status,
      completion_date=case when p_status='completed' then p_completion_date else null end,
      completion_date_is_estimated=false,
      completion_date_estimate_reason=null
  where id=p_id;
end $$;

create or replace function public.set_maintenance_status(p_id uuid,p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.set_maintenance_status(
    p_id,p_status,case when p_status='completed' then current_date else null end
  );
end $$;

revoke all on function public.set_maintenance_status(uuid,text,date)
  from public, anon, authenticated;
revoke all on function public.set_maintenance_status(uuid,text)
  from public, anon, authenticated;
grant execute on function public.set_maintenance_status(uuid,text,date)
  to authenticated;
grant execute on function public.set_maintenance_status(uuid,text)
  to authenticated;

commit;
notify pgrst,'reload schema';
