#!/bin/sh
# Tests 8790 on a throwaway local Postgres (never live). PSQL="psql -h 127.0.0.1 -p 55790 -U postgres"
set -e
cd "$(dirname "$0")/../.."
${PSQL:?set PSQL} -q -d postgres -c 'drop database if exists secure_test' -c 'create database secure_test'
R="$PSQL -q -At -v ON_ERROR_STOP=1 -d secure_test"
$R -f scripts/secure-test/prereq.sql
$R -f supabase/migrations/8790_secure_messages.sql >/dev/null
$R -f scripts/secure-test/test.sql | sed -n '/FAILED:/,$p'
sh scripts/secure-test/race.sh
$R -f supabase/rollback/8790_secure_messages_down.sql >/dev/null
$R -c "select 'left after rollback: ' || count(*) from pg_proc where proname ~ 'secure'"
