#!/bin/sh
# A company far bigger than the database's lock table (8953), on the LOCAL test database. Makes 1,300 lists in a schema of their
# own, backs up and compares while another session keeps writing, and removes everything again. About a minute.
# Usage: sh scripts/backups-test/large.sh
db() { docker exec -i -e PGOPTIONS='-c client_min_messages=warning -c statement_timeout=110s' supabase_db_getly-localtest psql -U postgres -d postgres -v ON_ERROR_STOP=1 -qAt "$@"; }
T=0b0b0b0b-0000-4000-8000-000000008953
R=0b0b0b0b-0000-4000-8000-000000018953
X=0b0b0b0b-0000-4000-8000-000000028953
clean() {
  db -c "delete from backup.restores where id='$X'; delete from backup.runs where id='$R'; delete from backup.table_list where owner_id in ('$R','$X')" >/dev/null 2>&1
  i=0; while [ $i -lt 1300 ]; do echo "begin;"; for j in $(seq $i $((i+99))); do echo "drop table if exists zzbig.t$(printf %04d $j);"; done; echo "commit;"; i=$((i+100)); done | db
  db -c "drop schema if exists zzbig" -c "delete from public.tenants where id='$T'"
}
[ "$1" = clean ] && { clean; exit; }
trap clean EXIT
i=0; { echo "create schema zzbig;"; while [ $i -lt 1300 ]; do echo "begin;"; for j in $(seq $i $((i+99))); do t=zzbig.t$(printf %04d $j)
  echo "create table $t (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, a int, b text); create index on $t(tenant_id); create index on $t(a); create index on $t(b); insert into $t (tenant_id,a,b) values ('$T',$j,'x');"; done; echo "commit;"; i=$((i+100)); done; } | db || exit 1
db <<Q || exit 1
insert into public.tenants (id, name) values ('$T', 'Large backup test');
insert into backup.runs (id, tenant_id, reason, status, file_name, include_data, include_files) values ('$R', '$T', 'manual', 'working', 'large.zip', true, false);
Q
scan() { a=null; while :; do a=$(db -c "select coalesce(quote_literal(backup.scan('$1','$T',$a)),'')") || exit 1; [ -z "$a" ] && break; done; }
scan "$R"
echo "locks the old way: $(db -c "select count(*) + sum((select count(*) from pg_index i where i.indrelid = to_regclass(backup.q(tbl)))) from backup.table_list where owner_id='$R'"), the database has $(db -c "select current_setting('max_locks_per_transaction')::int * current_setting('max_connections')::int")"
# Every transaction writes to the first and the last list together: a backup of one moment holds equally many of both
( end=$(($(date +%s)+25)); while [ "$(date +%s)" -lt $end ]; do i=0; while [ $i -lt 200 ]; do echo "begin; insert into zzbig.t0000 (tenant_id,a) values ('$T',1); insert into zzbig.t1299 (tenant_id,a) values ('$T',1); commit;"; i=$((i+1)); done; done | db ) &
W=$!
sleep 2
db <<Q || { echo FAIL; exit 1; }
create function pg_temp.ok(p boolean, m text) returns void language plpgsql as \$\$ begin if p is not true then raise exception 'FAIL %', m; end if; raise warning 'PASS %', m; end \$\$;
begin;
select planning.backup_srv_capture('local-test-only-backups-key-0000000000', '$R') is null;
select pg_temp.ok((select count(*) from pg_locks where pid = pg_backend_pid()) < 400, 'the backup held ' || (select count(*) from pg_locks where pid = pg_backend_pid()) || ' locks at the end');
commit;
select pg_temp.ok(count(distinct tbl) >= 1300, count(distinct tbl) || ' lists and ' || sum(row_count) || ' records in the backup') from backup.chunks where run_id = '$R';
select pg_temp.ok(count(distinct n) = 1 and min(n) > 1, 'first and last list hold the same number of records (' || min(n) || ' and ' || max(n) || ')') from (select sum(row_count) n from backup.chunks where run_id = '$R' and tbl in ('zzbig.t0000','zzbig.t1299') group by tbl) q;
select pg_temp.ok((select count(*) from zzbig.t1299) > (select sum(row_count) from backup.chunks where run_id = '$R' and tbl = 'zzbig.t1299'), 'the other session was really writing');
Q
wait $W
db <<Q || exit 1
insert into backup.restores (id, tenant_id, run_id, file_name, mode, status) values ('$X', '$T', '$R', 'large.zip', 'rewind', 'checking');
select planning.backup_srv_restore_tables('local-test-only-backups-key-0000000000', '$X', (select jsonb_agg(jsonb_build_object('tbl', tbl, 'columns', columns, 'rows', row_count)) from backup.table_list where owner_id = '$R' and tbl like 'zzbig.%'), '[]', true, now());
insert into backup.restore_rows (restore_id, tbl, row_data) select '$X', c.tbl, l::jsonb from backup.chunks c cross join lateral regexp_split_to_table(c.lines, E'\n') l where c.run_id = '$R' and c.tbl like 'zzbig.%';
delete from zzbig.t0700;
update zzbig.t0701 set b = 'changed';
Q
scan "$X"
db <<Q || { echo FAIL; exit 1; }
create function pg_temp.ok(p boolean, m text) returns void language plpgsql as \$\$ begin if p is not true then raise exception 'FAIL %', m; end if; raise warning 'PASS %', m; end \$\$;
begin;
select backup.compare('$X');
select pg_temp.ok((select count(*) from pg_locks where pid = pg_backend_pid()) < 400, 'the check held ' || (select count(*) from pg_locks where pid = pg_backend_pid()) || ' locks at the end');
commit;
select pg_temp.ok((select missing from backup.restore_tables where restore_id = '$X' and tbl = 'zzbig.t0700') = 1 and (select changed from backup.restore_tables where restore_id = '$X' and tbl = 'zzbig.t0701') = 1, 'the check finds the deleted and the changed record');
select pg_temp.ok(count(*) = 2 and min(tbl) = 'zzbig.t0000' and max(tbl) = 'zzbig.t1299', 'only the two lists being written to have newer records') from backup.restore_tables where restore_id = '$X' and newer > 0;
select pg_temp.ok(sum(missing) = 1 and sum(changed) = 1, 'and nothing else differs') from backup.restore_tables where restore_id = '$X';
Q
[ "$(db -c "select count(*) from pg_proc where pronamespace = 'planning'::regnamespace and proname in ('backup_srv_restore_tables','backup_srv_claim','backup_srv_made','backup_srv_finish') and array_to_string(proconfig, ' ') like '%statement_timeout%'")" = 4 ] && echo "PASS long steps have their own time limit" || { echo "FAIL a long step has no time limit of its own"; exit 1; }
echo "large.sh done"
