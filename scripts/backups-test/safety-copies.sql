-- Needs safety-setup.sql in front of it
savepoint a;
-- 5. Numbers that grew since the check go back to the owner
insert into crm.contacts (id, tenant_id, name) select '00000000-0000-4000-8000-0000000000e0', t, 'Added before the check' from v;
select pg_temp.check_it('rewind');
insert into crm.contacts (id, tenant_id, name) select '00000000-0000-4000-8000-0000000000e1', t, 'Added after the check' from v;
savepoint b;
select pg_temp.confirm(array['crm']);
select pg_temp.fails('select pg_temp.step(''apply'')', 'while the restore was starting', 'a restore never removes more than was counted');
rollback to b;
select pg_temp.confirm(array['crm']);
select pg_temp.scan(res, 'restore') from v;
select pg_temp.ok(pg_temp.step('compare')->>'again' = 'true', 'more would change now, so the worker stops');
select pg_temp.ok(status = 'ready' and error is not null, 'the owner is asked to look again') from backup.restores, v where id = v.res;
select pg_temp.ok((core.backup_restore_view(t, res)->>'status') = 'ready' and (select newer = 2 from backup.restore_tables where restore_id = res and tbl = 'crm.contacts'), 'with the new number on the screen') from v;
select pg_temp.confirm(array['crm']);
select pg_temp.scan(res, 'restore') from v;
select pg_temp.ok(pg_temp.step('compare')->>'again' is null, 'and the second time it goes ahead');
select pg_temp.step('apply');
select pg_temp.ok(not exists (select 1 from crm.contacts where id = '00000000-0000-4000-8000-0000000000e1'), 'going back removes it');
rollback to a;

-- 6. Undo never removes work done since the restore
delete from crm.contacts where tenant_id = (select t from v) and name = 'Safety contact';
select pg_temp.check_it('add');
select pg_temp.ok((select missing from backup.restore_tables where restore_id = res and tbl = 'crm.contacts') = 1, 'one contact was lost') from v;
select pg_temp.confirm(array['crm']); select pg_temp.step('apply'); select pg_temp.step('done');
insert into accounting.fin_kyc (contact_id, tenant_id) select c.id, t from crm.contacts c, v where c.tenant_id = v.t and c.name = 'Safety contact';
select core.backup_restore_undo(t, res) from v; select planning.backup_srv_claim(pg_temp.k());
select pg_temp.fails('select pg_temp.step(''undo'')', 'made after the restore', 'undo stops when newer records depend on what came back');
rollback to a;

-- 7. Links that were already broken stay as they were
set local session_replication_role = replica;
update crm.deals set contact_id = gen_random_uuid() where id = (select id from crm.deals d, v where d.tenant_id = v.t order by id limit 1);
set local session_replication_role = origin;
create temp table broken as select id, contact_id from crm.deals d, v where d.tenant_id = v.t order by id limit 1;
delete from crm.contacts where tenant_id = (select t from v) and name = 'Safety contact';
select pg_temp.check_it('add'); select pg_temp.confirm(array['crm']); select pg_temp.step('apply');
select pg_temp.ok(not exists (select 1 from broken b join crm.deals d on d.id = b.id where d.contact_id is distinct from b.contact_id), 'links that were broken before the restore are left alone');
rollback to a;

-- 8. Which copies are cleared away (this company keeps 2)
create function pg_temp.past(p_name text, p_status text, p_left int, p_data boolean, p_age int) returns void language sql as $$
  with r as (insert into backup.runs (tenant_id, reason, status, include_data, include_files, file_name, files_left_out, created_at) select t, 'manual', p_status, p_data, true, p_name, p_left, now() - make_interval(hours => p_age) from v returning id)
  insert into backup.copies (run_id, tenant_id, destination_id, kind, name, path, status, created_at) select r.id, v.t, dest.id, 'sftp', 'Office', p_name, 'stored', now() - make_interval(hours => p_age) from r, v, dest $$;
create function pg_temp.finish(p_left int, p_copy text) returns text language plpgsql as $$
declare r uuid := pg_temp.take(); o jsonb;
begin
  perform planning.backup_srv_made(pg_temp.k(), r, 1, repeat('b', 64), 0, p_left, '{}');
  perform planning.backup_srv_copy(pg_temp.k(), r, (select id from dest), p_copy, 'new.zip', null, null);
  o := planning.backup_srv_finish(pg_temp.k(), r, null);
  return (select string_agg(e->>'path', ',' order by e->>'path') from jsonb_array_elements(o) e);
end $$;
delete from backup.runs where tenant_id = (select t from v);
select pg_temp.past('whole', 'done', 0, true, 9); select pg_temp.past('part1', 'partial', 3, true, 5); select pg_temp.past('part2', 'partial', 3, true, 4); select pg_temp.past('part3', 'partial', 3, true, 3);
savepoint b;
select pg_temp.ok(pg_temp.finish(3, 'stored') = 'part1,part2', 'incomplete backups never push out the last complete one');
rollback to b;
select pg_temp.ok(pg_temp.finish(0, 'stored') = 'part1,part2,whole', 'a new complete one does');
rollback to b;
select pg_temp.ok(pg_temp.finish(0, 'failed') is null, 'a backup that was not stored clears nothing away');
rollback to b;
select pg_temp.past('files', 'done', 0, false, 1);
select pg_temp.ok(pg_temp.finish(3, 'stored') = 'part1,part2,part3', 'a files-only backup does not count as a backup of the records');
rollback to a;

-- 9. A worker that dies after a copy was saved: that copy counts, can be restored, and no second file is made under its name
update v set run = pg_temp.take();
select planning.backup_srv_made(pg_temp.k(), run, 77, repeat('c', 64), 0, 0, '{}') from v;
insert into backup.destinations (tenant_id, kind, name, config) select t, 'erpjoy', 'ErpJoy storage', '{}' from v;
select planning.backup_srv_copy(pg_temp.k(), run, (select id from dest), 'stored', 'first.zip', null, null) from v;
update backup.runs set lease_until = now() - interval '1 minute' where id = (select run from v);
select pg_temp.ok(planning.backup_srv_claim(pg_temp.k()) is null, 'the run is not started over');
select pg_temp.ok(status = 'partial' and sha256 = repeat('c', 64) and (select count(*) from backup.copies c where c.run_id = r.id and c.status = 'failed') = 1, 'it is closed with the file that was stored, and says what is missing') from backup.runs r, v where r.id = v.run;
select pg_temp.ok((core.backup_restore_start(t, run, null, null, null, 'add')->>'id') is not null, 'and it can be restored') from v;
rollback to a;

-- 10. Uploaded files and passwords do not stay behind
insert into storage.objects (bucket_id, name) select 'company-backups', t || '/uploads/' || gen_random_uuid() from v;
create temp table up as select name from storage.objects, v where bucket_id = 'company-backups' and name like t || '/uploads/%' and created_at > now() - interval '1 minute' limit 1;
select pg_temp.ok(not exists (select 1 from backup.old_uploads() o join up on up.name = o.path), 'a fresh upload is kept');
update v set res = (core.backup_restore_start(t, null, (select name from up), 'mine.zip', 'the password of the file', 'add')->>'id')::uuid;
create temp table pw as select password_secret_id id from backup.restores, v where id = res;
select pg_temp.ok(exists (select 1 from vault.secrets s, pw where s.id = pw.id) and not exists (select 1 from backup.old_uploads() o join up on up.name = o.path), 'and while its restore is open');
select core.backup_restore_cancel(t, res) from v;
select pg_temp.ok(not exists (select 1 from vault.secrets s, pw where s.id = pw.id) and exists (select 1 from jsonb_array_elements(planning.backup_srv_old_uploads(pg_temp.k())) e, up where e->>'path' = up.name), 'afterwards the password is gone and the file is cleared away');
create temp table s as select secret_id id from backup.destinations, v where tenant_id = t and secret_id is not null;
delete from backup.destinations where tenant_id = (select t from v);
select pg_temp.ok((select count(*) from s) > 0 and not exists (select 1 from vault.secrets x join s on s.id = x.id), 'storage passwords leave the vault with the storage');
select core.backup_settings_save(t, 'safe', true, true, 'off', '02:00', 1, 1, 'UTC', 2, 'first long password') from v;
create temp table p1 as select password_secret_id id from backup.settings, v where tenant_id = t;
update v set run = backup.new_run(t, 'manual', u, null);
select core.backup_settings_save(t, 'safe', true, true, 'off', '02:00', 1, 1, 'UTC', 2, 'second long password') from v;
select pg_temp.ok(exists (select 1 from vault.secrets x join p1 on p1.id = x.id), 'an old password stays while a backup needs it');
delete from backup.runs where tenant_id = (select t from v);
select pg_temp.ok(not exists (select 1 from vault.secrets x join p1 on p1.id = x.id), 'and goes with the last one');
insert into storage.objects (bucket_id, name) select 'company-backups', t || '/uploads/' || gen_random_uuid() from v, generate_series(1, 5);
select pg_temp.ok(not backup.owner_upload(t || '/uploads/' || gen_random_uuid()), 'five waiting uploads are enough') from v;
rollback;
