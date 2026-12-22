-- Undo 8810, step 2 of 2: only after step 1 has taken effect.
do $$ begin
  if exists (select 1 from pg_roles, unnest(rolconfig) c where rolname = 'authenticator' and c like 'pgrst.db_pre_request=temp_access.%') then
    raise exception 'Run step 1 first';
  end if;
end $$;
drop trigger if exists temp_access_keep_guest on auth.users;
do $$ declare t record; begin
  for t in select format('%I.%I', schemaname, tablename) as name from pg_policies where policyname = 'temp_access_secrets' loop
    execute format('drop policy temp_access_secrets on %s', t.name);
  end loop;
end $$;
do $$ begin
  if to_regclass('sysadmin.minute_batch') is not null then delete from sysadmin.minute_batch where jobname = 'temp-access-tick'; end if;
  perform cron.unschedule(jobid) from cron.job where jobname = 'temp-access-tick';
end $$;
drop policy if exists temp_access_files_read on storage.objects;
drop policy if exists temp_access_files_add on storage.objects;
drop policy if exists temp_access_files_change on storage.objects;
drop policy if exists temp_access_files_remove on storage.objects;
do $$ declare f regprocedure; begin
  if to_regclass('commerce.tab_items') is not null then drop policy if exists temp_access_live on commerce.tab_items; end if;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname ~ '^(platform_)?temp_access_' loop
    execute format('drop function %s', f);
  end loop;
end $$;
drop schema if exists temp_access cascade;
notify pgrst, 'reload schema';
