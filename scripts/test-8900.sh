#!/usr/bin/env bash
# Runs the 8900 database test in one transaction that rolls back. Usage: scripts/test-8900.sh [container] [red]
cd "$(dirname "$0")/.." || exit 1
DB=${1:-supabase_db_getly-localtest}
(echo "begin; set local statement_timeout = '50s'; set local lock_timeout = '3s';"; [ "$2" = red ] || cat supabase/migrations/8900_sales_targets.sql; cat supabase/tests/8900_sales_targets_test.sql; echo 'rollback;') \
  | docker exec -i "$DB" psql -q -U postgres -v ON_ERROR_STOP=1 2>&1 | grep -E 'PASS|ERROR|CONTEXT|line' 
