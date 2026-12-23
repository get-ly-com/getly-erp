#!/usr/bin/env bash
# Runs the 8905 database test in one transaction that rolls back.
# Usage: scripts/test-8905.sh [container] [file with 4104, if the database lacks one-off pay runs]
cd "$(dirname "$0")/.." || exit 1
DB=${1:-supabase_db_getly-localtest}
(echo "begin; set local statement_timeout = '50s'; set local lock_timeout = '3s';"
 cat supabase/migrations/8900_sales_targets.sql ${2:+"$2"}
 echo "create temp table before_fn as select l.* from (select distinct tenant_id from hr.commission_rules) t cross join lateral hr.commission_lines(t.tenant_id, '2020-01-01', '2030-01-01') l;"
 # The commission check, without its monthly job
 sed '/^select cron.schedule/,$d' supabase/migrations/6390_commission_check.sql
 cat supabase/migrations/8905_sales_commission.sql supabase/tests/8905_sales_commission_test.sql
 echo 'rollback;') \
  | docker exec -i "$DB" psql -q -U postgres -v ON_ERROR_STOP=1 2>&1 | grep -E 'PASS|ERROR|CONTEXT|line'
