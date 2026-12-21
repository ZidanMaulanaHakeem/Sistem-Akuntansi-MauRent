-- Journal-backed reporting. Existing operational/revenue rows are not backfilled:
-- only new transactions after this migration enter the accounting ledger.
begin;

alter table public.rental_orders
  add column if not exists accounting_started_at timestamptz;

create table if not exists public.accounting_accounts (
  id uuid primary key default gen_random_uuid(),
  account_code text not null unique,
  name text not null,
  account_type text not null check (account_type in ('asset','liability','equity','income','expense')),
  normal_balance text not null check (normal_balance in ('debit','credit')),
  is_cash boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.accounting_periods (
  id uuid primary key default gen_random_uuid(),
  period_start date not null unique,
  period_end date not null,
  is_open boolean not null default true,
  closed_at timestamptz,
  closed_by uuid references auth.users(id),
  check (period_end >= period_start)
);

create table if not exists public.accounting_journal_entries (
  id uuid primary key default gen_random_uuid(),
  entry_number bigint generated always as identity unique,
  entry_date date not null,
  description text not null,
  source_type text not null,
  source_id uuid not null,
  posted_at timestamptz not null default now(),
  posted_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique(source_type, source_id)
);

create table if not exists public.accounting_journal_lines (
  id uuid primary key default gen_random_uuid(),
  journal_entry_id uuid not null references public.accounting_journal_entries(id) on delete restrict,
  account_id uuid not null references public.accounting_accounts(id) on delete restrict,
  description text,
  debit numeric(14,2) not null default 0 check (debit >= 0),
  credit numeric(14,2) not null default 0 check (credit >= 0),
  check ((debit > 0 and credit = 0) or (credit > 0 and debit = 0))
);

create index if not exists idx_accounting_entries_date
  on public.accounting_journal_entries(entry_date, id);
create index if not exists idx_accounting_lines_account_entry
  on public.accounting_journal_lines(account_id, journal_entry_id);

insert into public.accounting_accounts(account_code,name,account_type,normal_balance,is_cash)
values
  ('1101','Kas dan Bank','asset','debit',true),
  ('1201','Piutang Usaha','asset','debit',false),
  ('2101','Uang Muka Sewa / Pendapatan Diterima di Muka','liability','credit',false),
  ('3101','Saldo Laba','equity','credit',false),
  ('4101','Pendapatan Sewa','income','credit',false),
  ('4201','Pendapatan Denda','income','credit',false),
  ('5101','Beban Maintenance','expense','debit',false)
on conflict(account_code) do nothing;

insert into public.accounting_periods(period_start,period_end)
select month_start::date, (month_start + interval '1 month - 1 day')::date
from generate_series(
  date '2000-01-01',
  date '2040-12-01',
  interval '1 month'
) as months(month_start)
on conflict(period_start) do nothing;

alter table public.accounting_accounts enable row level security;
alter table public.accounting_periods enable row level security;
alter table public.accounting_journal_entries enable row level security;
alter table public.accounting_journal_lines enable row level security;

create policy accounting_accounts_read
  on public.accounting_accounts for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
create policy accounting_periods_read
  on public.accounting_periods for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
create policy accounting_periods_admin_update
  on public.accounting_periods for update to authenticated
  using (public.current_app_role() = 'admin')
  with check (public.current_app_role() = 'admin');
create policy accounting_entries_read
  on public.accounting_journal_entries for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
create policy accounting_lines_read
  on public.accounting_journal_lines for select to authenticated
  using (public.current_app_role() in ('admin','finance'));

revoke all on public.accounting_accounts, public.accounting_periods,
  public.accounting_journal_entries, public.accounting_journal_lines
  from public, anon, authenticated;
grant select on public.accounting_accounts, public.accounting_periods,
  public.accounting_journal_entries, public.accounting_journal_lines
  to authenticated;
grant update (is_open, closed_at, closed_by)
  on public.accounting_periods to authenticated;

create or replace function public.post_accounting_entry(
  p_entry_date date,
  p_description text,
  p_source_type text,
  p_source_id uuid,
  p_lines jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_entry_id uuid;
  v_total_debit numeric(14,2);
  v_total_credit numeric(14,2);
  v_line jsonb;
  v_account_id uuid;
begin
  if p_entry_date is null or nullif(btrim(p_description),'') is null
     or nullif(btrim(p_source_type),'') is null or p_source_id is null
     or coalesce(jsonb_typeof(p_lines),'') <> 'array'
     or jsonb_array_length(p_lines) < 2 then
    raise exception 'Journal date, description, source, and at least two lines are required';
  end if;
  if not exists (
    select 1 from public.accounting_periods p
    where p_entry_date between p.period_start and p.period_end
      and p.is_open
  ) then
    raise exception 'Accounting period is missing or closed for %', p_entry_date;
  end if;

  perform pg_advisory_xact_lock(hashtext(p_source_type || ':' || p_source_id::text));
  select id into v_entry_id from public.accounting_journal_entries
    where source_type = p_source_type and source_id = p_source_id;
  if v_entry_id is not null then return v_entry_id; end if;

  select coalesce(sum((line->>'debit')::numeric),0),
         coalesce(sum((line->>'credit')::numeric),0)
    into v_total_debit, v_total_credit
    from jsonb_array_elements(p_lines) as lines(line);
  if v_total_debit <= 0 or v_total_debit <> v_total_credit then
    raise exception 'Journal entry is not balanced (debit %, credit %)',
      v_total_debit, v_total_credit;
  end if;

  insert into public.accounting_journal_entries(
    entry_date,description,source_type,source_id,posted_by
  ) values (p_entry_date,btrim(p_description),p_source_type,p_source_id,auth.uid())
  returning id into v_entry_id;

  for v_line in select value from jsonb_array_elements(p_lines)
  loop
    select id into v_account_id from public.accounting_accounts
      where account_code = v_line->>'account_code' and is_active;
    if v_account_id is null then
      raise exception 'Account % is missing or inactive', v_line->>'account_code';
    end if;
    insert into public.accounting_journal_lines(
      journal_entry_id,account_id,description,debit,credit
    ) values (
      v_entry_id,v_account_id,nullif(v_line->>'description',''),
      coalesce((v_line->>'debit')::numeric,0),
      coalesce((v_line->>'credit')::numeric,0)
    );
  end loop;
  return v_entry_id;
end $$;

revoke all on function public.post_accounting_entry(date,text,text,uuid,jsonb)
  from public, anon, authenticated;

create or replace function public.mark_rental_accounting_start()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.accounting_started_at is null then
    new.accounting_started_at := now();
  end if;
  return new;
end $$;

create trigger trg_mark_rental_accounting_start
before insert on public.rental_orders
for each row execute function public.mark_rental_accounting_start();

create or replace function public.post_revenue_source_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_started_at timestamptz;
  v_source_type text;
  v_description text;
  v_lines jsonb;
begin
  select accounting_started_at into v_started_at
    from public.rental_orders where id = new.order_id;
  if v_started_at is null or new.amount_recognized <= 0 then return new; end if;

  if new.revenue_type = 'unearned_revenue' then
    v_source_type := 'rental_advance_receipt';
    v_description := 'Uang muka sewa diterima';
    v_lines := jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',new.amount_recognized,'credit',0),
      jsonb_build_object('account_code','2101','debit',0,'credit',new.amount_recognized)
    );
  elsif new.revenue_type = 'overdue_penalty' then
    v_source_type := 'rental_penalty_assessed';
    v_description := 'Denda keterlambatan ditetapkan';
    v_lines := jsonb_build_array(
      jsonb_build_object('account_code','1201','debit',new.amount_recognized,'credit',0),
      jsonb_build_object('account_code','4201','debit',0,'credit',new.amount_recognized)
    );
  else
    return new;
  end if;
  perform public.post_accounting_entry(
    new.transaction_date,v_description,v_source_type,new.id,v_lines
  );
  return new;
end $$;

create trigger trg_post_revenue_source_entry
after insert on public.revenue_records
for each row execute function public.post_revenue_source_entry();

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
begin
  if old.order_status = 'completed' or new.order_status <> 'completed'
     or new.accounting_started_at is null then
    return new;
  end if;
  v_revenue := new.total_amount;
  if v_revenue <= 0 then return new; end if;
  select coalesce(sum(amount_recognized),0) into v_advance
    from public.revenue_records
    where order_id = new.id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date;
  v_advance := least(v_revenue,v_advance);
  v_receivable := v_revenue - v_advance;
  v_lines := jsonb_build_array();
  if v_advance > 0 then
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('account_code','2101','debit',v_advance,'credit',0)
    );
  end if;
  if v_receivable > 0 then
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('account_code','1201','debit',v_receivable,'credit',0)
    );
  end if;
  v_lines := v_lines || jsonb_build_array(
    jsonb_build_object('account_code','4101','debit',0,'credit',v_revenue)
  );
  perform public.post_accounting_entry(
    current_date,'Pendapatan rental selesai','rental_completion',new.id,v_lines
  );
  if v_advance = (
    select coalesce(sum(amount_recognized),0)
    from public.revenue_records
    where order_id = new.id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date
  ) then
    update public.revenue_records
      set revenue_type = 'earned_revenue', recognition_date = current_date
      where order_id = new.id
        and revenue_type = 'unearned_revenue'
        and transaction_date <= current_date;
  end if;
  return new;
end $$;

create trigger trg_post_rental_completion_entry
after update of order_status on public.rental_orders
for each row execute function public.post_rental_completion_entry();

create or replace function public.recognize_unearned_revenue(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order_id uuid;
  v_revenue_id uuid;
  v_order_status text;
  v_order_total numeric(14,2);
  v_unearned_total numeric(14,2);
begin
  if coalesce(v_role, '') not in ('admin', 'finance') then
    raise exception 'Not authorized to recognize revenue';
  end if;
  select order_id into v_order_id
    from public.revenue_records
    where id = p_id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date;
  if v_order_id is null then
    raise exception 'Unearned revenue was not found or has already been recognized';
  end if;
  select order_status, total_amount
    into v_order_status, v_order_total
    from public.rental_orders
    where id = v_order_id
    for update;
  if v_order_status is distinct from 'completed' then
    raise exception 'Rental must be completed before revenue can be recognized';
  end if;
  select id into v_revenue_id
    from public.revenue_records
    where id = p_id and order_id = v_order_id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date
    for update;
  if v_revenue_id is null then
    raise exception 'Unearned revenue was not found or has already been recognized';
  end if;
  if not exists (
    select 1 from public.accounting_journal_entries
    where source_type = 'rental_completion' and source_id = v_order_id
  ) then
    raise exception 'Historical rental revenue requires reconciliation before recognition';
  end if;
  select coalesce(sum(amount_recognized),0)
    into v_unearned_total
    from public.revenue_records
    where order_id = v_order_id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date;
  if v_unearned_total > v_order_total then
    raise exception 'Advance balance exceeds rental revenue; reconcile the difference before recognition';
  end if;
  update public.revenue_records
    set revenue_type = 'earned_revenue', recognition_date = current_date
    where id = p_id and revenue_type = 'unearned_revenue';
  if not found then
    raise exception 'Unearned revenue was not found or has already been recognized';
  end if;
end $$;

revoke all on function public.recognize_unearned_revenue(uuid) from public, anon;
grant execute on function public.recognize_unearned_revenue(uuid) to authenticated;

commit;
notify pgrst, 'reload schema';
