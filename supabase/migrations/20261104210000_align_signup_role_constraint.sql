begin;

do $$
begin
  if to_regclass('public.users_profile') is null
     or not exists (
       select 1
       from information_schema.columns
       where table_schema = 'public'
         and table_name = 'users_profile'
         and column_name = 'role'
     ) then
    raise exception 'The users_profile.role column is required';
  end if;
end $$;

alter table public.users_profile
  alter column role set default 'crew_technician',
  drop constraint if exists users_profile_role_check,
  add constraint users_profile_role_check
    check (role in ('admin','finance','manager','crew_technician'));

commit;
notify pgrst, 'reload schema';
