#!/bin/sh
# Tests 9320 (on top of 8280 and 8990) on a throwaway local Postgres that it creates and removes. Never touches the live database.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55991}"; W=$(mktemp -d); D=$W/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
q() { PGCLIENTENCODING=UTF8 PGOPTIONS='-c client_min_messages=warning' "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -At -v ON_ERROR_STOP=1 "$@"; }
M=supabase/migrations/9320_portal_help.sql
q -f scripts/links-test/prereq.sql -f scripts/portal-help-test/prereq.sql -f supabase/migrations/8280_customer_portal.sql -f supabase/migrations/8990_company_links.sql -f $M -f $M -o /dev/null   # twice: safe to run again
OUT=$(q -f scripts/portal-help-test/test.sql) # not piped: a failed check must stop the script
case "$OUT" in *'all checks passed') echo 'all checks passed';; *) echo 'FAIL checks did not finish'; exit 1;; esac
q -f supabase/rollback/9320_portal_help_down.sql -o /dev/null
[ "$(q -c "select (select count(*) from pg_proc where proname ~ '^(portal_(visit|help|question|feedback|customer|note|reach)|cp_(count|areas|alert|answers_of|question_share))') + (select count(*) from pg_attribute where attname in ('portal_user', 'shared') and not attisdropped and attrelid in (select oid from pg_class where relname ~ '^cp_'))")" = 0 ] && echo 'undo leaves nothing: passed' || { echo 'FAIL undo'; exit 1; }
# 1 left: a removed person's vote stays in the totals, as it does before the undo
[ "$(q -c "select (select max(helpful + not_helpful) from crm.cp_articles) = 1 and (select menu = '{Invoices}' from crm.cp_settings where tenant_id = '00000000-0000-0000-0000-000000000001') and has_table_privilege('authenticated', 'crm.cp_events', 'select')")" = t ] && echo 'votes, menu and grants after undo: passed' || { echo 'FAIL votes, menu or grants after undo'; exit 1; }
[ "$(q -c "select set_config('t.uid', '00000000-0000-0000-0000-000000000010', false) is not null and jsonb_array_length(crm.cp_questions_list('00000000-0000-0000-0000-000000000001')) = 11")" = t ] && echo 'staff list works after undo: passed' || { echo 'FAIL list after undo'; exit 1; }
