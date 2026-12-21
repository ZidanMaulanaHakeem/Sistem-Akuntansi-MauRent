-- Harden the shared journal-posting primitive. It must never move a journal
-- to another date; callers must explicitly choose an eligible posting period.
begin;

do $$
begin
  if to_regclass('public.accounting_periods') is null
     or to_regclass('public.accounting_accounts') is null
     or to_regclass('public.accounting_journal_entries') is null
     or to_regclass('public.accounting_journal_lines') is null
     or to_regprocedure('public.post_accounting_entry(date,text,text,uuid,jsonb)') is null then
    raise exception 'Accounting journal-posting prerequisites are missing';
  end if;

  if not exists (
    select 1
    from information_schema.columns
    where table_schema='public' and table_name='accounting_periods'
      and column_name='is_open'
  ) or not exists (
    select 1
    from information_schema.columns
    where table_schema='public' and table_name='accounting_periods'
      and column_name='is_published'
  ) or not exists (
    select 1
    from information_schema.columns
    where table_schema='public' and table_name='accounting_accounts'
      and column_name='account_code'
  ) or not exists (
    select 1
    from information_schema.columns
    where table_schema='public' and table_name='accounting_accounts'
      and column_name='is_active'
  ) then
    raise exception 'Accounting period or account validation columns are missing';
  end if;
end $$;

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
  v_period public.accounting_periods%rowtype;
  v_line jsonb;
  v_account_id uuid;
  v_source_type text := btrim(p_source_type);
  v_debit numeric;
  v_credit numeric;
  v_total_debit numeric := 0;
  v_total_credit numeric := 0;
  -- numeric(14,2) journal-line columns allow at most 12 integer digits.
  v_max_line_amount constant numeric := 999999999999.99;
begin
  if p_entry_date is null
     or nullif(btrim(p_description),'') is null
     or nullif(v_source_type,'') is null
     or p_source_id is null then
    raise exception 'Journal date, description, and source are required';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) is distinct from 'array' then
    raise exception 'Journal lines must be a JSON array';
  end if;
  if jsonb_array_length(p_lines)<2 then
    raise exception 'Journal entry requires at least two lines';
  end if;

  perform pg_advisory_xact_lock(
    hashtext(v_source_type || ':' || p_source_id::text)
  );
  select id into v_entry_id
    from public.accounting_journal_entries
    where source_type=v_source_type and source_id=p_source_id;
  if v_entry_id is not null then
    return v_entry_id;
  end if;

  select * into v_period
    from public.accounting_periods
    where p_entry_date between period_start and period_end
    for update;
  if not found then
    raise exception 'No accounting period covers journal date %',p_entry_date;
  end if;
  if not v_period.is_open or v_period.is_published then
    raise exception 'Accounting period for journal date % is closed or published',
      p_entry_date;
  end if;

  for v_line in
    select value from jsonb_array_elements(p_lines)
  loop
    if jsonb_typeof(v_line) is distinct from 'object' then
      raise exception 'Each journal line must be a JSON object';
    end if;
    if jsonb_typeof(v_line->'account_code') is distinct from 'string'
       or nullif(btrim(v_line->>'account_code'),'') is null then
      raise exception 'Each journal line requires a valid account_code';
    end if;
    if jsonb_typeof(v_line->'debit') is distinct from 'number'
       or jsonb_typeof(v_line->'credit') is distinct from 'number' then
      raise exception 'Each journal line requires numeric debit and credit values';
    end if;
    if v_line ? 'description'
       and jsonb_typeof(v_line->'description') not in ('string','null') then
      raise exception 'Journal line description must be a string or null';
    end if;

    v_debit := (v_line->>'debit')::numeric;
    v_credit := (v_line->>'credit')::numeric;
    if v_debit<0 or v_credit<0 then
      raise exception 'Journal line debit and credit cannot be negative';
    end if;
    if v_debit>0 and v_credit>0 then
      raise exception 'A journal line cannot contain both debit and credit';
    end if;
    if v_debit=0 and v_credit=0 then
      raise exception 'Each journal line requires a positive debit or credit';
    end if;
    if v_debit<>trunc(v_debit,2) or v_credit<>trunc(v_credit,2) then
      raise exception 'Journal line amounts cannot exceed two decimal places';
    end if;
    if v_debit>v_max_line_amount or v_credit>v_max_line_amount then
      raise exception 'Journal line amount exceeds numeric(14,2) capacity';
    end if;

    select id into v_account_id
      from public.accounting_accounts
      where account_code=v_line->>'account_code'
        and is_active
      for share;
    if v_account_id is null then
      raise exception 'Account % is missing or inactive',v_line->>'account_code';
    end if;

    v_total_debit:=v_total_debit+v_debit;
    v_total_credit:=v_total_credit+v_credit;
  end loop;

  if v_total_debit<=0 or v_total_credit<=0
     or v_total_debit<>v_total_credit then
    raise exception 'Journal entry is not balanced (debit %, credit %)',
      v_total_debit,v_total_credit;
  end if;
  insert into public.accounting_journal_entries(
    entry_date,description,source_type,source_id,posted_by
  ) values (
    p_entry_date,btrim(p_description),v_source_type,p_source_id,auth.uid()
  )
  returning id into v_entry_id;

  for v_line in
    select value from jsonb_array_elements(p_lines)
  loop
    select id into v_account_id
      from public.accounting_accounts
      where account_code=v_line->>'account_code' and is_active;
    insert into public.accounting_journal_lines(
      journal_entry_id,account_id,description,debit,credit
    ) values (
      v_entry_id,v_account_id,nullif(v_line->>'description',''),
      (v_line->>'debit')::numeric,(v_line->>'credit')::numeric
    );
  end loop;

  return v_entry_id;
end
$$;

revoke all on function public.post_accounting_entry(date,text,text,uuid,jsonb)
  from public,anon,authenticated;
do $$
declare
  v_role record;
begin
  for v_role in
    select distinct grantee_role.rolname
    from pg_proc proc
    cross join lateral aclexplode(
      coalesce(proc.proacl,acldefault('f',proc.proowner))
    ) acl_entry
    join pg_roles grantee_role on grantee_role.oid=acl_entry.grantee
    where proc.oid=
        'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
      and acl_entry.privilege_type='EXECUTE'
      and acl_entry.grantee<>proc.proowner
  loop
    execute format(
      'revoke all on function public.post_accounting_entry(date,text,text,uuid,jsonb) from %I',
      v_role.rolname
    );
  end loop;

  for v_role in
    select distinct caller.proowner,caller_owner.rolname
    from pg_proc caller
    join pg_namespace caller_schema on caller_schema.oid=caller.pronamespace
    left join pg_roles caller_owner on caller_owner.oid=caller.proowner
    where caller_schema.nspname='public'
      and caller.prosecdef
      and caller.oid<>
        'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
      and caller.prosrc ilike '%public.post_accounting_entry(%'
      and (
        caller.proowner=0
        or coalesce(caller_owner.rolname,'') in (
          'anon','authenticated','service_role','authenticator'
        )
      )
  loop
    raise exception
      'Refusing to grant journal-posting EXECUTE: SECURITY DEFINER caller owner "%" is client-facing or PUBLIC',
      coalesce(v_role.rolname,'PUBLIC');
  end loop;

  for v_role in
    select distinct caller_owner.rolname
    from pg_proc caller
    join pg_namespace caller_schema on caller_schema.oid=caller.pronamespace
    join pg_roles caller_owner on caller_owner.oid=caller.proowner
    where caller_schema.nspname='public'
      and caller.prosecdef
      and caller.oid<>
        'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
      and caller.prosrc ilike '%public.post_accounting_entry(%'
  loop
    execute format(
      'grant execute on function public.post_accounting_entry(date,text,text,uuid,jsonb) to %I',
      v_role.rolname
    );
  end loop;
end $$;

commit;
notify pgrst,'reload schema';
