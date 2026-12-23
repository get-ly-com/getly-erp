#!/bin/sh
# Tests 9350 on the local flowtest DB in one transaction that is rolled back. Never point it at live.
set -e
cd "$(dirname "$0")/../.."
T=scripts/team-approvals-test
{ cat $T/setup.sql supabase/migrations/9280_morning_email_for_everyone.sql $T/before.sql supabase/migrations/9350_team_approvals_for_line_managers.sql \
    $T/test.sql supabase/rollback/9350_team_approvals_for_line_managers_down.sql $T/after.sql; } | tr -d '\r' \
  | docker exec -i supabase_db_getly-flowtest psql -U postgres -q -At -v ON_ERROR_STOP=1 | grep -E '^(ok|FAIL) |passed'
