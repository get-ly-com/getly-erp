#!/usr/bin/env bash
# Tests 9440 on a throwaway database. Usage: bash scripts/suspend-test/run.sh <container with a Supabase Postgres>
set -euo pipefail
c="${1:?name the test container}"; here="$(cd "$(dirname "$0")" && pwd)"; sql="$here/../../supabase"; db="suspend_test_$$"
q() { tr -d '\r' | docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d "$1" -v ON_ERROR_STOP=1 -q -t; }
trap 'echo "drop database if exists $db with (force);" | q postgres' EXIT
echo "create database $db;" | q postgres
{ cat "$here/fixtures.sql" "$here/live-functions.sql"; echo "revoke all on all functions in schema platform, sysadmin, access from public; revoke all on function public.platform_set_company_active(uuid, boolean, text), public.platform_lifecycle_set(uuid, text, text) from public; grant execute on function public.platform_set_company_active(uuid, boolean, text) to authenticated;
create trigger api_status_changed after update of is_active on public.tenants for each row when (new.is_active is distinct from old.is_active) execute function platform.api_status_changed();
insert into public.tenants (id, name, is_active) values ('00000000-0000-0000-0000-0000000002f1', 'Old', false), ('00000000-0000-0000-0000-0000000002f2', 'Old overdue', false);
insert into platform.company_lifecycle (tenant_id, state, next_step_at, reason, deletion_reason) values ('00000000-0000-0000-0000-0000000002f2', 'past_due', '2027-03-02', 'card', 'asked');
insert into platform.api_companies (tenant_id, suspended_by_key) values ('00000000-0000-0000-0000-0000000002f1', true);
create table public.was as select * from platform.company_lifecycle;"; } | q "$db" >/dev/null
q "$db" < "$here/before.sql"
[ -f "$sql/migrations/9440_suspend_locks.sql" ] || { echo "FAILED: no 9440 yet"; exit 1; }
load="load 'safeupdate';"
{ echo "$load"; cat "$sql/migrations/9440_suspend_locks.sql"; } | q "$db" >/dev/null
{ echo "$load"; cat "$sql/migrations/9440_suspend_locks.sql"; } | q "$db" >/dev/null; echo "ok  applies twice"
test "$(echo "select access.lifecycle_block('00000000-0000-0000-0000-0000000002f1', 'crm.edit') || (select count(*) from platform.company_lifecycle_events)" | q "$db" | tr -d ' \n')" = suspended2 || { echo "FAILED: a company marked before is not locked"; exit 1; }; echo "ok  a company marked before is locked now"
echo "select 1 / count(*) from platform.api_companies where suspended_by_key;" | q "$db" >/dev/null; echo "ok  a partner can still reopen what its key suspended before"
echo "insert into sysadmin.admins values ('00000000-0000-0000-0000-000000000009');" | q "$db"
{ echo "$load"; cat "$here/test.sql"; } | q "$db" 2>&1 | grep -v '^ *$'
{ echo "$load"; cat "$sql/rollback/9440_suspend_locks_down.sql"; } | q "$db" >/dev/null
echo "delete from sysadmin.admins where true;" | q "$db"
q "$db" < "$here/before.sql"; echo "select 1 / (case when (select count(*) from platform.company_lifecycle) = 1 and not exists (select * from public.was except select * from platform.company_lifecycle) and not exists (select 1 from public.tenants where is_active) then 1 else 0 end);" | q "$db" >/dev/null; echo "ok  undone, and companies locked by the change are exactly as they were"
{ echo "$load"; cat "$sql/migrations/9440_suspend_locks.sql"; } | q "$db" >/dev/null; echo "ALL PASSED"
