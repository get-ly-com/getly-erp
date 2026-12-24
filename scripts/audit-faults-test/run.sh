#!/usr/bin/env bash
# Tests 9430 on a throwaway database. Usage: bash scripts/audit-faults-test/run.sh <container with a Supabase Postgres>
# Makes its own database in that container and removes only that one at the end.
set -euo pipefail
c="${1:?name the test container}"; here="$(cd "$(dirname "$0")" && pwd)"; sql="$here/../../supabase"; db="audit_faults_$$"
q() { docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d "$1" -v ON_ERROR_STOP=1 -q -t; }
trap 'echo "drop database if exists $db with (force);" | q postgres' EXIT
echo "create database $db;" | q postgres
{ echo "create schema if not exists auth; create schema if not exists storage; create schema if not exists extensions; create extension if not exists pgcrypto with schema extensions;"; cat "$here/fixtures.sql"; } | q "$db" >/dev/null
q "$db" < "$here/before.sql"
q "$db" < "$sql/migrations/9430_audit_faults.sql" >/dev/null
q "$db" < "$sql/migrations/9430_audit_faults.sql" >/dev/null; echo "ok  applies twice"
q "$db" < "$here/test.sql"
if q "$db" < "$sql/rollback/9430_audit_faults_down.sql" >/dev/null 2>&1; then echo "FAILED: undo dropped saved work"; exit 1; fi; echo "ok  undo refuses to lose work"
echo "delete from projects.baselines; delete from projects.task_estimates; update projects.tasks set parent_task_id = null; update hr.okr_objectives set closed = false;" | q "$db"
q "$db" < "$sql/rollback/9430_audit_faults_down.sql" >/dev/null
q "$db" < "$here/before.sql"; echo "ok  undone"
q "$db" < "$sql/migrations/9430_audit_faults.sql" >/dev/null; echo "ALL PASSED"
