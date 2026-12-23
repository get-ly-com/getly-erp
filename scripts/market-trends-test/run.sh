#!/usr/bin/env bash
# Tests 9450 and 9451 on a throwaway database. Usage: bash scripts/market-trends-test/run.sh <container with Postgres>
# Makes its own database in that container and removes only that one at the end.
set -euo pipefail
c="${1:?name the test container}"; here="$(cd "$(dirname "$0")" && pwd)"; sql="$here/../../supabase"; db="market_trends_$$"
q() { docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d "$1" -v ON_ERROR_STOP=1 -q -t; }
trap 'echo "drop database if exists $db with (force);" | q postgres' EXIT
up="$sql/migrations/9450_market_trends.sql"; fast="$sql/migrations/9451_market_trends_speed.sql"
{ echo "create database $db template template0;"; echo "\\connect $db"; echo "\\o /dev/null"
  cat "$here/fixtures.sql" "$up" "$fast"; echo "\\echo ok  applies"
  cat "$here/test.sql" "$sql/rollback/9451_market_trends_speed_down.sql" "$sql/rollback/9450_market_trends_down.sql"; echo "\\echo ok  undone"
  cat "$up" "$fast"; echo "\\echo ALL PASSED"; } | q postgres 2>&1
