-- Keep rental service dates, actual cash dates, and accounting posting dates
-- distinct. Closed-period completion recognition is queued for an audited
-- adjustment in an open period; existing journal history is not rewritten.
-- revenue_records.recognition_date remains the rental service end date; a
-- correction journal's entry_date is stored separately as its accounting date.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.rental_order_items') is null
     or to_regclass('public.inventory_items') is null
     or to_regclass('public.rental_order_number_seq') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_payments') is null
     or to_regclass('public.accounting_periods') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regclass('public.rental_order_refunds') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null
     or to_regprocedure('public.current_app_role()') is null then
    raise exception 'Rental period policy prerequisites are missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'rental_payments'
      and column_name = 'is_test'
  ) then
    raise exception 'Rental payment integrity migration with is_test is required';
  end if;
  if exists (
    select 1
    from (values
      ('rental_orders','id'),('rental_orders','order_number'),
      ('rental_orders','customer_name'),('rental_orders','event_name'),
      ('rental_orders','start_date'),('rental_orders','end_date'),
      ('rental_orders','total_days'),('rental_orders','total_amount'),
      ('rental_orders','deposit_amount'),('rental_orders','payment_status'),
      ('rental_orders','order_status'),('rental_orders','idempotency_key'),
      ('rental_orders','accounting_started_at'),('rental_orders','created_at'),
      ('rental_order_items','order_id'),('rental_order_items','item_id'),
      ('rental_order_items','qty'),('rental_order_items','price_per_day'),
      ('rental_order_items','subtotal'),
      ('inventory_items','id'),('inventory_items','name'),
      ('inventory_items','status'),('inventory_items','rented_stock'),
      ('inventory_items','total_stock'),('inventory_items','maintenance_stock'),
      ('inventory_items','rental_rate_per_day'),
      ('revenue_records','id'),('revenue_records','order_id'),
      ('revenue_records','transaction_date'),('revenue_records','recognition_date'),
      ('revenue_records','amount_recognized'),('revenue_records','revenue_type'),
      ('revenue_records','created_at'),
      ('revenue_records','notes'),
      ('rental_payments','id'),('rental_payments','order_id'),
      ('rental_payments','paid_at'),('rental_payments','amount'),
      ('rental_payments','payment_method'),('rental_payments','reference'),
      ('rental_payments','notes'),('rental_payments','idempotency_key'),
      ('rental_payments','recorded_by'),('rental_payments','created_at'),
      ('rental_order_refunds','id'),('rental_order_refunds','order_id'),
      ('rental_order_refunds','amount'),('rental_order_refunds','refunded_at'),
      ('accounting_periods','period_start'),('accounting_periods','period_end'),
      ('accounting_periods','is_open'),('accounting_periods','closed_at'),
      ('accounting_periods','closed_by'),
      ('accounting_journal_entries','id'),('accounting_journal_entries','entry_date'),
      ('accounting_journal_entries','description'),('accounting_journal_entries','source_type'),
      ('accounting_journal_entries','source_id'),('accounting_journal_entries','posted_by'),
      ('accounting_journal_lines','journal_entry_id'),('accounting_journal_lines','account_id'),
      ('accounting_journal_lines','description'),('accounting_journal_lines','debit'),
      ('accounting_journal_lines','credit'),
      ('accounting_accounts','id'),('accounting_accounts','account_code'),
      ('accounting_accounts','is_active')
    ) as required(table_name,column_name)
    where not exists (
      select 1 from information_schema.columns actual
      where actual.table_schema = 'public'
        and actual.table_name = required.table_name
        and actual.column_name = required.column_name
    )
  ) then
    raise exception 'Rental period policy required columns are missing';
  end if;
end $$;

alter table public.accounting_periods
  add column if not exists is_published boolean not null default false,
  add column if not exists published_at timestamptz,
  add column if not exists published_by uuid references auth.users(id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.accounting_periods'::regclass
      and conname = 'accounting_periods_publication_state_check'
  ) then
    alter table public.accounting_periods
      add constraint accounting_periods_publication_state_check
      check (
        (not is_published and published_at is null and published_by is null)
        or (is_published and not is_open and published_at is not null)
      );
  end if;
end $$;

create table if not exists public.accounting_period_audit_log (
  id uuid primary key default gen_random_uuid(),
  period_start date not null,
  period_end date not null,
  action text not null check (action in ('closed','reopened','published')),
  old_is_open boolean not null,
  new_is_open boolean not null,
  old_is_published boolean not null,
  new_is_published boolean not null,
  reason text not null,
  actor_id uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists idx_accounting_period_audit_period
  on public.accounting_period_audit_log(period_start,created_at,id);
alter table public.accounting_period_audit_log enable row level security;
drop policy if exists accounting_period_audit_financial_read
  on public.accounting_period_audit_log;
create policy accounting_period_audit_financial_read
  on public.accounting_period_audit_log for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
revoke all on public.accounting_period_audit_log from public,anon,authenticated;
grant select on public.accounting_period_audit_log to authenticated;

drop policy if exists accounting_periods_admin_update on public.accounting_periods;
revoke update on public.accounting_periods from public,anon,authenticated;
grant select on public.accounting_periods to authenticated;

create or replace function public.set_accounting_period_open(
  p_period_start date,
  p_is_open boolean,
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
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may change accounting period status';
  end if;
  if p_period_start is null or p_is_open is null
     or nullif(btrim(p_reason),'') is null or length(btrim(p_reason)) > 500 then
    raise exception 'Period start, status, and a reason (max 500 characters) are required';
  end if;
  select * into v_period from public.accounting_periods
    where period_start = p_period_start for update;
  if not found then raise exception 'Accounting period was not found'; end if;
  if v_period.is_published and p_is_open then
    raise exception 'A published accounting period cannot be reopened';
  end if;
  if v_period.is_open = p_is_open then
    raise exception 'Accounting period already has the requested status';
  end if;
  update public.accounting_periods
    set is_open = p_is_open,
        closed_at = case when p_is_open then null else now() end,
        closed_by = case when p_is_open then null else auth.uid() end
    where period_start = p_period_start;
  insert into public.accounting_period_audit_log(
    period_start,period_end,action,old_is_open,new_is_open,
    old_is_published,new_is_published,reason,actor_id
  ) values (
    v_period.period_start,v_period.period_end,
    case when p_is_open then 'reopened' else 'closed' end,
    v_period.is_open,p_is_open,v_period.is_published,v_period.is_published,
    btrim(p_reason),auth.uid()
  );
end $$;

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
begin
  if coalesce(v_role,'') <> 'admin' then
    raise exception 'Only Admin may publish an accounting period';
  end if;
  if p_period_start is null or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason)) > 500 then
    raise exception 'Period start and a reason (max 500 characters) are required';
  end if;
  select * into v_period from public.accounting_periods
    where period_start = p_period_start for update;
  if not found then raise exception 'Accounting period was not found'; end if;
  if v_period.is_published then
    raise exception 'Accounting period has already been published';
  end if;
  if to_regclass('public.rental_recognition_adjustment_queue') is not null
     and exists (
       select 1 from public.rental_recognition_adjustment_queue
       where service_end_date between v_period.period_start and v_period.period_end
         and status = 'pending'
     ) then
    raise exception 'Pending rental recognition adjustments must be resolved before period publication';
  end if;
  if exists (
    select entry.id
    from public.accounting_journal_entries entry
    left join public.accounting_journal_lines line
      on line.journal_entry_id = entry.id
    where entry.entry_date between v_period.period_start and v_period.period_end
    group by entry.id
    having count(line.journal_entry_id) < 2
       or coalesce(sum(line.debit),0) <> coalesce(sum(line.credit),0)
  ) then
    raise exception 'Unbalanced or incomplete journal entries must be reconciled before period publication';
  end if;
  update public.accounting_periods
    set is_open = false, closed_at = coalesce(closed_at,now()),
        closed_by = coalesce(closed_by,auth.uid()),
        is_published = true,published_at = now(),published_by = auth.uid()
    where period_start = p_period_start;
  insert into public.accounting_period_audit_log(
    period_start,period_end,action,old_is_open,new_is_open,
    old_is_published,new_is_published,reason,actor_id
  ) values (
    v_period.period_start,v_period.period_end,'published',
    v_period.is_open,false,v_period.is_published,true,btrim(p_reason),auth.uid()
  );
end $$;

revoke all on function public.set_accounting_period_open(date,boolean,text)
  from public,anon;
revoke all on function public.publish_accounting_period(date,text)
  from public,anon;
grant execute on function public.set_accounting_period_open(date,boolean,text)
  to authenticated;
grant execute on function public.publish_accounting_period(date,text)
  to authenticated;

create table if not exists public.rental_recognition_adjustment_queue (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique,
  order_number text not null,
  service_end_date date not null,
  total_amount numeric(14,2) not null check (total_amount >= 0),
  status text not null default 'pending'
    check (status in ('pending','posted')),
  adjustment_date date,
  adjustment_reason text,
  journal_entry_id uuid references public.accounting_journal_entries(id) on delete restrict,
  created_at timestamptz not null default now(),
  posted_at timestamptz,
  posted_by uuid references auth.users(id),
  check (
    (status = 'pending' and adjustment_date is null and journal_entry_id is null)
    or
    (status = 'posted' and adjustment_date is not null
      and adjustment_reason is not null and journal_entry_id is not null
      and posted_at is not null)
  )
);

alter table public.rental_recognition_adjustment_queue enable row level security;
drop policy if exists rental_recognition_adjustment_financial_read
  on public.rental_recognition_adjustment_queue;
create policy rental_recognition_adjustment_financial_read
  on public.rental_recognition_adjustment_queue
  for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
grant select on public.rental_recognition_adjustment_queue to authenticated;

create table if not exists public.rental_accounting_date_adjustments (
  id uuid primary key default gen_random_uuid(),
  source_type text not null,
  source_id uuid not null,
  transaction_date date not null,
  accounting_date date not null,
  reason text not null,
  actor_id uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique (source_type, source_id)
);
alter table public.rental_accounting_date_adjustments enable row level security;
drop policy if exists rental_accounting_date_adjustments_financial_read
  on public.rental_accounting_date_adjustments;
create policy rental_accounting_date_adjustments_financial_read
  on public.rental_accounting_date_adjustments
  for select to authenticated
  using (public.current_app_role() in ('admin','finance'));
grant select on public.rental_accounting_date_adjustments to authenticated;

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
  v_entry_date date := p_entry_date;
  v_total_debit numeric(14,2);
  v_total_credit numeric(14,2);
  v_line jsonb;
  v_account_id uuid;
  v_transaction_date date;
begin
  if p_entry_date is null or nullif(btrim(p_description),'') is null
     or nullif(btrim(p_source_type),'') is null or p_source_id is null
     or coalesce(jsonb_typeof(p_lines),'') <> 'array'
     or jsonb_array_length(p_lines) < 2 then
    raise exception 'Journal date, description, source, and at least two lines are required';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_source_type || ':' || p_source_id::text));
  select id into v_entry_id from public.accounting_journal_entries
    where source_type = p_source_type and source_id = p_source_id;
  if v_entry_id is not null then return v_entry_id; end if;

  if not exists (
    select 1 from public.accounting_periods
    where v_entry_date between period_start and period_end and is_open and not is_published
  ) then
    if p_source_type <> 'rental_advance_refund' then
      raise exception 'Accounting period is missing or closed for %',p_entry_date;
    end if;
    select refunded_at into v_transaction_date
      from public.rental_order_refunds where id = p_source_id;
    if v_transaction_date is null then
      raise exception 'Refund source date could not be verified';
    end if;
    v_entry_date := current_date;
    if not exists (
      select 1 from public.accounting_periods
      where v_entry_date between period_start and period_end and is_open and not is_published
    ) then
      raise exception 'Refund period is closed and no current open adjustment period exists';
    end if;
    insert into public.rental_accounting_date_adjustments(
      source_type,source_id,transaction_date,accounting_date,reason,actor_id
    ) values (
      p_source_type,p_source_id,v_transaction_date,v_entry_date,
      'Refund dicatat setelah periode tanggal refund ditutup',auth.uid()
    ) on conflict (source_type,source_id) do nothing;
  end if;

  select coalesce(sum((line->>'debit')::numeric),0),
         coalesce(sum((line->>'credit')::numeric),0)
    into v_total_debit,v_total_credit
    from jsonb_array_elements(p_lines) as lines(line);
  if v_total_debit <= 0 or v_total_debit <> v_total_credit then
    raise exception 'Journal entry is not balanced (debit %, credit %)',
      v_total_debit,v_total_credit;
  end if;
  insert into public.accounting_journal_entries(
    entry_date,description,source_type,source_id,posted_by
  ) values (v_entry_date,btrim(p_description),p_source_type,p_source_id,auth.uid())
  returning id into v_entry_id;
  for v_line in select value from jsonb_array_elements(p_lines)
  loop
    select id into v_account_id from public.accounting_accounts
      where account_code = v_line->>'account_code' and is_active;
    if v_account_id is null then
      raise exception 'Account % is missing or inactive',v_line->>'account_code';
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
  v_accounting_date date := new.transaction_date;
begin
  select accounting_started_at into v_started_at
    from public.rental_orders where id = new.order_id;
  if v_started_at is null then return new; end if;
  if new.amount_recognized <= 0 then return new; end if;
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

  if not exists (
    select 1 from public.accounting_periods
    where v_accounting_date between period_start and period_end and is_open and not is_published
  ) then
    v_accounting_date := current_date;
    if not exists (
      select 1 from public.accounting_periods
      where v_accounting_date between period_start and period_end and is_open and not is_published
    ) then
      raise exception 'Transaction date period is closed and no current open adjustment period exists';
    end if;
    insert into public.rental_accounting_date_adjustments(
      source_type,source_id,transaction_date,accounting_date,reason,actor_id
    ) values (
      v_source_type,new.id,new.transaction_date,v_accounting_date,
      'Transaksi dicatat setelah periode tanggal transaksi ditutup',
      auth.uid()
    );
  end if;

  perform public.post_accounting_entry(
    v_accounting_date,v_description,v_source_type,new.id,v_lines
  );
  return new;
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
  v_deposit_date date;
  v_days integer;
  v_deposit_input numeric;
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
  v_deposit_input := coalesce((p_order->>'deposit_amount')::numeric, 0);
  v_deposit := v_deposit_input;
  if v_start is null or v_end is null or v_end < v_start then
    raise exception 'Valid rental start and end dates are required';
  end if;
  if v_deposit < 0 then raise exception 'Deposit cannot be negative'; end if;
  if v_deposit_input is distinct from v_deposit then
    raise exception 'Deposit amount must have at most two decimal places';
  end if;
  if v_deposit > 0 then
    v_deposit_date := nullif(p_order->>'deposit_received_at','')::date;
    if v_deposit_date is null or v_deposit_date > current_date
       or v_deposit_date > v_end then
      raise exception 'Actual deposit date must not be in the future or after the rental service end date';
    end if;
  end if;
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
  if v_deposit > v_total then
    raise exception 'Deposit cannot exceed the rental total';
  end if;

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
      v_order_id, v_deposit_date, v_deposit, 'unearned_revenue', 'DP / booking deposit'
    );
  end if;
  return v_order_id;
end $$;

create or replace function public.record_rental_payment(
  p_order_id uuid,
  p_paid_at date,
  p_amount numeric,
  p_payment_method text,
  p_reference text,
  p_notes text,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_existing public.rental_payments%rowtype;
  v_payment_id uuid;
  v_receivable numeric(14,2);
  v_paid numeric(14,2);
  v_amount numeric(14,2);
  v_completion_count integer;
  v_method text;
  v_accounting_date date := p_paid_at;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may record rental payments';
  end if;
  if p_order_id is null or p_paid_at is null or p_amount is null
     or p_payment_method is null or p_idempotency_key is null then
    raise exception 'Rental, date, amount, method, and idempotency key are required';
  end if;
  v_amount := p_amount;
  v_method := lower(btrim(p_payment_method));
  if p_amount <> v_amount or v_amount <= 0 then
    raise exception 'Payment amount must be positive with at most two decimal places';
  end if;
  if v_method not in ('cash','bank_transfer','qris','other') then
    raise exception 'Unsupported rental payment method';
  end if;
  if char_length(coalesce(p_reference,'')) > 120
     or char_length(coalesce(p_notes,'')) > 500 then
    raise exception 'Payment reference or notes exceed the allowed length';
  end if;

  select * into v_order from public.rental_orders
    where id = p_order_id for update;
  if not found then raise exception 'Rental order was not found'; end if;
  select * into v_existing from public.rental_payments
    where idempotency_key = p_idempotency_key;
  if found then
    if v_existing.order_id is distinct from p_order_id
       or v_existing.paid_at is distinct from p_paid_at
       or v_existing.amount is distinct from v_amount
       or v_existing.payment_method is distinct from v_method
       or v_existing.reference is distinct from nullif(btrim(p_reference),'')
       or v_existing.notes is distinct from nullif(btrim(p_notes),'') then
      raise exception 'Idempotency key was already used for a different payment';
    end if;
    return v_existing.id;
  end if;
  if v_order.order_status <> 'completed' then
    raise exception 'Settlement payments can only be recorded for completed rentals';
  end if;
  if p_paid_at > current_date then
    raise exception 'Payment date cannot be in the future';
  end if;
  select count(*) into v_completion_count
    from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id = p_order_id;
  if v_completion_count <> 1 then
    raise exception 'Rental must have exactly one completion journal before settlement';
  end if;
  select coalesce(sum(line.debit-line.credit),0)
    into v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line on line.journal_entry_id = entry.id
    join public.accounting_accounts account on account.id = line.account_id
    where entry.source_type in ('rental_completion','rental_completion_adjustment')
      and entry.source_id = p_order_id
      and account.account_code = '1201';
  select coalesce(sum(amount),0) into v_paid
    from public.rental_payments
    where order_id = p_order_id and not is_test;
  if v_amount > v_receivable-v_paid then
    raise exception 'Payment exceeds the remaining rental receivable of %', greatest(v_receivable-v_paid,0);
  end if;

  if not exists (
    select 1 from public.accounting_periods
    where v_accounting_date between period_start and period_end and is_open and not is_published
  ) then
    v_accounting_date := current_date;
    if not exists (
      select 1 from public.accounting_periods
      where v_accounting_date between period_start and period_end and is_open and not is_published
    ) then
      raise exception 'Payment date period is closed and no current open adjustment period exists';
    end if;
  end if;

  insert into public.rental_payments(
    order_id,paid_at,amount,payment_method,reference,notes,idempotency_key,recorded_by
  ) values (
    p_order_id,p_paid_at,v_amount,v_method,nullif(btrim(p_reference),''),
    nullif(btrim(p_notes),''),p_idempotency_key,auth.uid()
  ) returning id into v_payment_id;

  if v_accounting_date <> p_paid_at then
    insert into public.rental_accounting_date_adjustments(
      source_type,source_id,transaction_date,accounting_date,reason,actor_id
    ) values (
      'rental_payment',v_payment_id,p_paid_at,v_accounting_date,
      'Pembayaran dicatat setelah periode tanggal penerimaan ditutup',
      auth.uid()
    );
  end if;
  perform public.post_accounting_entry(
    v_accounting_date,'Pembayaran piutang rental','rental_payment',v_payment_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',v_amount,'credit',0),
      jsonb_build_object('account_code','1201','debit',0,'credit',v_amount)
    )
  );
  update public.rental_orders
    set payment_status = case
      when v_paid + v_amount >= v_receivable then 'fully_paid'
      when deposit_amount > 0 or v_paid + v_amount > 0 then 'partially_paid'
      else 'unpaid'
    end
    where id = p_order_id;
  return v_payment_id;
end $$;

revoke all on function public.record_rental_payment(uuid,date,numeric,text,text,text,uuid)
  from public, anon;
grant execute on function public.record_rental_payment(uuid,date,numeric,text,text,text,uuid)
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
begin
  if old.order_status = 'completed' or new.order_status <> 'completed'
     or new.accounting_started_at is null then
    return new;
  end if;
  if new.end_date > current_date then
    raise exception 'Rental cannot be completed before its service end date';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id = new.id
  ) then
    raise exception 'Rental already has a completion journal; reconcile before changing status';
  end if;

  if not exists (
    select 1 from public.accounting_periods
    where new.end_date between period_start and period_end and is_open and not is_published
  ) then
    insert into public.rental_recognition_adjustment_queue(
      order_id, order_number, service_end_date, total_amount
    ) values (new.id, new.order_number, new.end_date, new.total_amount)
    on conflict (order_id) do nothing;
    return new;
  end if;

  v_revenue := new.total_amount;
  if v_revenue <= 0 then return new; end if;
  select coalesce(sum(amount_recognized),0) into v_advance
    from public.revenue_records
    where order_id = new.id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date;
  if v_advance <> new.deposit_amount or v_advance > v_revenue then
    raise exception 'Customer advance records do not reconcile with the rental deposit';
  end if;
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
    new.end_date,'Pendapatan rental selesai','rental_completion',new.id,v_lines
  );
  if v_advance = (
    select coalesce(sum(amount_recognized),0)
    from public.revenue_records
    where order_id = new.id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date
  ) then
    update public.revenue_records
      set revenue_type = 'earned_revenue', recognition_date = new.end_date
      where order_id = new.id
        and revenue_type = 'unearned_revenue'
        and transaction_date <= current_date;
  end if;
  return new;
end $$;

drop trigger if exists trg_post_rental_completion_entry
  on public.rental_orders;
create trigger trg_post_rental_completion_entry
after update of order_status on public.rental_orders
for each row execute function public.post_rental_completion_entry();

create or replace function public.sync_completed_rental_payment_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_receivable numeric(14,2);
begin
  if old.order_status = 'completed' or new.order_status <> 'completed'
     or not exists (
       select 1 from public.accounting_journal_entries
       where source_type = 'rental_completion' and source_id = new.id
     ) then
    return new;
  end if;
  select coalesce(sum(line.debit - line.credit),0)
    into v_receivable
    from public.accounting_journal_entries entry
    join public.accounting_journal_lines line on line.journal_entry_id = entry.id
    join public.accounting_accounts account on account.id = line.account_id
    where entry.source_type = 'rental_completion'
      and entry.source_id = new.id
      and account.account_code = '1201';
  update public.rental_orders
    set payment_status = case
      when v_receivable <= 0 then 'fully_paid'
      when new.deposit_amount > 0 then 'partially_paid'
      else 'unpaid'
    end
    where id = new.id;
  return new;
end $$;
drop trigger if exists trg_sync_completed_rental_payment_status
  on public.rental_orders;
create trigger trg_sync_completed_rental_payment_status
after update of order_status on public.rental_orders
for each row execute function public.sync_completed_rental_payment_status();

create or replace function public.post_rental_completion_period_adjustment(
  p_order_id uuid,
  p_adjustment_date date,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order public.rental_orders%rowtype;
  v_queue public.rental_recognition_adjustment_queue%rowtype;
  v_advance numeric(14,2);
  v_receivable numeric(14,2);
  v_lines jsonb := '[]'::jsonb;
  v_entry_id uuid;
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Only Admin or Finance may post a rental period adjustment';
  end if;
  if p_adjustment_date is null
     or p_adjustment_date > current_date
     or nullif(btrim(p_reason),'') is null
     or length(btrim(p_reason)) > 500 then
    raise exception 'A non-future open-period adjustment date and reason (max 500 characters) are required';
  end if;
  select * into v_queue
    from public.rental_recognition_adjustment_queue
    where order_id = p_order_id and status = 'pending'
    for update;
  if not found then raise exception 'Pending rental recognition adjustment was not found'; end if;
  if p_adjustment_date <= v_queue.service_end_date then
    raise exception 'Closed-period correction must be posted after the rental service end date';
  end if;
  select * into v_order from public.rental_orders where id = p_order_id for update;
  if not found or v_order.order_status <> 'completed' then
    raise exception 'Rental must be completed before period adjustment';
  end if;
  if v_queue.order_number is distinct from v_order.order_number
     or v_queue.service_end_date is distinct from v_order.end_date
     or v_queue.total_amount is distinct from v_order.total_amount then
    raise exception 'Pending period adjustment snapshot no longer matches the rental order';
  end if;
  if exists (
    select 1 from public.rental_payments
    where order_id = p_order_id and not is_test
  ) or exists (
    select 1 from public.rental_order_refunds
    where order_id = p_order_id
  ) then
    raise exception 'Payments or refunds must be reconciled before posting rental completion adjustment';
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id = p_order_id
  ) then
    raise exception 'Rental completion already has a journal; reconcile it separately';
  end if;
  if not exists (
    select 1 from public.accounting_periods
    where p_adjustment_date between period_start and period_end and is_open and not is_published
  ) then
    raise exception 'Adjustment date must belong to an open accounting period';
  end if;
  select coalesce(sum(amount_recognized),0) into v_advance
    from public.revenue_records
    where order_id = p_order_id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date;
  if v_advance <> v_order.deposit_amount or v_advance > v_order.total_amount then
    raise exception 'Customer advance records do not reconcile with the rental deposit';
  end if;
  v_receivable := v_order.total_amount - v_advance;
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
  if v_order.total_amount <= 0 then raise exception 'Rental revenue must be positive'; end if;
  v_lines := v_lines || jsonb_build_array(
    jsonb_build_object('account_code','4101','debit',0,'credit',v_order.total_amount)
  );
  v_entry_id := public.post_accounting_entry(
    p_adjustment_date,
    'Koreksi periode pendapatan rental ' || v_order.order_number,
    'rental_completion_adjustment',
    p_order_id,
    v_lines
  );
  if v_advance = (
    select coalesce(sum(amount_recognized),0)
    from public.revenue_records
    where order_id = p_order_id
      and revenue_type = 'unearned_revenue'
      and transaction_date <= current_date
  ) then
    update public.revenue_records
      set revenue_type = 'earned_revenue', recognition_date = v_queue.service_end_date
      where order_id = p_order_id
        and revenue_type = 'unearned_revenue'
        and transaction_date <= current_date;
  end if;
  if v_receivable > 0 then
    insert into public.revenue_records(
      order_id, transaction_date, recognition_date, amount_recognized,
      revenue_type, notes
    ) values (
      p_order_id, v_queue.service_end_date, v_queue.service_end_date, v_receivable,
      'earned_revenue', 'Rental completion revenue'
    )
    on conflict (order_id)
      where revenue_type = 'earned_revenue'
        and notes = 'Rental completion revenue'
      do nothing;
  end if;
  update public.rental_recognition_adjustment_queue
    set status = 'posted',
        adjustment_date = p_adjustment_date,
        adjustment_reason = btrim(p_reason),
        journal_entry_id = v_entry_id,
        posted_at = now(),
        posted_by = auth.uid()
    where id = v_queue.id;
  update public.rental_orders
    set payment_status = case
      when v_receivable <= 0 then 'fully_paid'
      when v_advance > 0 then 'partially_paid'
      else 'unpaid'
    end
    where id = p_order_id;
  return v_entry_id;
end $$;

revoke all on function public.post_rental_completion_period_adjustment(uuid,date,text)
  from public, anon;
grant execute on function public.post_rental_completion_period_adjustment(uuid,date,text)
  to authenticated;

create or replace function public.recognize_unearned_revenue(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.current_app_role();
  v_order_id uuid;
  v_recognition_date date;
  v_order_status text;
  v_order_total numeric(14,2);
  v_unearned_total numeric(14,2);
begin
  if coalesce(v_role,'') not in ('admin','finance') then
    raise exception 'Not authorized to recognize revenue';
  end if;
  select revenue.order_id, rental.end_date
    into v_order_id, v_recognition_date
    from public.revenue_records revenue
    join public.rental_orders rental on rental.id = revenue.order_id
    where revenue.id = p_id
      and revenue.revenue_type = 'unearned_revenue';
  if v_order_id is null or v_recognition_date is null then
    raise exception 'Unearned revenue or its recognition journal was not found';
  end if;
  select order_status,total_amount into v_order_status,v_order_total
    from public.rental_orders where id = v_order_id for update;
  if v_order_status is distinct from 'completed' then
    raise exception 'Rental must be completed before revenue can be recognized';
  end if;
  if not exists (
    select 1 from public.accounting_journal_entries
    where source_type in ('rental_completion','rental_completion_adjustment')
      and source_id = v_order_id
  ) then
    raise exception 'Historical rental revenue requires reconciliation before recognition';
  end if;
  select coalesce(sum(amount_recognized),0) into v_unearned_total
    from public.revenue_records
    where order_id = v_order_id and revenue_type = 'unearned_revenue';
  if v_unearned_total > v_order_total then
    raise exception 'Advance balance exceeds rental revenue; reconcile before recognition';
  end if;
  update public.revenue_records
    set revenue_type = 'earned_revenue', recognition_date = v_recognition_date
    where id = p_id and revenue_type = 'unearned_revenue';
  if not found then raise exception 'Unearned revenue was not found or already recognized'; end if;
end $$;

revoke all on function public.recognize_unearned_revenue(uuid) from public, anon;
grant execute on function public.recognize_unearned_revenue(uuid) to authenticated;

create or replace function public.prevent_delete_revenue_with_date_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.rental_accounting_date_adjustments
    where source_id = old.id
  ) then
    raise exception 'Revenue record has an accounting-date audit and cannot be deleted';
  end if;
  return old;
end $$;

revoke all on function public.prevent_delete_revenue_with_date_audit()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_delete_revenue_with_date_audit
  on public.revenue_records;
create trigger trg_prevent_delete_revenue_with_date_audit
before delete on public.revenue_records
for each row execute function public.prevent_delete_revenue_with_date_audit();

create or replace function public.prevent_delete_rental_order_with_period_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.rental_recognition_adjustment_queue
    where order_id = old.id
  ) then
    raise exception 'Rental order has a period-adjustment audit and cannot be hard deleted';
  end if;
  return old;
end $$;

revoke all on function public.prevent_delete_rental_order_with_period_audit()
  from public, anon, authenticated;
drop trigger if exists trg_prevent_delete_rental_order_with_period_audit
  on public.rental_orders;
create trigger trg_prevent_delete_rental_order_with_period_audit
before delete on public.rental_orders
for each row execute function public.prevent_delete_rental_order_with_period_audit();

commit;
notify pgrst, 'reload schema';
