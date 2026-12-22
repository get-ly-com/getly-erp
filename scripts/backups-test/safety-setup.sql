-- Safety test for 8950 to 8952 on the LOCAL test database: the ways a restore or a clean-up could lose or change records it should
-- not. Everything rolls back. Uses another company than rules.sql, so neither depends on the other. Run them one after the other: together they hold too many locks.
-- Setup shared by safety-restore.sql and safety-copies.sql. Run it with one of them:
--   sh scripts/backups-test/sql.sh scripts/backups-test/safety-setup.sql scripts/backups-test/safety-restore.sql
begin;
set local client_min_messages = notice;
set local erpjoy.lock_limit = 1000000;
create function pg_temp.ok(p boolean, m text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAIL %', m; end if; raise notice 'PASS %', m; end $$;
create function pg_temp.fails(q text, want text, m text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then perform pg_temp.ok(sqlerrm ilike '%' || want || '%', m || ' (' || left(sqlerrm, 170) || ')'); return; end;
  raise exception 'FAIL % (nothing was refused)', m;
end $$;
create function pg_temp.k() returns text language sql as $$ select 'local-test-only-backups-key-0000000000' $$;
create temp table v as select '1614ba27-eb23-4281-8e77-27a2d3e87b45'::uuid t, 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f'::uuid u, 'eabf2fa1-e7d7-4c49-bef8-05643056b08d'::uuid other, null::uuid run, null::uuid res;
select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true) from v;
create function pg_temp.scan(p_id uuid, p_type text) returns void language plpgsql as $$ declare a text; begin loop a := planning.backup_srv_scan(pg_temp.k(), p_type, p_id, a); exit when a is null; end loop; end $$;
delete from backup.restores where tenant_id = (select t from v); delete from backup.runs where tenant_id = (select t from v);
delete from backup.destinations where tenant_id = (select t from v); delete from backup.settings where tenant_id = (select t from v);

-- Which lists a restore may touch
select pg_temp.ok(backup.mode_of('accounting.group_requests') = 'copy_only' and backup.mode_of('accounting.intercompany_invoices') = 'copy_only' and backup.mode_of('accounting.intercompany_entries') = 'copy_only' and backup.mode_of('accounting.group_transfer_pricing') = 'copy_only', 'records shared by two companies are never written back');
select pg_temp.ok(bool_and(backup.mode_of(x) = 'add_only'), 'histories and signatures are only added to') from unnest(array['public.approval_history', 'docs.sign_events', 'docs.sign_signers', 'planning.agent_audit', 'accounting.install_changes', 'marketing.consents', 'core.ai_usage', 'clm.signatures', 'payroll.tax_filings', 'projects.trust_entries', 'accounting.ap_approval_log', 'einvoice.buyers']) x;
create table public.zz_link (id uuid primary key, tenant_id uuid, token_hash text, revoked_at timestamptz);
create table public.zz_once (id uuid primary key, tenant_id uuid, token_hash text, used_at timestamptz);
select pg_temp.ok(backup.mode_of('public.zz_link') = 'copy_only' and backup.mode_of('public.zz_once') = 'copy_only', 'links that were switched off or used never open again');
select pg_temp.ok(bool_and(backup.table_mode(split_part(x, '.', 1), split_part(x, '.', 2)) = 'copy_only'), 'AI connections, guest links, read-once messages, own addresses and alerts are never written back')
  from unnest(array['mcp.connections', 'mcp.requests', 'temp_access.links', 'chat.secure_messages', 'core.app_domains', 'core.pushover_log']) x;
select pg_temp.ok(bool_and(backup.mode_of(x) = 'restore'), 'ordinary lists still go back') from unnest(array['crm.contacts', 'crm.deals', 'accounting.customers', 'accounting.invoices', 'accounting.journal_lines', 'hr.appraisal_goal_ratings']) x;

-- A backup of a small, whole company
insert into crm.contacts (tenant_id, name) select t, 'Safety contact' from v;
select core.backup_settings_save(t, 'safe', true, true, 'off', '02:00', 1, 1, 'UTC', 2) from v;
create temp table dest as select (core.backup_destination_save(t, null, 'sftp', 'Office', '{"host":"backup.example.com","port":22,"user":"bk"}', 'sekret-pass-1', true)->>'id')::uuid id from v;
create function pg_temp.take() returns uuid language plpgsql as $$
declare j jsonb; x record; v_id uuid;
begin
  select * into x from v;
  v_id := backup.new_run(x.t, 'manual', x.u, null);
  j := planning.backup_srv_claim(pg_temp.k());
  if j->>'id' is distinct from v_id::text then raise exception 'wrong job %', j; end if;
  return v_id;
end $$;
update v set run = pg_temp.take();
select pg_temp.scan(run, 'run') from v;
create temp table cap as select planning.backup_srv_capture(pg_temp.k(), run) c from v;
create temp table kept as select c.tbl, c.lines from backup.chunks c, v where c.run_id = v.run;
select pg_temp.ok(c->'empty' ? 'commerce.loyalty' or exists (select 1 from kept where tbl = 'commerce.loyalty'), 'the backup says which lists were empty: ' || jsonb_array_length(c->'empty')) from cap;
create function pg_temp.walk(p_run uuid, out last bigint, out rows bigint) language plpgsql as $$
declare n bigint; m bigint;
begin
  last := 0; rows := 0;
  loop select sum(row_count), max(seq) into n, m from planning.backup_srv_chunks(pg_temp.k(), p_run, last); exit when m is null; rows := rows + n; last := m; end loop;
end $$;
select pg_temp.ok(w.last = (c->>'last')::bigint and w.rows = (c->>'rows')::bigint, 'the worker can check that every record went by: ' || w.rows) from cap, v, lateral pg_temp.walk(run) w;
select planning.backup_srv_made(pg_temp.k(), run, 1000, repeat('a', 64), 0, 0, '{}') from v;
select planning.backup_srv_copy(pg_temp.k(), run, (select id from dest), 'stored', 'good.zip', null, null) from v;
select planning.backup_srv_finish(pg_temp.k(), run, null) from v;

create function pg_temp.check_it(p_mode text, p_drop text default null) returns uuid language plpgsql as $$
declare v_id uuid; r record; x record; j jsonb;
begin
  select * into x from v;
  v_id := (core.backup_restore_start(x.t, x.run, null, null, null, p_mode)->>'id')::uuid;
  j := planning.backup_srv_claim(pg_temp.k());
  if j->>'id' is distinct from v_id::text then raise exception 'wrong job'; end if;
  perform planning.backup_srv_restore_tables(pg_temp.k(), v_id, (select jsonb_agg(e) from cap, jsonb_array_elements(c->'tables') e where e->>'tbl' is distinct from p_drop), (select c->'empty' from cap), true, now());
  for r in select * from kept where tbl is distinct from p_drop loop perform planning.backup_srv_restore_rows(pg_temp.k(), v_id, r.tbl, r.lines); end loop;
  perform pg_temp.scan(v_id, 'restore');
  perform planning.backup_srv_restore_step(pg_temp.k(), v_id, 'compare');
  update v set res = v_id;
  return v_id;
end $$;
create function pg_temp.confirm(p_modules text[]) returns void language plpgsql as $$
begin
  perform core.backup_restore_confirm(v.t, v.res, p_modules, false, (select name from public.tenants where id = v.t)) from v;
  perform planning.backup_srv_claim(pg_temp.k());
end $$;
create function pg_temp.step(p text) returns jsonb language sql as $$ select planning.backup_srv_restore_step(pg_temp.k(), (select res from v), p) $$;
create function pg_temp.contacts() returns bigint language sql as $$ select count(*) from crm.contacts, v where tenant_id = v.t $$;

