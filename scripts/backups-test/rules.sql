-- Rules test for 8950 to 8952 on the LOCAL test database. Everything rolls back.
-- Run: sh scripts/backups-test/sql.sh scripts/backups-test/rules.sql   (prints PASS lines, stops at the first failure)
begin;
set local client_min_messages = notice;
-- One long transaction here; live, every scan page is its own, so the page size by locks does not matter to this test
set local erpjoy.lock_limit = 1000000;
create function pg_temp.ok(p boolean, m text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAIL %', m; end if; raise notice 'PASS %', m; end $$;
create function pg_temp.fails(q text, want text, m text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then perform pg_temp.ok(sqlerrm ilike '%' || want || '%', m || ' (' || left(sqlerrm, 90) || ')'); return; end;
  raise exception 'FAIL % (nothing was refused)', m;
end $$;
create function pg_temp.act(p_user uuid) returns void language sql as $$ select set_config('request.jwt.claims', case when p_user is null then '' else json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text end, true) $$;
create function pg_temp.scan(p_id uuid, p_type text) returns int language plpgsql as $$ declare a text; n int := 0; begin loop a := planning.backup_srv_scan('local-test-only-backups-key-0000000000', p_type, p_id, a); n := n + 1; exit when a is null; end loop; return n; end $$;
-- One line per table: rows and a hash of them, for every table a restore may write to
create function pg_temp.print(p_tenant uuid) returns jsonb language plpgsql as $$
declare v_id uuid := gen_random_uuid(); a text; r jsonb;
begin
  loop a := backup.scan(v_id, p_tenant, a); exit when a is null; end loop;
  select jsonb_object_agg(tbl, h) into r from (select x.tbl, md5(string_agg(l, E'\n' order by l)) h from backup.read_rows(v_id) x join backup.table_list t on t.owner_id = v_id and t.tbl = x.tbl and t.mode = 'restore', unnest(string_to_array(x.lines, E'\n')) l group by x.tbl) z;
  delete from backup.table_list where owner_id = v_id;
  return r;
end $$;
create function pg_temp.diff(a jsonb, b jsonb) returns text language sql as $$ select string_agg(coalesce(x.key, y.key), ', ') from jsonb_each(a) x full join jsonb_each(b) y on x.key = y.key where x.value is distinct from y.value $$;

-- Schedules
select pg_temp.ok(backup.next_run('2h', '02:30', 1, 1, 'UTC', '2026-01-05', '2026-01-05 02:30+00') = '2026-01-05 04:30+00', 'every 2 hours');
select pg_temp.ok(backup.next_run('4h', '02:00', 1, 1, 'UTC', '2026-01-05', '2026-01-05 22:00+00') = '2026-01-06 02:00+00', 'every 4 hours rolls over midnight');
select pg_temp.ok(backup.next_run('8h', '02:00', 1, 1, 'UTC', '2026-01-05', '2026-01-05 03:00+00') = '2026-01-05 10:00+00', 'every 8 hours');
select pg_temp.ok(backup.next_run('12h', '14:00', 1, 1, 'UTC', '2026-01-05', '2026-01-05 03:00+00') = '2026-01-05 14:00+00', 'every 12 hours');
select pg_temp.ok(backup.next_run('daily', '02:00', 1, 1, 'Asia/Dubai', '2026-01-05', '2026-01-05 00:00+00') = '2026-01-05 22:00+00', 'daily in the company time zone');
select pg_temp.ok(backup.next_run('weekly', '02:00', 5, 1, 'UTC', '2026-01-05', '2026-01-05 00:00+00') = '2026-01-09 02:00+00', 'weekly on Friday');
select pg_temp.ok(backup.next_run('fortnightly', '02:00', 5, 1, 'UTC', '2026-01-09', '2026-01-09 02:00+00') = '2026-01-23 02:00+00', 'fortnightly skips a week');
select pg_temp.ok(backup.next_run('monthly', '02:00', 1, 31, 'UTC', '2026-01-05', '2026-02-01 00:00+00') = '2026-02-28 02:00+00', 'monthly on the 31st uses the last day');
select pg_temp.ok(backup.next_run('daily', '01:30', 1, 1, 'Europe/London', '2026-01-05', '2026-03-28 12:00+00') > '2026-03-28 12:00+00', 'daily over the clock change');

create temp table v as select 'eabf2fa1-e7d7-4c49-bef8-05643056b08d'::uuid t, '684da5d4-b128-4226-b8b8-e191b2544688'::uuid u, '1614ba27-eb23-4281-8e77-27a2d3e87b45'::uuid other, null::uuid run, null::uuid res, null::jsonb fp0, null::jsonb fp1;
grant select on v to authenticated, anon;

-- Who may do what
select pg_temp.act(null);
select pg_temp.fails(format('select core.backup_overview(%L)', t), 'not found', 'signed out sees nothing') from v;
select pg_temp.act('b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f');
select pg_temp.fails(format('select core.backup_overview(%L)', t), 'not found', 'another company''s owner sees nothing') from v;
insert into public.tenant_members (tenant_id, user_id, role) select t, 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f', 'admin' from v;
select pg_temp.ok(core.backup_overview(t)->>'role' = 'admin', 'an admin can look') from v;
select pg_temp.fails(format('select core.backup_destination_save(%L, null, ''email'', ''x'', ''{"to":"a@b.co"}'', null, true)', t), 'owner', 'an admin cannot add storage') from v;
select pg_temp.fails(format('select core.backup_restore_start(%L, null, ''x'', ''x'', null, ''add'')', t), 'owner', 'an admin cannot restore') from v;
delete from public.tenant_members where user_id = 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f' and tenant_id = (select t from v);
select pg_temp.fails('select planning.backup_srv_claim(''wrong-key-wrong-key-wrong-key-wrong-key'')', 'not allowed', 'server functions need the server key');
select pg_temp.ok(not has_schema_privilege('anon', 'backup', 'create') and not has_table_privilege('authenticated', 'backup.destinations', 'select') and not has_function_privilege('anon', 'backup.apply(uuid)', 'execute') and not has_function_privilege('authenticated', 'backup.secret(uuid)', 'execute') and not has_function_privilege('anon', 'core.backup_overview(uuid)', 'execute') and not has_function_privilege('anon', 'backup.destination_doc(backup.destinations)', 'execute'), 'nothing inside is callable from outside');

-- Settings and storage
select pg_temp.act(u) from v;
select pg_temp.fails(format('select core.backup_settings_save(%L, ''../x'', true, true, ''daily'', ''02:00'', 1, 1, ''UTC'', 7)', t), 'file name', 'a bad file name start is refused') from v;
select pg_temp.fails(format('select core.backup_settings_save(%L, ''x'', true, true, ''daily'', ''02:00'', 1, 1, ''UTC'', 7, ''short'')', t), '12 characters', 'a short password is refused') from v;
select core.backup_settings_save(t, 'aqtar', true, true, 'daily', '02:00', 1, 1, 'UTC', 7, 'a long enough password') from v;
select pg_temp.ok(core.backup_overview(t)->'settings'->>'has_password' = 'true' and core.backup_overview(t)::text not like '%long enough%', 'the password is saved and never shown') from v;
update public.tenants set name = name where false;
create temp table dest as select (core.backup_destination_save(t, null, 'sftp', 'Office', '{"host":"backup.example.com","port":22,"user":"bk","folder":"erp"}', 'sekret-pass-1', true)->>'id')::uuid id from v;
select pg_temp.ok(core.backup_overview(t)::text not like '%sekret-pass%', 'the storage password is never shown') from v;
select pg_temp.fails(format('select core.backup_destination_save(%L, %L, ''sftp'', ''Office'', ''{"host":"evil.example.net","port":22,"user":"bk"}'', null, true)', t, (select id from dest)), 'enter the password', 'a saved password is not sent to a new server') from v;
select core.backup_destination_save(t, (select id from dest), 'sftp', 'Office 2', '{"host":"backup.example.com","port":22,"user":"bk","folder":"other"}', null, true) from v;
select pg_temp.fails(format('select core.backup_destination_save(%L, null, ''webdav'', ''x'', ''{"url":"https://10.0.0.1/dav"}'', null, true)', t), 'domain name', 'a private address is refused') from v;
select pg_temp.fails(format('select core.backup_destination_save(%L, null, ''sftp'', ''x'', ''{"host":"a.example.com","port":22,"user":"u","folder":"../../etc"}'', ''p'', true)', t), 'folder', 'a folder that climbs out is refused') from v;

-- A due schedule makes one run
update backup.settings set next_run_at = now() - interval '1 minute' where tenant_id = (select t from v);
select backup.tick();
select pg_temp.ok((select count(*) = 1 and bool_and(reason = 'scheduled' and file_name like 'aqtar-%.zip.enc') from backup.runs where tenant_id = t) and (select next_run_at > now() from backup.settings where tenant_id = t), 'a due schedule queues one backup and sets the next time') from v;
select pg_temp.fails(format('select core.backup_run_now(%L)', t), 'already', 'two backups cannot run at once') from v;

-- Take the backup
create temp table job as select planning.backup_srv_claim('local-test-only-backups-key-0000000000') j;
select pg_temp.ok(j->>'type' = 'run' and j->>'tenant' = t::text and j->>'password' = 'a long enough password' and j->'destinations'->0->>'secret' = 'sekret-pass-1', 'the server gets the job and its secrets') from job, v;
select pg_temp.ok(planning.backup_srv_claim('local-test-only-backups-key-0000000000') is null, 'a held job is not given out twice');
update v set run = (select (j->>'id')::uuid from job);
select pg_temp.ok(pg_temp.scan(run, 'run') >= 1, 'scan finishes') from v;
create temp table cap as select planning.backup_srv_capture('local-test-only-backups-key-0000000000', run) c from v;
select pg_temp.ok((c->>'rows')::bigint > 5000, 'captured ' || (c->>'rows') || ' records in ' || jsonb_array_length(c->'tables') || ' lists') from cap;
select pg_temp.ok(not exists (select 1 from backup.chunks c, unnest(string_to_array(c.lines, E'\n')) l where c.run_id = v.run and (l::jsonb ? 'tenant_id') and l::jsonb->>'tenant_id' <> v.t::text), 'no other company''s records are in it') from v;
select pg_temp.ok(not exists (select 1 from backup.chunks c, unnest(string_to_array(c.lines, E'\n')) l, jsonb_object_keys(l::jsonb) k where c.run_id = v.run and accounting.portability_secret_column(k)), 'no password or token columns are in it') from v;
create temp table kept as select c.tbl, c.lines from backup.chunks c, v where c.run_id = v.run;
create temp table lists as select c->'tables' t, c->'empty' e from cap;
select planning.backup_srv_copy('local-test-only-backups-key-0000000000', run, (select id from dest), 'stored', 'other/x.zip', null, 'SHA256:abc') from v;
select planning.backup_srv_made('local-test-only-backups-key-0000000000', run, 1000, repeat('a', 64), 0, 0, '{}') from v;
select planning.backup_srv_finish('local-test-only-backups-key-0000000000', run, null) from v;
select pg_temp.ok((select status from backup.runs where id = run) = 'done' and not exists (select 1 from backup.chunks where run_id = run), 'the run is finished and its working rows are gone') from v;

create function pg_temp.begin_restore(p_mode text) returns uuid language plpgsql as $$
declare v_id uuid; r record; x record; k text := 'local-test-only-backups-key-0000000000'; j jsonb;
begin
  select * into x from v;
  v_id := (core.backup_restore_start(x.t, x.run, null, null, null, p_mode)->>'id')::uuid;
  j := planning.backup_srv_claim(k);
  if j->>'id' <> v_id::text then raise exception 'wrong job'; end if;
  perform planning.backup_srv_restore_tables(k, v_id, (select t from lists), (select e from lists), true, now());
  for r in select * from kept loop perform planning.backup_srv_restore_rows(k, v_id, r.tbl, r.lines); end loop;
  perform pg_temp.scan(v_id, 'restore');
  perform planning.backup_srv_restore_step(k, v_id, 'compare');
  return v_id;
end $$;
create function pg_temp.go(p_id uuid, p_modules text[]) returns jsonb language plpgsql as $$
declare k text := 'local-test-only-backups-key-0000000000'; j jsonb; x record;
begin
  select * into x from v;
  perform core.backup_restore_confirm(x.t, p_id, p_modules, false, (select name from public.tenants where id = x.t));
  perform planning.backup_srv_claim(k);
  j := planning.backup_srv_restore_step(k, p_id, 'apply');
  perform planning.backup_srv_restore_step(k, p_id, 'done');
  return j;
end $$;

-- Nothing changed: the check says so
update v set fp0 = pg_temp.print(t);
update v set res = pg_temp.begin_restore('rewind');
select pg_temp.ok((select sum(missing) + sum(changed) + sum(newer) from backup.restore_tables where restore_id = res) = 0, 'an untouched company shows no differences') from v;
select core.backup_restore_cancel(t, res) from v;

-- Another company's records are refused
update v set res = (core.backup_restore_start(t, run, null, null, null, 'add')->>'id')::uuid;
select planning.backup_srv_claim('local-test-only-backups-key-0000000000');
select planning.backup_srv_restore_tables('local-test-only-backups-key-0000000000', res, (select t from lists), (select e from lists), true, now()) from v;
select pg_temp.fails(format('select planning.backup_srv_restore_rows(''local-test-only-backups-key-0000000000'', %L, ''crm.contacts'', %L)', res, jsonb_build_object('id', gen_random_uuid(), 'tenant_id', other)::text), 'another company', 'records of another company are refused') from v;
select core.backup_restore_cancel(t, res) from v;

-- Damage: delete contacts the normal way, so linked records go or lose their link as the tables say. Then change customers, lose
-- journal lines and add a contact, without triggers, as a bad script would.
create temp table before_logs as select (select count(*) from crm.notifications) n, (select count(*) from net.http_request_queue) q;
delete from crm.contacts where id in (select id from crm.contacts where tenant_id = (select t from v) order by id limit 50);
set local session_replication_role = replica;
update accounting.customers set name = 'WRONG ' || name where tenant_id = (select t from v);
delete from accounting.journal_lines where id in (select id from accounting.journal_lines where tenant_id = (select t from v) order by id limit 200);
insert into crm.contacts select (jsonb_populate_record(c, jsonb_build_object('id', gen_random_uuid(), 'email', 'new-' || gen_random_uuid() || '@example.test'))).* from crm.contacts c where c.tenant_id = (select t from v) limit 1;
set local session_replication_role = origin;
update v set fp1 = pg_temp.print(t);
select pg_temp.ok(fp0 is distinct from fp1, 'the company is damaged: ' || pg_temp.diff(fp0, fp1)) from v;

-- Bring back deleted records only
update v set res = pg_temp.begin_restore('add');
select pg_temp.ok((select missing = 50 from backup.restore_tables where restore_id = res and tbl = 'crm.contacts') and (select changed > 0 from backup.restore_tables where restore_id = res and tbl = 'accounting.customers'), 'the check counts the damage before anything changes') from v;
select pg_temp.fails(format('select core.backup_restore_confirm(%L, %L, array[''crm''], false, ''wrong name'')', t, res), 'company name', 'the company name must be typed') from v;
select pg_temp.ok((r->>'added')::int = m.n and m.n >= 50 and (r->>'changed')::int = 0 and (r->>'removed')::int = 0, 'bringing back CRM adds exactly the lost records, ' || m.n || ': ' || r::text)
  from v, lateral (select sum(missing)::int n from backup.restore_tables where restore_id = res and module = 'crm') m, lateral pg_temp.go(res, array['crm']) r;
select pg_temp.ok((select count(*) from accounting.customers where tenant_id = t and name like 'WRONG %') > 0 and exists (select 1 from crm.contacts where tenant_id = t and email like 'new-%@example.test'), 'other modules and newer records are left alone') from v;
-- Undo it
select core.backup_restore_undo(t, res) from v;
select planning.backup_srv_claim('local-test-only-backups-key-0000000000');
select planning.backup_srv_restore_step('local-test-only-backups-key-0000000000', res, 'undo') from v;
select pg_temp.ok(pg_temp.diff(pg_temp.print(t), fp1) is null, 'undo puts everything back as it was before the restore') from v;

-- Go back to the backup, every module
update v set res = pg_temp.begin_restore('rewind');
savepoint half;
delete from backup.restore_rows where ctid = (select min(ctid) from backup.restore_rows where restore_id = (select res from v));
select pg_temp.fails(format('select pg_temp.go(%L, array[''crm''])', res), 'not complete', 'a restore with unpacked rows missing stops before it changes anything') from v;
rollback to half;
select pg_temp.go(res, (select array_agg(distinct module) from backup.restore_tables where restore_id = res)) from v;
select pg_temp.ok(pg_temp.diff(pg_temp.print(t), fp0) is null, 'going back gives exactly the company in the backup, table by table') from v;
select pg_temp.ok((select count(*) from crm.notifications where title not in ('A restore finished', 'New backup storage added')) <= n, 'the restore set off no notifications') from before_logs;
select core.backup_restore_undo(t, res) from v;
select planning.backup_srv_claim('local-test-only-backups-key-0000000000');
select planning.backup_srv_restore_step('local-test-only-backups-key-0000000000', res, 'undo') from v;
select pg_temp.ok(pg_temp.diff(pg_temp.print(t), fp1) is null, 'undoing the full restore also works') from v;

-- Every link between records still holds, for the tables that were touched
select pg_temp.ok(not exists (select 1 from accounting.journal_lines l where l.tenant_id = t and not exists (select 1 from accounting.journal_entries e where e.id = l.entry_id)), 'journal lines still have their entries') from v;

-- Passes
create temp table pass as select core.backup_pass(t, 'download', run) p from v;
select pg_temp.ok(planning.backup_srv_open('local-test-only-backups-key-0000000000', p, 'download')->>'run' = run::text, 'a pass opens its backup') from pass, v;
select pg_temp.fails(format('select planning.backup_srv_open(''local-test-only-backups-key-0000000000'', %L, ''download'')', p), 'run out', 'a pass works once') from pass;
select set_config('request.headers', json_build_object('x-backup-pass', backup.new_pass(t, 'files', run, false, interval '1 minute'))::text, true) from v;
select pg_temp.ok(backup.file_pass(t || '/a', false) and not backup.file_pass(t || '/a', true) and not backup.file_pass(other || '/a', false), 'a file pass opens one company''s folder, and read means read') from v;
select set_config('request.headers', '{}', true);
select pg_temp.ok(not backup.file_pass(t || '/a', false), 'no pass, no files') from v;
select pg_temp.ok(count(*) > 10, 'the log has the story: ' || count(*) || ' lines') from backup.log;
rollback;
