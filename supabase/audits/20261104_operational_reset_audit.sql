-- Read-only pre-reset audit. Every statement in this file is SELECT-only.
-- Run in Supabase SQL Editor and save/export every result before sharing it.

-- 1) Confirm which relevant tables exist in this Supabase project.
select table_name, to_regclass(format('public.%I', table_name)) as relation
from (values
  ('users_profile'),
  ('inventory_items'),
  ('rental_orders'),
  ('rental_order_items'),
  ('equipment_maintenances'),
  ('revenue_records'),
  ('rental_payments'),
  ('accounting_accounts'),
  ('accounting_periods'),
  ('accounting_journal_entries'),
  ('accounting_journal_lines')
) as required_tables(table_name)
order by table_name;

-- 2) Inventory all public tables and their foreign-key relationships.
select
  source.relname as table_name,
  constraint_row.conname as foreign_key,
  target_namespace.nspname as referenced_schema,
  target.relname as referenced_table,
  pg_get_constraintdef(constraint_row.oid) as relationship
from pg_constraint constraint_row
join pg_class source on source.oid = constraint_row.conrelid
join pg_namespace source_namespace on source_namespace.oid = source.relnamespace
join pg_class target on target.oid = constraint_row.confrelid
join pg_namespace target_namespace on target_namespace.oid = target.relnamespace
where constraint_row.contype = 'f'
  and source_namespace.nspname = 'public'
order by source.relname, constraint_row.conname;

-- 3) Rental-order records. Names are included so the owner can classify actual
--    transactions; redact personal data before sharing results if needed.
select
  id, order_number, customer_name, event_name, created_at,
  start_date, end_date, order_status, payment_status,
  total_amount, deposit_amount, damage_claim_amount
from public.rental_orders
order by created_at, order_number;

-- 4) Rental line items and their linked orders/equipment.
select
  order_row.id as order_id, order_row.order_number,
  order_row.order_status, order_row.created_at as order_created_at,
  item_row.id as order_item_id, inventory.id as inventory_item_id,
  inventory.item_code, inventory.name as equipment_name,
  item_row.qty, item_row.price_per_day, item_row.subtotal
from public.rental_order_items item_row
join public.rental_orders order_row on order_row.id = item_row.order_id
join public.inventory_items inventory on inventory.id = item_row.item_id
order by order_row.created_at, order_row.order_number, inventory.item_code;

-- 5) Maintenance records and their linked equipment.
select
  maintenance.id, maintenance.item_id, inventory.item_code,
  inventory.name as equipment_name, maintenance.title,
  maintenance.maintenance_type, maintenance.status, maintenance.units,
  maintenance.cost, maintenance.scheduled_date,
  maintenance.completion_date, maintenance.created_at
from public.equipment_maintenances maintenance
join public.inventory_items inventory on inventory.id = maintenance.item_id
order by maintenance.created_at, maintenance.id;

-- 6) Revenue subledger records and their linked orders.
select
  revenue.id, revenue.order_id, order_row.order_number,
  revenue.transaction_date, revenue.recognition_date,
  revenue.revenue_type, revenue.amount_recognized, revenue.notes
from public.revenue_records revenue
join public.rental_orders order_row on order_row.id = revenue.order_id
order by revenue.transaction_date, order_row.order_number, revenue.id;

-- 7) If query 1 confirms rental_payments exists, also run the separate,
--    optional file: 20261104_operational_reset_payment_rows.sql.

-- 8) Every journal source, not only known operational sources. Unknown/manual
--    sources may represent opening balances or valid adjustments; do not remove
--    them unless their owner confirms they are test transactions.
select
  entry.id as journal_entry_id, entry.entry_number, entry.entry_date,
  entry.source_type, entry.source_id, entry.description,
  entry.posted_at, entry.posted_by,
  line.id as journal_line_id, account.account_code, account.name as account_name,
  line.debit, line.credit, line.description as line_description
from public.accounting_journal_entries entry
join public.accounting_journal_lines line on line.journal_entry_id = entry.id
join public.accounting_accounts account on account.id = line.account_id
order by entry.entry_date, entry.entry_number, line.id;

-- 9) Journal totals by source and account. This helps detect remaining cash,
--    receivable, advance, income, penalty, and maintenance balances.
select
  entry.source_type, entry.source_id, entry.entry_date, entry.description,
  account.account_code, account.name as account_name,
  sum(line.debit) as total_debit,
  sum(line.credit) as total_credit,
  sum(line.debit - line.credit) as debit_balance
from public.accounting_journal_entries entry
join public.accounting_journal_lines line on line.journal_entry_id = entry.id
join public.accounting_accounts account on account.id = line.account_id
group by
  entry.source_type, entry.source_id, entry.entry_date, entry.description,
  account.account_code, account.name
order by entry.entry_date, entry.source_type, entry.source_id, account.account_code;

-- 10) Compare inventory operational counters with surviving active rentals and
--     in-progress maintenance. This is diagnostic only and never changes stock.
select
  inventory.id, inventory.item_code, inventory.name,
  inventory.total_stock, inventory.rented_stock,
  coalesce(active_rent.qty, 0) as active_rental_units,
  inventory.maintenance_stock,
  coalesce(active_maintenance.units, 0) as in_progress_maintenance_units,
  inventory.status
from public.inventory_items inventory
left join (
  select order_item.item_id, sum(order_item.qty)::integer as qty
  from public.rental_order_items order_item
  join public.rental_orders order_row on order_row.id = order_item.order_id
  where order_row.order_status = 'active_rent'
  group by order_item.item_id
) active_rent on active_rent.item_id = inventory.id
left join (
  select item_id, sum(units)::integer as units
  from public.equipment_maintenances
  where status = 'in_progress'
  group by item_id
) active_maintenance on active_maintenance.item_id = inventory.id
order by inventory.item_code;

-- 11) Confirm the accounting master data and periods to preserve.
select account_code, name, account_type, normal_balance, is_cash, is_active
from public.accounting_accounts
order by account_code;

select period_start, period_end, is_open, closed_at, closed_by
from public.accounting_periods
order by period_start;
