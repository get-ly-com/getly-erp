#!/bin/sh
# Tests 9210 on a throwaway local Postgres that it creates and removes. Never touches the live database.
# The recruitment tables and functions are the real ones, taken from the migration that made them.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P="${PGTESTPORT:-55961}"; W=$(mktemp -d); D=$W/pg
if [ -n "$PGTESTREUSE" ]; then   # a local test server that is already running on PGTESTPORT: use a new database on it (saves the slow setup)
  DB="cand_$$"; "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -c "create database $DB"
  trap '"$B/psql" -h 127.0.0.1 -p $P -U postgres -q -c "drop database $DB with (force)"; rm -rf "$W"' EXIT
else
  DB=postgres; "$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
  "$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$W/log" -w start >/dev/null || { cat "$W/log"; exit 1; }
  trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$W"' EXIT
fi
q() { "$B/psql" -h 127.0.0.1 -p $P -U postgres -d $DB -q -At -v ON_ERROR_STOP=1 "$@"; }
S=supabase-migration-066-people.sql
{ for t in careers jobs applicants applicant_notes interviews scorecards offer_templates offers; do sed -n "/^CREATE TABLE hr\.$t (/,/^);/p" $S; done
  sed -n '/^CREATE UNIQUE INDEX uq_hr_applicants_email/p' $S
  for f in hr.can_see_job hr.require_applicant hr.require_recruiter hr.applicant_log hr.alert_recruiters hr.applicant_card hr.stage_word hr.default_offer_text \
    hr.fill_letter hr.move_applicant hr.schedule_interview hr.set_interview_status hr.make_offer hr.set_offer_status workforce.careers_apply; do
    sed -n "/^CREATE FUNCTION $f(/,/^\\\$\\\$;/p" $S; done; } | tr -d '\r' > "$W/real.sql"
q -c 'set check_function_bodies = off' -f scripts/candidate-test/prereq.sql -f "$W/real.sql" -f supabase/migrations/9210_candidate_updates.sql -o /dev/null
q -f scripts/candidate-test/test.sql | grep -E 'FAIL|passed' || { echo 'no results'; exit 1; }

# Accept and decline at the same moment: only one counts
T=$(q -c "select t.open_offer()" | tail -1); O=$(q -c "select id from hr.offers where status = 'sent' order by created_at desc limit 1")
for a in true false; do q -c "select 'ok' from public.candidate_answer_offer('$T', '$O', $a, 'Ann Lee')" > "$W/$a" 2>/dev/null & done; wait || true
[ "$(cat "$W/true" "$W/false" | grep -c ok)" = 1 ] && echo "accept and decline at once: passed" || echo "FAIL race"

# The team withdraws the offer while the candidate answers it: whoever is second gets a clear answer, never a deadlock
q -c "delete from hr.applicants where email = 'race@x.com'"; T=$(q -c "select t.open_offer()" | tail -1); O=$(q -c "select id from hr.offers where status = 'sent' order by created_at desc limit 1")
q -c "begin; select t.be('owner'); update hr.offers set status = 'withdrawn' where id = '$O'; select pg_sleep(3); select hr.applicant_log(a, 'Offer withdrawn') from hr.applicants a where email = 'race@x.com'; commit; select 'team ok'" > "$W/team" 2>&1 &
sleep 1; q -c "select public.candidate_answer_offer('$T', '$O', true, 'Ann Lee')" > "$W/cand" 2>&1 || true; wait
grep -q 'team ok' "$W/team" && grep -q 'no longer open' "$W/cand" && echo "withdrawn while answering: passed" || { echo "FAIL withdraw race"; cat "$W/team" "$W/cand"; }

q -f supabase/rollback/9210_candidate_updates_down.sql -o /dev/null
[ "$(q -c "select (select count(*) from pg_proc where proname ~ '^candidate_') + (select count(*) from pg_class where relname ~ '^candidate_') + (select count(*) from pg_trigger where tgname ~ '^candidate_')")" = 0 ] \
  && echo "rollback leaves nothing: passed" || echo "FAIL rollback"
