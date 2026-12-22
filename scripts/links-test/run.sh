#!/bin/sh
# Tests 8990 (on top of 8280) on a throwaway local Postgres that it creates and removes. Never touches the live database.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55990}"; W=$(mktemp -d); D=$W/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
q() { PGCLIENTENCODING=UTF8 PGOPTIONS='-c client_min_messages=warning' "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -At -v ON_ERROR_STOP=1 "$@"; }
M=supabase/migrations/8990_company_links.sql
q -f scripts/links-test/prereq.sql -f supabase/migrations/8280_customer_portal.sql -f $M -f $M -o /dev/null   # twice: safe to run again
q -f scripts/links-test/test.sql -o /dev/null
[ "$(q -c "set t.uid = '00000000-0000-0000-0000-000000000014'" -c "select x ->> 'got' || ' ' || (x ->> 'why') from jsonb_array_elements(crm.cp_report('00000000-0000-0000-0000-000000000002', 30) -> 'parts') x where x ->> 'part' = 'Ready for phones'")" = '20 2 of 2 phone checks pass.' ] && echo 'standard look gets full phone marks: passed' || { echo 'FAIL phone score'; exit 1; }
q -f supabase/rollback/8990_company_links_down.sql -o /dev/null
[ "$(q -c "select (select count(*) from pg_proc where proname ~ '^(company_link|links_|link_|portal_look|cp_tabs)') + (select count(*) from pg_class where relname ~ '^company_links')")" = 0 ] && echo 'undo leaves nothing: passed' || { echo 'FAIL undo'; exit 1; }
q -f supabase/rollback/8280_customer_portal_down.sql -o /dev/null && echo '8280 undo after it: passed'
