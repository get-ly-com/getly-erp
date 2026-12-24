#!/usr/bin/env bash
# Tests 9460 against the live payroll rules, on a local test database. Everything is rolled back.
# Snapshot (read only): npx supabase db query --remote=<ref> --read-only -o json -f scripts/tax-2027-test/snapshot.sql > snap.json
# Usage: bash scripts/tax-2027-test/run.sh <container with a full local copy> <snap.json>
set -euo pipefail
c="${1:?name the test container}"; snap="${2:?path of snap.json}"
here="$(cd "$(dirname "$0")" && pwd)"; sql="$here/../../supabase"; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
python "$here/sync.py" "$snap" "$tmp/sync.sql"
up="$sql/migrations/9460_tax_tables_2027.sql"; down="$sql/rollback/9460_tax_tables_2027_down.sql"
body() { grep -v -i -x -E '(begin|commit);[[:space:]]*' "$1"; }
q() { tr -d '\r' | docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d postgres -v ON_ERROR_STOP=1 -q -t 2>&1 | grep -v '^ *$'; }
{ cat "$tmp/sync.sql" "$here/before.sql"; echo "load 'safeupdate';"; [ -f "$up" ] && { body "$up"; body "$up"; }; cat "$here/test.sql"; echo 'rollback;'; } | q
{ cat "$tmp/sync.sql" "$here/before.sql"; echo "load 'safeupdate';
create temp table was as select (select jsonb_agg(to_jsonb(t) - 'updated_at' order by country) from hr.income_tax_tables t) a, (select jsonb_agg(params order by id) from hr.rule_packs) p, md5(pg_get_functiondef('hr.promote_tax_tables'::regproc)) f, md5(pg_get_functiondef('sysadmin.tax_table_status'::regproc)) g, (select jsonb_agg(to_jsonb(n) - 'created_at' order by country) from hr.income_tax_next n) b,
  md5(pg_get_functiondef('hr.apply_tax_options'::regproc)) c, md5(pg_get_functiondef('sysadmin.payroll_tests'::regproc)) d;"; body "$up"; body "$down"
echo "select case when w = n then 'ok  undone exactly' else 'FAILED: the undo leaves something behind' end from (select to_jsonb(was) w, jsonb_build_object(
  'a', (select jsonb_agg(to_jsonb(t) - 'updated_at' order by country) from hr.income_tax_tables t), 'p', (select jsonb_agg(params order by id) from hr.rule_packs), 'f', md5(pg_get_functiondef('hr.promote_tax_tables'::regproc)), 'g', md5(pg_get_functiondef('sysadmin.tax_table_status'::regproc)), 'b', (select jsonb_agg(to_jsonb(n) - 'created_at' order by country) from hr.income_tax_next n),
  'c', md5(pg_get_functiondef('hr.apply_tax_options'::regproc)), 'd', md5(pg_get_functiondef('sysadmin.payroll_tests'::regproc))) n from was) x; rollback;"; } | q
