-- Behavioral and privilege assertions for migration 2900.
-- Run only on a verified staging project. The outer transaction is rolled
-- back so the generated journals, temporary account, and period-state probes
-- do not persist.
begin;

do $$
declare
  v_guard public.maurent_staging_test_guard%rowtype;
begin
  select * into v_guard
    from public.maurent_staging_test_guard
    where singleton;
  if not found or v_guard.environment<>'staging'
     or v_guard.staging_project_ref !~ '^[a-z0-9]{20}$'
     or v_guard.staging_project_ref='mytahbgrhklhoyygijgg'
     or v_guard.confirmation<>
       'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT' then
    raise exception 'Staging guard is missing or invalid';
  end if;
  if to_regprocedure('public.maurent_2900_assert_journal_rejected(date,text,uuid,jsonb,text)') is not null then
    raise exception 'Unexpected existing 2900 staging-only assertion function';
  end if;
end $$;

create function public.maurent_2900_assert_journal_rejected(
  p_entry_date date,
  p_source_type text,
  p_source_id uuid,
  p_lines jsonb,
  p_expected_message text
)
returns void
language plpgsql
as $$
declare
  v_message text;
  v_succeeded boolean := false;
begin
  begin
    perform public.post_accounting_entry(
      p_entry_date,'Migration 2900 negative test',
      p_source_type,p_source_id,p_lines
    );
    v_succeeded:=true;
  exception when others then
    get stacked diagnostics v_message=message_text;
    if position(lower(p_expected_message) in lower(v_message))=0 then
      raise exception 'Expected error containing "%", received "%"',
        p_expected_message,v_message;
    end if;
  end;
  if v_succeeded then
    raise exception 'Expected journal post to fail with message containing "%"',
      p_expected_message;
  end if;
  if exists (
    select 1 from public.accounting_journal_entries
    where source_type=p_source_type and source_id=p_source_id
  ) then
    raise exception 'Rejected journal post left a partial journal entry';
  end if;
end
$$;

do $$
begin
  if to_regprocedure('public.maurent_2900_test_fail_second_line()') is not null
     or exists (
       select 1 from pg_trigger
       where tgname='trg_2900_test_fail_second_line'
         and tgrelid='public.accounting_journal_lines'::regclass
         and not tgisinternal
     ) then
    raise exception 'Unexpected existing 2900 staging-only test function or trigger';
  end if;
end
$$;

create function public.maurent_2900_test_fail_second_line()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (
    select 1
    from public.accounting_journal_entries
    where id=new.journal_entry_id
      and source_type='staging_journal_partial_failure'
  ) and exists (
    select 1
    from public.accounting_journal_lines
    where journal_entry_id=new.journal_entry_id
  ) then
    raise exception 'Staging forced second journal-line failure';
  end if;
  return new;
end
$$;

create trigger trg_2900_test_fail_second_line
before insert on public.accounting_journal_lines
for each row execute function public.maurent_2900_test_fail_second_line();

do $$
declare
  v_definition text;
  v_security_definer boolean;
  v_config text[];
  v_has_unauthorized_execute boolean;
  v_caller_owner_missing_execute boolean;
  v_client_role_has_execute boolean;
  v_client_role_owns_caller boolean;
  v_open_period date;
  v_inactive_code text := 'STG-INACTIVE-'||replace(gen_random_uuid()::text,'-','');
  v_source_id uuid := gen_random_uuid();
  v_large_source_id uuid := gen_random_uuid();
  v_entry_id uuid;
  v_replay_id uuid;
  v_large_entry_id uuid;
  v_line_count integer;
  v_entry_count integer;
  v_test_source text := 'staging_journal_hardening';
  v_inactive_code_lines jsonb;
begin
  select pg_get_functiondef(proc.oid),proc.prosecdef,proc.proconfig
    into v_definition,v_security_definer,v_config
    from pg_proc proc
    where proc.oid=
      'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure;
  if not found or not v_security_definer
     or not ('search_path=""'=any(coalesce(v_config,array[]::text[])))
     or v_definition not ilike '%pg_advisory_xact_lock%'
     or v_definition not ilike '%hashtext(v_source_type || '':'' || p_source_id::text)%'
     or v_definition not ilike '%where source_type=v_source_type and source_id=p_source_id%'
     or v_definition not ilike '%btrim(p_description),v_source_type,p_source_id,auth.uid()%'
     or v_definition not ilike '%for update%'
     or v_definition not ilike '%if not v_period.is_open or v_period.is_published then%'
     or v_definition ilike '%current_date%' then
    raise exception 'Posting function must be SECURITY DEFINER with empty search_path, advisory lock, period row lock, and publication check';
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.accounting_periods'::regclass
      and conname='accounting_periods_publication_state_check'
  ) then
    raise exception 'Expected schema constraint requires published periods to be closed';
  end if;
  select exists (
    select 1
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
        or caller_owner.rolname in (
          'anon','authenticated','service_role','authenticator'
        )
      )
  ) into v_client_role_owns_caller;
  if v_client_role_owns_caller then
    raise exception 'A client-facing role owns a SECURITY DEFINER journal-posting caller';
  end if;

  select exists (
    select 1
    from pg_roles client_role
    where client_role.rolname in (
      'anon','authenticated','service_role','authenticator'
    )
      and has_function_privilege(
        client_role.rolname,
        'public.post_accounting_entry(date,text,text,uuid,jsonb)',
        'EXECUTE'
      )
  ) into v_client_role_has_execute;
  select exists (
    select 1
    from pg_proc proc
    cross join lateral aclexplode(
      coalesce(proc.proacl,acldefault('f',proc.proowner))
    ) acl_entry
    where proc.oid=
        'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
      and acl_entry.privilege_type='EXECUTE'
      and (
        acl_entry.grantee=0
        or (
          acl_entry.grantee<>proc.proowner
          and not exists (
            select 1
            from pg_proc caller
            join pg_namespace caller_schema on caller_schema.oid=caller.pronamespace
            where caller_schema.nspname='public'
              and caller.prosecdef
              and caller.proowner=acl_entry.grantee
              and caller.oid<>
                'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
              and caller.prosrc ilike '%public.post_accounting_entry(%'
          )
        )
      )
  ) into v_has_unauthorized_execute;
  if v_has_unauthorized_execute or v_client_role_has_execute then
    raise exception 'Journal-posting EXECUTE must be limited to its owner and owners of trusted SECURITY DEFINER callers';
  end if;
  select exists (
    select 1
    from pg_proc caller
    join pg_namespace caller_schema on caller_schema.oid=caller.pronamespace
    join pg_roles caller_owner on caller_owner.oid=caller.proowner
    where caller_schema.nspname='public'
      and caller.prosecdef
      and caller.oid<>
        'public.post_accounting_entry(date,text,text,uuid,jsonb)'::regprocedure
      and caller.prosrc ilike '%public.post_accounting_entry(%'
      and not has_function_privilege(
        caller_owner.rolname,
        'public.post_accounting_entry(date,text,text,uuid,jsonb)',
        'EXECUTE'
      )
  ) into v_caller_owner_missing_execute;
  if v_caller_owner_missing_execute then
    raise exception 'A SECURITY DEFINER caller owner lacks EXECUTE on the journal-posting function';
  end if;

  select period_start into v_open_period
    from public.accounting_periods
    where current_date between period_start and period_end
      and is_open and not is_published
    for update;
  if not found then
    raise exception 'Staging requires an open, unpublished period covering current_date';
  end if;
  insert into public.accounting_accounts(
    account_code,name,account_type,normal_balance,is_active
  ) values (
    v_inactive_code,'Staging inactive account','asset','debit',false
  );
  v_inactive_code_lines:=jsonb_build_array(
    jsonb_build_object('account_code',v_inactive_code,'debit',25,'credit',0),
    jsonb_build_object('account_code','4101','debit',0,'credit',25)
  );

  v_entry_id:=public.post_accounting_entry(
    current_date,'Migration 2900 balanced test','  '||v_test_source||'  ',v_source_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',125.50,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',125.50)
    )
  );
  if v_entry_id is null then raise exception 'Balanced journal did not return an ID'; end if;
  select count(*) into v_entry_count
    from public.accounting_journal_entries
    where source_type=v_test_source and source_id=v_source_id;
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id=v_entry_id;
  if v_entry_count<>1 or v_line_count<>2 then
    raise exception 'Balanced journal did not create exactly one entry with two lines';
  end if;
  if not exists (
    select 1 from public.accounting_journal_entries
    where id=v_entry_id and source_type=v_test_source
  ) then
    raise exception 'Journal source_type was not normalized before insertion';
  end if;

  v_replay_id:=public.post_accounting_entry(
    current_date,'Migration 2900 balanced test replay',v_test_source,v_source_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',125.50,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',125.50)
    )
  );
  select count(*) into v_entry_count
    from public.accounting_journal_entries
    where source_type=v_test_source and source_id=v_source_id;
  if v_replay_id<>v_entry_id or v_entry_count<>1 then
    raise exception 'Whitespace-variant replay bypassed normalized idempotency';
  end if;

  v_large_entry_id:=public.post_accounting_entry(
    current_date,'Migration 2900 aggregate amount test',
    'staging_journal_large_balanced',v_large_source_id,
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',700000000000,'credit',0),
      jsonb_build_object('account_code','1101','debit',700000000000,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',700000000000),
      jsonb_build_object('account_code','4101','debit',0,'credit',700000000000)
    )
  );
  select count(*) into v_line_count
    from public.accounting_journal_lines
    where journal_entry_id=v_large_entry_id;
  if v_large_entry_id is null or v_line_count<>4 then
    raise exception 'Valid per-line numeric(14,2) amounts were incorrectly capped by aggregate total';
  end if;

  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',100,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',90)
    ),'not balanced'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,'staging_journal_partial_failure',gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',100,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',100)
    ),'Staging forced second journal-line failure'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',-1,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',-1)
    ),'cannot be negative'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',0,'credit',-1),
      jsonb_build_object('account_code','4101','debit',0,'credit',1)
    ),'cannot be negative'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',1,'credit',1),
      jsonb_build_object('account_code','4101','debit',0,'credit',2)
    ),'both debit and credit'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',0,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',0)
    ),'positive debit or credit'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',1.001,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',1.001)
    ),'two decimal places'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',1000000000000,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',1000000000000)
    ),'numeric(14,2) capacity'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    '[{"account_code":"1101","debit":"25","credit":0},
      {"account_code":"4101","debit":0,"credit":25}]'::jsonb,
    'numeric debit and credit'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','STG-MISSING-ACCOUNT','debit',25,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',25)
    ),'missing or inactive'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),v_inactive_code_lines,
    'missing or inactive'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',25,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',25)
    ),'requires at least two lines'
  );
  perform public.maurent_2900_assert_journal_rejected(
    date '2100-01-01',v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',25,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',25)
    ),'No accounting period covers'
  );
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_object('account_code','1101','debit',25,'credit',25),
    'JSON array'
  );

  update public.accounting_periods
    set is_open=false,closed_at=now()
    where period_start=v_open_period;
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',25,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',25)
    ),'closed or published'
  );

  -- The schema constraint requires a published period to be closed, so a
  -- published-only state cannot be represented independently of is_open.
  update public.accounting_periods
    set is_open=false,is_published=true,published_at=now()
    where period_start=v_open_period;
  perform public.maurent_2900_assert_journal_rejected(
    current_date,v_test_source,gen_random_uuid(),
    jsonb_build_array(
      jsonb_build_object('account_code','1101','debit',25,'credit',0),
      jsonb_build_object('account_code','4101','debit',0,'credit',25)
    ),'closed or published'
  );

  raise notice 'Migration 2900 staging assertions passed; all test writes are rolled back';
end
$$;

rollback;
