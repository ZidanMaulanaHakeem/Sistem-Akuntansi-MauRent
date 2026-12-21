-- Additive, data-preserving hardening for rental, maintenance, and role access.
-- Apply only after taking a restorable Supabase backup and reviewing existing data.
begin;

alter table public.rental_orders
  add column if not exists idempotency_key uuid,
  add column if not exists damage_claim_amount numeric(14,2) not null default 0;
alter table public.revenue_records
  add column if not exists recognition_date date;

create unique index if not exists idx_rental_orders_idempotency_key
  on public.rental_orders(idempotency_key);
create index if not exists idx_rental_orders_status_dates
  on public.rental_orders(order_status, start_date, end_date);
create index if not exists idx_rental_order_items_item
  on public.rental_order_items(item_id, order_id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'rental_orders_damage_claim_nonnegative'
      and conrelid = 'public.rental_orders'::regclass
  ) then
    alter table public.rental_orders
      add constraint rental_orders_damage_claim_nonnegative
      check (damage_claim_amount >= 0);
  end if;
end $$;

create sequence if not exists public.rental_order_number_seq;

do $$
declare last_order_number bigint;
begin
  select coalesce(max(substring(order_number from '([0-9]+)$')::bigint), 0)
    into last_order_number
    from public.rental_orders;
  if last_order_number = 0 then
    perform setval('public.rental_order_number_seq', 1, false);
  else
    perform setval(
      'public.rental_order_number_seq',
      greatest(last_order_number, (select last_value from public.rental_order_number_seq)),
      true
    );
  end if;
end $$;

create or replace function public.current_app_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select role from public.users_profile where id = auth.uid()
$$;

revoke all on function public.current_app_role() from public, anon;
grant execute on function public.current_app_role() to authenticated;

-- A signup request must never be able to assign itself a privileged role.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.users_profile(id, full_name, role)
  values(new.id, coalesce(new.raw_user_meta_data->>'full_name', 'MauRent User'), 'crew_technician')
  on conflict(id) do update set full_name = excluded.full_name;
  return new;
end $$;

-- Replace the previous blanket authenticated-user policies.
do $$
declare p record;
begin
  for p in
    select policyname, tablename
    from pg_policies
    where schemaname = 'public'
      and tablename in (
        'users_profile', 'inventory_items', 'rental_orders',
        'rental_order_items', 'equipment_maintenances', 'revenue_records'
      )
  loop
    if p.policyname like 'authenticated_all_%'
       or p.policyname = any(array[
         'users_profile_read', 'users_profile_admin_update', 'inventory_read',
         'inventory_admin_write', 'rental_orders_read', 'rental_order_items_read',
         'maintenance_read', 'revenue_finance_read'
       ]) then
      execute format('drop policy %I on public.%I', p.policyname, p.tablename);
    else
      raise exception 'Unexpected RLS policy %.%; review it before applying this migration',
        p.tablename, p.policyname;
    end if;
  end loop;
end $$;

create policy users_profile_read
  on public.users_profile for select to authenticated
  using (id = auth.uid() or public.current_app_role() = 'admin');
create policy users_profile_admin_update
  on public.users_profile for update to authenticated
  using (public.current_app_role() = 'admin')
  with check (public.current_app_role() = 'admin');

create policy inventory_read
  on public.inventory_items for select to authenticated
  using (public.current_app_role() in ('admin', 'finance', 'crew_technician'));
create policy inventory_admin_write
  on public.inventory_items for all to authenticated
  using (public.current_app_role() = 'admin')
  with check (public.current_app_role() = 'admin');

create policy rental_orders_read
  on public.rental_orders for select to authenticated
  using (public.current_app_role() in ('admin', 'finance', 'crew_technician'));
create policy rental_order_items_read
  on public.rental_order_items for select to authenticated
  using (public.current_app_role() in ('admin', 'finance', 'crew_technician'));

create policy maintenance_read
  on public.equipment_maintenances for select to authenticated
  using (public.current_app_role() in ('admin', 'finance', 'crew_technician'));

create policy revenue_finance_read
  on public.revenue_records for select to authenticated
  using (public.current_app_role() in ('admin', 'finance'));

-- Direct table writes are replaced with transactional RPCs where multiple rows
-- or stock counters must remain consistent.
revoke select on public.inventory_items, public.rental_orders, public.rental_order_items from authenticated;
revoke insert, update, delete on public.users_profile from authenticated;
grant update (full_name, role) on public.users_profile to authenticated;
revoke insert, update, delete on public.inventory_items from authenticated;
revoke insert, update, delete on public.rental_orders from authenticated;
revoke insert, update, delete on public.rental_order_items from authenticated;
revoke insert, update, delete on public.equipment_maintenances from authenticated;
revoke insert, update, delete on public.revenue_records from authenticated;

revoke all on function public.apply_rental_stock(uuid, integer) from public, anon, authenticated;
revoke all on function public.record_order_revenue(uuid, text, numeric, text) from public, anon, authenticated;

create or replace view public.inventory_operational as
select id, item_code, name, category, total_stock, rented_stock,
       maintenance_stock, status, created_at, updated_at
from public.inventory_items
where public.current_app_role() in ('admin', 'finance', 'crew_technician');

revoke all on public.inventory_operational from public, anon;
grant select on public.inventory_operational to authenticated;

create or replace function public.list_inventory_financial()
returns setof public.inventory_items
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(public.current_app_role(), '') not in ('admin', 'finance') then
    raise exception 'Not authorized to read inventory rental rates';
  end if;
  return query select i.* from public.inventory_items i order by i.created_at desc;
end $$;

create or replace function public.save_inventory_item(p_id uuid, p_item jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare v_id uuid;
begin
  if coalesce(public.current_app_role(), '') <> 'admin' then
    raise exception 'Only Admin may change inventory';
  end if;
  if coalesce(jsonb_typeof(p_item), '') <> 'object'
     or nullif(btrim(p_item->>'item_code'), '') is null
     or nullif(btrim(p_item->>'name'), '') is null then
    raise exception 'Inventory code and name are required';
  end if;
  if p_id is null then
    insert into public.inventory_items(
      item_code, name, category, total_stock, rental_rate_per_day, status,
      rented_stock, maintenance_stock
    ) values (
      btrim(p_item->>'item_code'), btrim(p_item->>'name'), p_item->>'category',
      (p_item->>'total_stock')::integer,
      (p_item->>'rental_rate_per_day')::numeric, p_item->>'status', 0, 0
    ) returning id into v_id;
  else
    update public.inventory_items
      set item_code = btrim(p_item->>'item_code'),
          name = btrim(p_item->>'name'),
          category = p_item->>'category',
          total_stock = (p_item->>'total_stock')::integer,
          rental_rate_per_day = (p_item->>'rental_rate_per_day')::numeric,
          status = p_item->>'status'
      where id = p_id
      returning id into v_id;
    if v_id is null then raise exception 'Inventory item was not found'; end if;
  end if;
  return v_id;
end $$;

create or replace view public.rental_orders_operational as
select id, order_number, customer_name, event_name, start_date, end_date,
       total_days, order_status, created_at
from public.rental_orders
where public.current_app_role() in ('admin', 'finance', 'crew_technician');

create or replace view public.rental_order_items_operational as
select id, order_id, item_id, qty
from public.rental_order_items
where public.current_app_role() in ('admin', 'finance', 'crew_technician');

revoke all on public.rental_orders_operational, public.rental_order_items_operational from public, anon;
grant select on public.rental_orders_operational, public.rental_order_items_operational to authenticated;

create or replace function public.list_rental_orders_financial()
returns table (
  id uuid, order_number text, customer_name text, event_name text,
  start_date date, end_date date, total_days integer, total_amount numeric,
  deposit_amount numeric, payment_status text, order_status text,
  created_at timestamptz, damage_claim_amount numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(public.current_app_role(), '') not in ('admin', 'finance') then
    raise exception 'Not authorized to read financial rental amounts';
  end if;
  return query
    select ro.id, ro.order_number, ro.customer_name, ro.event_name,
           ro.start_date, ro.end_date, ro.total_days, ro.total_amount,
           ro.deposit_amount, ro.payment_status, ro.order_status,
           ro.created_at, ro.damage_claim_amount
    from public.rental_orders ro
    order by ro.created_at desc;
end $$;

create or replace function public.list_rental_order_items_financial()
returns table (
  id uuid, order_id uuid, item_id uuid, qty integer,
  price_per_day numeric, subtotal numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(public.current_app_role(), '') not in ('admin', 'finance') then
    raise exception 'Not authorized to read financial rental amounts';
  end if;
  return query
    select roi.id, roi.order_id, roi.item_id, roi.qty,
           roi.price_per_day, roi.subtotal
    from public.rental_order_items roi
    order by roi.order_id;
end $$;

create or replace function public.create_rental_order(
  p_order jsonb,
  p_items jsonb,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_existing_id uuid;
  v_start date;
  v_end date;
  v_days integer;
  v_deposit numeric(14,2);
  v_total numeric(14,2) := 0;
  v_order_id uuid;
  v_order_number text;
  v_sequence_number bigint;
  v_rate numeric(14,2);
  v_line record;
  v_item public.inventory_items%rowtype;
  v_overlap_qty integer;
begin
  if coalesce(v_role, '') not in ('admin', 'finance', 'crew_technician') then
    raise exception 'Not authorized to create rental orders';
  end if;
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_idempotency_key::text));
  select id into v_existing_id
    from public.rental_orders
    where idempotency_key = p_idempotency_key;
  if v_existing_id is not null then
    return v_existing_id;
  end if;
  if coalesce(jsonb_typeof(p_order), '') <> 'object'
     or coalesce(jsonb_typeof(p_items), '') <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'A rental order and at least one equipment line are required';
  end if;

  v_start := (p_order->>'start_date')::date;
  v_end := (p_order->>'end_date')::date;
  v_deposit := coalesce((p_order->>'deposit_amount')::numeric, 0);
  if v_end < v_start then raise exception 'End date cannot be before start date'; end if;
  if v_deposit < 0 then raise exception 'Deposit cannot be negative'; end if;
  if v_role = 'crew_technician' and v_deposit > 0 then
    raise exception 'Only Admin or Finance may record a booking deposit';
  end if;
  if nullif(btrim(p_order->>'customer_name'), '') is null
     or nullif(btrim(p_order->>'event_name'), '') is null then
    raise exception 'Customer and event names are required';
  end if;
  if exists (
    select 1
    from jsonb_array_elements(p_items) as line(value)
    group by line.value->>'item_id'
    having count(*) > 1
  ) then
    raise exception 'Each equipment item may appear only once in an order';
  end if;

  v_days := v_end - v_start + 1;
  for v_line in
    select (line.value->>'item_id')::uuid as item_id,
           (line.value->>'qty')::integer as qty
    from jsonb_array_elements(p_items) as line(value)
    order by (line.value->>'item_id')::uuid
  loop
    if v_line.qty is null or v_line.qty < 1 then
      raise exception 'Equipment quantity must be at least one';
    end if;
    select * into v_item
      from public.inventory_items
      where id = v_line.item_id
      for update;
    if not found then raise exception 'Selected equipment was not found'; end if;
    if v_item.status = 'out_of_service' then
      raise exception 'Equipment % is out of service', v_item.name;
    end if;
    -- Active rentals are already included in rented_stock; add booked reservations only.
    select coalesce(sum(roi.qty), 0)::integer into v_overlap_qty
      from public.rental_order_items roi
      join public.rental_orders ro on ro.id = roi.order_id
      where roi.item_id = v_line.item_id
        and ro.order_status = 'booked'
        and daterange(ro.start_date, ro.end_date, '[]')
            && daterange(v_start, v_end, '[]');
    if v_item.rented_stock + v_overlap_qty + v_line.qty
       > v_item.total_stock - v_item.maintenance_stock then
      raise exception 'Insufficient equipment availability for % during the selected dates', v_item.name;
    end if;
    v_total := v_total + v_item.rental_rate_per_day * v_line.qty * v_days;
  end loop;

  v_sequence_number := nextval('public.rental_order_number_seq');
  v_order_number := format(
    'MR-%s-%s',
    extract(year from current_date)::integer,
    lpad(v_sequence_number::text, 4, '0')
  );
  insert into public.rental_orders(
    order_number, customer_name, event_name, start_date, end_date, total_days,
    total_amount, deposit_amount, payment_status, order_status, idempotency_key
  ) values (
    v_order_number, btrim(p_order->>'customer_name'), btrim(p_order->>'event_name'),
    v_start, v_end, v_days, v_total, v_deposit,
    case when v_deposit >= v_total then 'fully_paid' else 'dp_unearned' end,
    'booked', p_idempotency_key
  ) on conflict (idempotency_key) do nothing returning id into v_order_id;
  if v_order_id is null then
    select id into v_order_id from public.rental_orders
      where idempotency_key = p_idempotency_key;
    return v_order_id;
  end if;

  for v_line in
    select (line.value->>'item_id')::uuid as item_id,
           (line.value->>'qty')::integer as qty
    from jsonb_array_elements(p_items) as line(value)
    order by (line.value->>'item_id')::uuid
  loop
    select rental_rate_per_day into v_rate
      from public.inventory_items where id = v_line.item_id;
    insert into public.rental_order_items(order_id, item_id, qty, price_per_day, subtotal)
    values (
      v_order_id, v_line.item_id, v_line.qty, v_rate,
      v_rate * v_line.qty * v_days
    );
  end loop;

  if v_deposit > 0 then
    insert into public.revenue_records(
      order_id, transaction_date, amount_recognized, revenue_type, notes
    ) values (
      v_order_id, current_date, v_deposit, 'unearned_revenue', 'DP / booking deposit'
    );
  end if;
  return v_order_id;
end $$;

create or replace function public.set_rental_order_status(
  p_order_id uuid,
  p_status text,
  p_overdue_penalty numeric default 0,
  p_damage_claim numeric default 0
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_line record;
  v_item public.inventory_items%rowtype;
begin
  if coalesce(v_role, '') not in ('admin', 'finance', 'crew_technician') then
    raise exception 'Not authorized to change rental order status';
  end if;
  if p_status not in ('active_rent', 'completed', 'cancelled') then
    raise exception 'Unsupported rental order status';
  end if;
  if coalesce(p_overdue_penalty, 0) < 0 or coalesce(p_damage_claim, 0) < 0 then
    raise exception 'Penalty and damage claim cannot be negative';
  end if;
  if v_role = 'crew_technician' and coalesce(p_overdue_penalty, 0) > 0 then
    raise exception 'Only Admin or Finance may record an overdue penalty';
  end if;

  select * into v_order
    from public.rental_orders
    where id = p_order_id
    for update;
  if not found then raise exception 'Rental order was not found'; end if;
  if v_order.order_status = p_status then return; end if;

  if v_order.order_status = 'booked' and p_status = 'active_rent' then
    for v_line in
      select item_id, qty from public.rental_order_items
      where order_id = p_order_id order by item_id
    loop
      select * into v_item from public.inventory_items
        where id = v_line.item_id for update;
      if v_item.rented_stock + v_item.maintenance_stock + v_line.qty
         + (
           select coalesce(sum(other_items.qty), 0)
           from public.rental_order_items other_items
           join public.rental_orders other_orders on other_orders.id = other_items.order_id
           where other_items.item_id = v_line.item_id
             and other_orders.order_status = 'booked'
             and other_orders.id <> p_order_id
             and daterange(other_orders.start_date, other_orders.end_date, '[]')
                 && daterange(v_order.start_date, v_order.end_date, '[]')
         ) > v_item.total_stock then
        raise exception 'Insufficient physical stock to start rental for %', v_item.name;
      end if;
      update public.inventory_items
        set rented_stock = rented_stock + v_line.qty
        where id = v_line.item_id;
    end loop;
  elsif v_order.order_status = 'active_rent' and p_status = 'completed' then
    for v_line in
      select item_id, qty from public.rental_order_items
      where order_id = p_order_id order by item_id
    loop
      select * into v_item from public.inventory_items
        where id = v_line.item_id for update;
      if v_item.rented_stock < v_line.qty then
        raise exception 'Inventory count for % must be reconciled before check-in', v_item.name;
      end if;
      update public.inventory_items
        set rented_stock = rented_stock - v_line.qty
        where id = v_line.item_id;
    end loop;
  elsif v_order.order_status = 'booked' and p_status = 'cancelled' then
    if v_order.deposit_amount > 0 then
      raise exception 'Resolve the recorded deposit before cancelling this booking';
    end if;
    null;
  else
    raise exception 'Invalid rental status transition: % to %', v_order.order_status, p_status;
  end if;

  update public.rental_orders
    set order_status = p_status,
        damage_claim_amount = case when p_status = 'completed' then coalesce(p_damage_claim, 0) else damage_claim_amount end
    where id = p_order_id;

  if p_status = 'completed' and coalesce(p_overdue_penalty, 0) > 0 then
    insert into public.revenue_records(
      order_id, transaction_date, amount_recognized, revenue_type, notes
    ) values (
      p_order_id, current_date, p_overdue_penalty, 'overdue_penalty', 'Overdue fee'
    );
  end if;
end $$;

create or replace function public.create_maintenance_ticket(p_maintenance jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_id uuid;
  v_item_id uuid;
begin
  if coalesce(v_role, '') not in ('admin', 'crew_technician') then
    raise exception 'Not authorized to create maintenance tickets';
  end if;
  if jsonb_typeof(p_maintenance) <> 'object'
     or nullif(btrim(p_maintenance->>'title'), '') is null then
    raise exception 'Maintenance title is required';
  end if;
  v_item_id := (p_maintenance->>'item_id')::uuid;
  perform 1 from public.inventory_items where id = v_item_id for update;
  if not found then raise exception 'Selected equipment was not found'; end if;

  insert into public.equipment_maintenances(
    item_id, maintenance_type, title, description, scheduled_date, cost,
    technician_name, status, units
  ) values (
    v_item_id, p_maintenance->>'maintenance_type', btrim(p_maintenance->>'title'),
    nullif(p_maintenance->>'description', ''), (p_maintenance->>'scheduled_date')::date,
    coalesce((p_maintenance->>'cost')::numeric, 0),
    nullif(p_maintenance->>'technician_name', ''), 'scheduled',
    coalesce((p_maintenance->>'units')::integer, 1)
  ) returning id into v_id;
  return v_id;
end $$;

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
  if p_status not in ('scheduled', 'in_progress', 'completed', 'cancelled') then
    raise exception 'Unsupported maintenance status';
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

create or replace function public.recognize_unearned_revenue(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order_id uuid;
  v_order_status text;
begin
  if coalesce(v_role, '') not in ('admin', 'finance') then
    raise exception 'Not authorized to recognize revenue';
  end if;
  select order_id into v_order_id
    from public.revenue_records
    where id = p_id and revenue_type = 'unearned_revenue'
    for update;
  if v_order_id is null then
    raise exception 'Unearned revenue was not found or has already been recognized';
  end if;
  select order_status into v_order_status
    from public.rental_orders
    where id = v_order_id
    for update;
  if v_order_status is distinct from 'completed' then
    raise exception 'Rental must be completed before revenue can be recognized';
  end if;
  update public.revenue_records
    set revenue_type = 'earned_revenue', recognition_date = current_date
    where id = p_id and revenue_type = 'unearned_revenue';
  if not found then
    raise exception 'Unearned revenue was not found or has already been recognized';
  end if;
end $$;

revoke all on function public.create_rental_order(jsonb, jsonb, uuid) from public, anon;
revoke all on function public.set_rental_order_status(uuid, text, numeric, numeric) from public, anon;
revoke all on function public.create_maintenance_ticket(jsonb) from public, anon;
revoke all on function public.set_maintenance_status(uuid, text) from public, anon;
revoke all on function public.recognize_unearned_revenue(uuid) from public, anon;
revoke all on function public.list_rental_orders_financial() from public, anon;
revoke all on function public.list_rental_order_items_financial() from public, anon;
revoke all on function public.list_inventory_financial() from public, anon;
revoke all on function public.save_inventory_item(uuid, jsonb) from public, anon;
grant execute on function public.create_rental_order(jsonb, jsonb, uuid) to authenticated;
grant execute on function public.set_rental_order_status(uuid, text, numeric, numeric) to authenticated;
grant execute on function public.create_maintenance_ticket(jsonb) to authenticated;
grant execute on function public.set_maintenance_status(uuid, text) to authenticated;
grant execute on function public.recognize_unearned_revenue(uuid) to authenticated;
grant execute on function public.list_rental_orders_financial() to authenticated;
grant execute on function public.list_rental_order_items_financial() to authenticated;
grant execute on function public.list_inventory_financial() to authenticated;
grant execute on function public.save_inventory_item(uuid, jsonb) to authenticated;
commit;
notify pgrst, 'reload schema';
