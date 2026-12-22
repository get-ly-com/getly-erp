-- Undo 8950, 8951 and 8952. Backup files already sent to a company's own storage stay there; ErpJoy forgets them.
-- Files in the company-backups bucket must be removed through the Storage API first, so the bucket itself is kept if not empty.
select cron.unschedule('company-backups') where exists (select 1 from cron.job where jobname = 'company-backups');
drop policy if exists company_backups_pass_read on storage.objects;
drop policy if exists company_backups_pass_add on storage.objects;
drop policy if exists company_backups_pass_delete on storage.objects;
drop policy if exists company_backups_owner_upload on storage.objects;
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('core', 'planning') and p.proname like 'backup\_%' loop
    execute format('drop function %s', f.sig);
  end loop;
  delete from vault.secrets where id in (select secret_id from backup.destinations union select password_secret_id from backup.runs
    union select password_secret_id from backup.settings union select password_secret_id from backup.restores);
  delete from vault.secrets where name = 'backup_signing_key';
end $$;
drop schema backup cascade;
notify pgrst, 'reload schema';
