#!/usr/bin/env bash
# Runs the 9360 database test in one transaction that rolls back, then the 8905 test on top of 9360, then the undo.
# One after the other: they change the same tables, so they would only wait for each other.
# Usage: scripts/test-9360.sh [container]
cd "$(dirname "$0")/.." || exit 1
DB=${1:-supabase_db_getly-localtest}
run() {
  docker exec -i "$DB" psql -q -U postgres -v ON_ERROR_STOP=1 2>&1 | grep -E 'PASS|ERROR|CONTEXT|line'
}
base() {
  echo "begin; set local statement_timeout = '50s'; set local lock_timeout = '30s';"
  cat supabase/migrations/8900_sales_targets.sql
  sed '/^select cron.schedule/,$d' supabase/migrations/6390_commission_check.sql
}
lines="select l.user_id, l.source, l.ref, l.happened_on, l.item, l.kind, l.sale, l.rate_pct, l.commission from (select distinct tenant_id from hr.commission_rules) t cross join lateral hr.commission_lines(t.tenant_id, '2020-01-01', '2030-01-01') l"
new() {
  base
  cat supabase/migrations/8905_sales_commission.sql
  echo "create temp table before_9360 as $lines;"
  cat supabase/migrations/9360_commission_ways_to_pay.sql
}
echo "--- 9360"
(new; cat supabase/tests/9360_commission_ways_to_pay_test.sql; echo 'rollback;') | run
echo "--- 8905 on top of 9360"
(new; echo "create temp table before_fn as $lines;"
 sed 's/select l\.\* from (select distinct/select l.user_id, l.source, l.ref, l.happened_on, l.item, l.kind, l.sale, l.rate_pct, l.commission from (select distinct/' supabase/tests/8905_sales_commission_test.sql
 echo 'rollback;') | run
echo "--- undo"
fns="select p.oid::regprocedure::text fn, md5(replace(p.prosrc, chr(13), '')) src, p.proacl::text acl from pg_proc p join pg_namespace n on n.oid = p.pronamespace where (n.nspname = 'hr' and p.proname ~ 'commission') or p.proname = 'cc_rows'"
(base; cat supabase/migrations/8905_sales_commission.sql; echo "create temp table fns as $fns;"
 cat supabase/migrations/9360_commission_ways_to_pay.sql supabase/rollback/9360_commission_ways_to_pay_down.sql
 echo "do \$\$ begin assert not exists ((select * from fns except $fns) union all ($fns except select * from fns)), 'undo differs'; raise notice 'PASS undo puts every function back'; end \$\$;"
 cat supabase/migrations/9360_commission_ways_to_pay.sql
 echo "do \$\$ begin raise notice 'PASS can be applied again'; end \$\$; rollback;") | run
