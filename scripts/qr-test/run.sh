#!/bin/sh
# Tests 8920 on a throwaway local Postgres that it creates and removes. Never touches the live database.
# The attendance table and functions are the real ones, taken from the migrations that made them.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55943}"; W=$(mktemp -d); D=$W/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
q() { "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -At -v ON_ERROR_STOP=1 "$@"; }
S=supabase-migration-044-hr-attendance-expenses.sql; OWN=supabase-migration-044a-hr-staff-own-claims.sql
{ sed -n '/^CREATE TABLE hr.attendance (/,/^);/p;/^CREATE UNIQUE INDEX uq_hr_attendance_open/p' $S
  for f in valid_tz my_employee decides_for clock_toggle clock; do sed -nE "/^CREATE (OR REPLACE )?FUNCTION hr\.$f\(/,/^\\\$\\\$;/p" $S; done
  for f in save_attendance delete_attendance; do sed -nE "/^CREATE (OR REPLACE )?FUNCTION hr\.$f\(/,/^\\\$\\\$;/p" $OWN; done; } | tr -d '\r' > "$W/real.sql"
M=supabase/migrations/8920_qr_attendance.sql
q -f scripts/qr-test/prereq.sql -f "$W/real.sql" -f $M -o /dev/null
q -c 'delete from cron.job' -f $M -o /dev/null 2>/dev/null   # safe to run twice
q -f scripts/qr-test/test.sql | grep -E 'FAIL|passed' || { echo 'no results'; exit 1; }

# Two people scan the same code at the same moment: one gets in, the other is told to scan again
T=$(q -c "select t.fresh_token()" | tail -1)
for u in ann bob; do q -c "select t.as_user('$u'); select 'race:' || (hr.qr_scan(t.co(), '$T') ->> 'ok')" | grep race > "$W/$u" & done; wait
[ "$(cat "$W/ann" "$W/bob" | sort | tr '\n' ' ')" = "race:false race:true " ] && echo "same code, two people at once: passed" || { echo "FAIL race: $(cat "$W/ann" "$W/bob")"; }

q -f supabase/rollback/8920_qr_attendance_down.sql -o /dev/null
[ "$(q -c "select count(*) from pg_proc where proname ~ '^qr_' or prosrc ~ 'qr_only'")" = 0 ] && echo "rollback leaves nothing: passed" || echo "FAIL rollback"
