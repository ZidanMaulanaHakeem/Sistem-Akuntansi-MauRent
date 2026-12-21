-- Keep rental revenue subledger and maintenance costs in sync with posted journals.
begin;

insert into public.accounting_accounts(
  account_code, name, account_type, normal_balance
)
values ('2201', 'Utang Maintenance', 'liability', 'credit')
on conflict (account_code) do nothing;

create unique index if not exists idx_revenue_rental_completion_once
  on public.revenue_records(order_id)
  where revenue_type = 'earned_revenue'
    and notes = 'Rental completion revenue';

create or replace function public.record_rental_completion_revenue()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_receivable numeric(14,2);
  v_entry_date date;
begin
  if old.order_status = 'completed' or new.order_status <> 'completed' then
    return new;
  end if;

  select coalesce(sum(line.debit - line.credit), 0), max(entry.entry_date)
    into v_receivable, v_entry_date
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line
      on line.journal_entry_id = entry.id
    join public.accounting_accounts account
      on account.id = line.account_id
    where entry.source_type = 'rental_completion'
      and entry.source_id = new.id
      and account.account_code = '1201';

  if v_receivable <= 0 or v_entry_date is null then
    return new;
  end if;

  insert into public.revenue_records(
    order_id, transaction_date, recognition_date,
    amount_recognized, revenue_type, notes
  ) values (
    new.id, v_entry_date, v_entry_date,
    v_receivable, 'earned_revenue', 'Rental completion revenue'
  )
  on conflict (order_id)
    where revenue_type = 'earned_revenue'
      and notes = 'Rental completion revenue'
    do nothing;

  return new;
end $$;

revoke all on function public.record_rental_completion_revenue()
  from public, anon, authenticated;

create trigger trg_z_record_rental_completion_revenue
after update of order_status on public.rental_orders
for each row execute function public.record_rental_completion_revenue();

create or replace function public.post_maintenance_completion_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status = 'completed' or new.status <> 'completed'
     or new.cost <= 0 then
    return new;
  end if;

  perform public.post_accounting_entry(
    coalesce(new.completion_date, current_date),
    'Biaya maintenance selesai',
    'maintenance_completion',
    new.id,
    jsonb_build_array(
      jsonb_build_object(
        'account_code', '5101', 'debit', new.cost, 'credit', 0
      ),
      jsonb_build_object(
        'account_code', '2201', 'debit', 0, 'credit', new.cost
      )
    )
  );
  return new;
end $$;

revoke all on function public.post_maintenance_completion_entry()
  from public, anon, authenticated;

create trigger trg_post_maintenance_completion_entry
after update of status on public.equipment_maintenances
for each row execute function public.post_maintenance_completion_entry();

commit;
notify pgrst, 'reload schema';
