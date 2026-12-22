#!/bin/sh
# Tests 8780 on the local flowtest DB in one transaction that is rolled back. Never point it at live.
export MSYS_NO_PATHCONV=1
D=supabase_db_getly-flowtest
docker exec $D mkdir -p /tmp/8780
docker exec -i $D sh -c 'cat > /tmp/8780/8780_prereq.sql' < scripts/plan-test/8780_prereq.sql
docker exec -i $D sh -c 'cat > /tmp/8780/8780_test.sql' < scripts/plan-test/8780_test.sql
docker exec -i $D sh -c 'cat > /tmp/8780/8780.sql' < supabase/migrations/8780_crm_free_two_trials.sql
[ -f supabase/rollback/8780_crm_free_two_trials_down.sql ] && docker exec -i $D sh -c 'cat > /tmp/8780/down.sql' < supabase/rollback/8780_crm_free_two_trials_down.sql
docker exec $D psql -U postgres -q $1 $2 -f /tmp/8780/8780_test.sql
