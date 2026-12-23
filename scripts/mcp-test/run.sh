#!/usr/bin/env bash
# Applies 9070 to 9072, 9081, 9082 and 9083 to the throwaway container mcp-test-db and runs test.sql. Never point this at a live database.
set -euo pipefail
cd "$(dirname "$0")/../.."
run() { docker exec -i -e PGPASSWORD=postgres mcp-test-db psql -h 127.0.0.1 -U postgres -d mcp_test -q -At "$@"; }
run -v ON_ERROR_STOP=1 < supabase/rollback/9070_mcp_server_down.sql 2>&1 | { grep -vE "NOTICE|DETAIL|drop cascades" || true; }
for f in scripts/mcp-test/prereq.sql supabase/migrations/907{0,1,2}_mcp_*.sql supabase/migrations/908{1,2,3}_mcp_*.sql; do run -v ON_ERROR_STOP=1 --single-transaction < "$f"; done
run < scripts/mcp-test/test.sql > /tmp/mcp-test.out 2>&1
grep -E "ERROR|WARNING|FAILED|CONTEXT|passed" /tmp/mcp-test.out || true

# The same change from two connections to the database at the same moment, in both ways of saving
fails=0
if grep -qE "ERROR|FAILED" /tmp/mcp-test.out || ! grep -q " passed, 0 failed" /tmp/mcp-test.out; then fails=1; fi
for mode in approve direct; do
  run -c "update mcp.settings set write_mode = '$mode' where tenant_id = t.g('A')::uuid; delete from mcp.hits; delete from mcp.calls; update mcp.connections set last_used_at = now()"
  ask="select t.call(t.g('annw'), 'create_lead', '{\"name\":\"Together $mode\",\"email\":\"both@a.invalid\"}')"
  run -c "begin" -c "$ask" -c "select pg_sleep(3)" -c "commit" > /tmp/mcp-one.out 2>&1 &
  sleep 1
  run -c "$ask" > /tmp/mcp-two.out 2>&1
  wait
  asked=$(run -c "select count(*) from mcp.requests where args ->> 'name' = 'Together $mode'")
  waited=$(run -c "select coalesce((select ms from mcp.calls order by id desc limit 1), 0)")   # proves the second one really had to wait for the first
  if [ "$asked" = 1 ] && [ "$waited" -gt 500 ] && grep -q '"again": true' /tmp/mcp-two.out && ! grep -q '"again"' /tmp/mcp-one.out; then echo "ok: two at once, $mode"; else echo "FAILED: two at once, $mode ($asked saved or waiting, waited $waited ms)"; cat /tmp/mcp-one.out /tmp/mcp-two.out; fails=1; fi
done
exit $fails
