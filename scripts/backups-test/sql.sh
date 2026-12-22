#!/bin/sh
# Runs SQL files, one after the other in one session, on the local test database.
# Usage: sh scripts/backups-test/sql.sh file.sql [more.sql]
# When this is stopped early, its database session is ended too: left alone it would go on and block the next run.
name="backups-test-$$"
db() { docker exec -i -e PGAPPNAME="$1" -e PGOPTIONS='-c statement_timeout=60s' supabase_db_getly-localtest psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q "$2" "$3"; }
trap 'echo "select pg_terminate_backend(pid) from pg_stat_activity where application_name = '"'$name'"'" | db cleanup -o /dev/null; exit 130' INT TERM
cat "$@" | db "$name" -f - &
wait $!
