#!/bin/sh
# Tests 9280 on the local flowtest DB in one transaction that is rolled back. Never point it at live.
set -e
cd "$(dirname "$0")/../.."
D=supabase_db_getly-flowtest
{ cat scripts/morning-test/setup.sql supabase/migrations/9280_morning_email_for_everyone.sql scripts/morning-test/test.sql \
    supabase/rollback/9280_morning_email_for_everyone_down.sql scripts/morning-test/after.sql; } | tr -d '\r' \
  | docker exec -i $D psql -U postgres -q -At -v ON_ERROR_STOP=1 | grep -E '^(ok|FAIL) |passed'
