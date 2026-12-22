#!/usr/bin/env bash
# Applies 9070 to 9072, 9081 and 9082 to the throwaway container mcp-test-db and runs test.sql. Never point this at a live database.
set -euo pipefail
cd "$(dirname "$0")/../.."
run() { docker exec -i -e PGPASSWORD=postgres mcp-test-db psql -h 127.0.0.1 -U postgres -d mcp_test -q -At "$@"; }
run -v ON_ERROR_STOP=1 < supabase/rollback/9070_mcp_server_down.sql 2>&1 | { grep -vE "NOTICE|DETAIL|drop cascades" || true; }
for f in scripts/mcp-test/prereq.sql supabase/migrations/907{0,1,2}_mcp_*.sql supabase/migrations/908{1,2}_mcp_*.sql; do run -v ON_ERROR_STOP=1 --single-transaction < "$f"; done
run < scripts/mcp-test/test.sql > /tmp/mcp-test.out 2>&1
grep -E "ERROR|WARNING|FAILED|CONTEXT|passed" /tmp/mcp-test.out || true
