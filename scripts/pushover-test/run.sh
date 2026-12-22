#!/bin/sh
# Tests 8930 on a throwaway local Postgres that it creates and removes. Never touches the live database.
# The event log, change events and workflow engine are the real ones, taken from the migrations that made them.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55947}"; W=$(mktemp -d); D=$W/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
q() { PGCLIENTENCODING=UTF8 "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -At -v ON_ERROR_STOP=1 "$@"; }
S=supabase-migration-161-m7-connected.sql
{ sed -n '/^CREATE TABLE IF NOT EXISTS core.events (/,/^);/p' $S
  for f in emit next_version ev_quotes ev_invoices ev_payments; do sed -nE "/^CREATE OR REPLACE FUNCTION core\.$f\(/,/^\\\$\\\$;/p" $S; done
  grep -E '^CREATE TRIGGER zzzz_core_events .* ON (crm.quotes|accounting.invoices|accounting.payments) ' $S; } | tr -d '\r' > "$W/real.sql"
M=supabase/migrations/8930_pushover_alerts.sql
q -f scripts/pushover-test/prereq.sql -f "$W/real.sql" -f supabase/migrations/8500_event_coverage.sql -f supabase/migrations/8504_event_loop_breaker.sql \
  -f supabase-migration-1153-workflows.sql -f supabase/migrations/1637_workflow_versions.sql -o /dev/null 2>"$W/err" || { cat "$W/err"; exit 1; }
defs() { q -c "select string_agg(pg_get_functiondef(p.oid), '' order by p.oid::regprocedure::text) from pg_proc p where p.pronamespace = 'core'::regnamespace and p.proname in ('emit_inserted_rows','emit_updated_rows','wants_entity_events','anyone_wants_entity_events','wf_on_event','workflow_save','workflow_test_run')" | md5sum; }
BEFORE=$(defs)
q -f $M -o /dev/null; ONCE=$(defs); q -f $M -o /dev/null 2>/dev/null
[ "$ONCE" = "$(defs)" ] && [ "$ONCE" != "$BEFORE" ] && echo "safe to run twice: passed" || echo "FAIL run twice"
q -f scripts/pushover-test/test.sql | grep -E 'FAIL|passed' || { echo 'no results'; exit 1; }
q -f supabase/rollback/8930_pushover_alerts_down.sql -o /dev/null
LEFT=$(q -c "select (select count(*) from pg_proc where pronamespace <> 't'::regnamespace and (proname ~ 'pushover' or prosrc ~* 'pushover')) + (select count(*) from pg_class where relname ~ 'pushover') + (select count(*) from vault.secrets where name ~ 'pushover')")
[ "$(defs)" = "$BEFORE" ] && [ "$LEFT" = 0 ] && echo "rollback puts everything back exactly: passed" || echo "FAIL rollback: $LEFT left, functions $([ "$(defs)" = "$BEFORE" ] && echo same || echo changed)"
