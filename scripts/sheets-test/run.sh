#!/bin/sh
# Tests 8980 on a throwaway local Postgres that it creates and removes. Never touches the live database.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55980}"; W=$(mktemp -d); D=$W/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
q() { PGCLIENTENCODING=UTF8 PGOPTIONS='-c client_min_messages=warning' "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -At -v ON_ERROR_STOP=1 "$@"; }
M=supabase/migrations/8980_spreadsheets.sql
q -f scripts/sheets-test/prereq.sql -f $M -f $M -o /dev/null   # twice: safe to run again
q -f scripts/sheets-test/test.sql | grep -E 'FAIL|passed' || { echo 'no results'; exit 1; }

# Two people save over the same version at the same moment: exactly one wins
S=$(q -c "select t.g('s')"); V=$(q -c "select version from docs.sheets")
for n in 1 2 3 4; do q -c "select t.me('ann')" -c "select 'save:' || (docs.sheet_save(t.co(), '$S', $V, '[{\"name\":\"n$n\"}]') ->> 'ok')" | grep save: > "$W/s$n" & done; wait
[ "$(cat "$W"/s? | grep -c true)" = 1 ] && echo 'four saves at once, one wins: passed' || { echo 'FAIL race'; cat "$W"/s?; }

q -f supabase/rollback/8980_spreadsheets_down.sql -o /dev/null
[ "$(q -c "select (select count(*) from pg_proc where proname ~ '^(sheet_|portal_sheet)') + (select count(*) from pg_class where relname ~ '^sheet')")" = 0 ] && echo 'undo leaves nothing: passed' || echo 'FAIL undo'
