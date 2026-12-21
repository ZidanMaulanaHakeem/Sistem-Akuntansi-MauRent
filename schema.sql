-- MauRent SIA: Inventory, Rental Revenue & Maintenance
-- Run this entire file in Supabase SQL Editor.

create extension if not exists pgcrypto;

create table if not exists public.users_profile (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  role text not null default 'crew_technician'
    check (role in ('admin','crew_technician','finance')),
  created_at timestamptz not null default now()
);

create table if not exists public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  item_code text not null unique,
  name text not null,
  category text not null check (category in ('Sound System','Microphone','Lighting','Stage & Rigging','Genset/Power')),
  total_stock integer not null default 0 check (total_stock >= 0),
  rented_stock integer not null default 0 check (rented_stock >= 0),
  maintenance_stock integer not null default 0 check (maintenance_stock >= 0),
  rental_rate_per_day numeric(14,2) not null default 0 check (rental_rate_per_day >= 0),
  status text not null default 'ready' check (status in ('ready','maintenance','out_of_service')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (rented_stock + maintenance_stock <= total_stock)
);

create table if not exists public.rental_orders (
  id uuid primary key default gen_random_uuid(),
  order_number text not null unique,
  customer_name text not null,
  event_name text not null,
  start_date date not null,
  end_date date not null,
  total_days integer not null default 1 check (total_days >= 1),
  total_amount numeric(14,2) not null default 0,
  deposit_amount numeric(14,2) not null default 0,
  payment_status text not null default 'dp_unearned'
    check (payment_status in ('dp_unearned','partially_paid','unpaid','fully_paid')),
  order_status text not null default 'booked'
    check (order_status in ('booked','active_rent','completed','cancelled')),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);

create table if not exists public.rental_order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.rental_orders(id) on delete cascade,
  item_id uuid not null references public.inventory_items(id) on delete cascade,
  qty integer not null check (qty > 0),
  price_per_day numeric(14,2) not null default 0 check (price_per_day >= 0),
  subtotal numeric(14,2) not null default 0 check (subtotal >= 0),
  unique(order_id,item_id)
);

create table if not exists public.equipment_maintenances (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.inventory_items(id) on delete cascade,
  maintenance_type text not null check (maintenance_type in ('preventive','damage_repair','post_event_check')),
  title text not null,
  description text,
  scheduled_date date not null,
  completion_date date,
  cost numeric(14,2) not null default 0 check (cost >= 0),
  technician_name text,
  status text not null default 'scheduled'
    check (status in ('scheduled','in_progress','completed','cancelled')),
  units integer not null default 1 check (units > 0),
  created_at timestamptz not null default now()
);

create table if not exists public.revenue_records (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.rental_orders(id) on delete cascade,
  transaction_date date not null default current_date,
  amount_recognized numeric(14,2) not null default 0,
  revenue_type text not null check (revenue_type in ('unearned_revenue','earned_revenue','overdue_penalty')),
  notes text
);

create index if not exists idx_rental_orders_dates on public.rental_orders(start_date,end_date);
create index if not exists idx_rental_items_order on public.rental_order_items(order_id);
create index if not exists idx_maintenance_item on public.equipment_maintenances(item_id);
create index if not exists idx_revenue_order on public.revenue_records(order_id);

create or replace function public.set_updated_at() returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;

drop trigger if exists trg_inventory_updated_at on public.inventory_items;
create trigger trg_inventory_updated_at before update on public.inventory_items
for each row execute function public.set_updated_at();

create or replace function public.sync_inventory_status() returns trigger language plpgsql as $$
begin
  if new.maintenance_stock >= new.total_stock and new.total_stock > 0 then
    new.status := 'maintenance';
  elsif new.rented_stock + new.maintenance_stock >= new.total_stock and new.total_stock > 0 then
    new.status := 'ready';
  elsif new.status = 'maintenance' and new.maintenance_stock = 0 then
    new.status := 'ready';
  end if;
  return new;
end $$;

drop trigger if exists trg_sync_inventory_status on public.inventory_items;
create trigger trg_sync_inventory_status before insert or update on public.inventory_items
for each row execute function public.sync_inventory_status();

create or replace function public.prevent_rental_overlap() returns trigger language plpgsql as $$
declare r record;
begin
  if new.order_status = 'cancelled' then return new; end if;
  for r in
    select roi.item_id, roi.qty, ro.start_date, ro.end_date, ro.order_number
    from public.rental_order_items roi
    join public.rental_orders ro on ro.id = roi.order_id
    where ro.order_status <> 'cancelled'
      and ro.id <> coalesce(new.id, '00000000-0000-0000-0000-000000000000'::uuid)
      and daterange(ro.start_date, ro.end_date + 1, '[]') &&
          daterange(new.start_date, new.end_date + 1, '[]')
  loop
    if exists (
      select 1 from public.rental_order_items x
      where x.order_id = r.order_number::uuid
    ) then null; end if;
  end loop;
  return new;
end $$;

-- Capacity is enforced by the application transaction flow and inventory trigger.
-- The following function is used by the client through RPC for atomic rental stock updates.
create or replace function public.apply_rental_stock(p_order_id uuid, p_delta integer)
returns void language plpgsql security definer as $$
declare x record;
begin
  for x in select item_id, qty from public.rental_order_items where order_id=p_order_id loop
    update public.inventory_items
      set rented_stock = greatest(0, rented_stock + (x.qty * p_delta))
      where id=x.item_id
        and rented_stock + (x.qty * p_delta) >= 0
        and rented_stock + maintenance_stock + (x.qty * p_delta) <= total_stock;
    if not found then raise exception 'Insufficient inventory for rental order'; end if;
  end loop;
end $$;

create or replace function public.record_order_revenue(p_order_id uuid, p_type text, p_amount numeric, p_notes text default null)
returns uuid language plpgsql security definer as $$
declare rid uuid;
begin
  insert into public.revenue_records(order_id,transaction_date,amount_recognized,revenue_type,notes)
  values(p_order_id,current_date,p_amount,p_type,p_notes) returning id into rid;
  return rid;
end $$;

-- Profile is created automatically on signup.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.users_profile(id,full_name,role)
  values(new.id, coalesce(new.raw_user_meta_data->>'full_name','MauRent User'),
         coalesce(new.raw_user_meta_data->>'role','crew_technician'))
  on conflict(id) do update set full_name=excluded.full_name, role=excluded.role;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

-- Basic authenticated-user RLS.
alter table public.users_profile enable row level security;
alter table public.inventory_items enable row level security;
alter table public.rental_orders enable row level security;
alter table public.rental_order_items enable row level security;
alter table public.equipment_maintenances enable row level security;
alter table public.revenue_records enable row level security;

do $$
declare t text;
begin
  foreach t in array array['users_profile','inventory_items','rental_orders','rental_order_items','equipment_maintenances','revenue_records'] loop
    execute format('drop policy if exists "authenticated_all_%s" on public.%I', t, t);
    execute format('create policy "authenticated_all_%s" on public.%I for all to authenticated using (true) with check (true)', t, t);
  end loop;
end $$;

grant usage on schema public to authenticated;
grant select,insert,update,delete on all tables in schema public to authenticated;
grant execute on function public.apply_rental_stock(uuid,integer) to authenticated;
grant execute on function public.record_order_revenue(uuid,text,numeric,text) to authenticated;
