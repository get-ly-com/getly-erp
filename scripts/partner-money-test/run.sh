#!/usr/bin/env bash
# Tests 9470 (money) or 9510 (start) on a throwaway database, on top of the real plan billing and distribution migrations.
# Usage: bash scripts/partner-money-test/run.sh <container with Postgres> [money|start]
# Makes its own database in that container and removes only that one at the end.
set -euo pipefail
c="${1:?name the test container}"; what="${2:-money}"; here="$(cd "$(dirname "$0")" && pwd)"; sql="$here/../../supabase"; m="$sql/migrations"; db="partner_money_$$"
q() { docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d "$1" -v ON_ERROR_STOP=1 -q -t; }
trap 'echo "drop database if exists $db with (force);" | q postgres' EXIT
case "$what" in
  money) base=(); up="$m/9470_partner_money.sql"; down="$sql/rollback/9470_partner_money_down.sql"; test="$here/test.sql" ;;
  start) base=("$m/9470_partner_money.sql"); up="$m/9510_partner_start.sql"; down="$sql/rollback/9510_partner_start_down.sql"; test="$here/start.sql" ;;
  *) echo "money or start?" >&2; exit 2 ;;
esac
{ echo "create database $db template template0;"; echo "\\connect $db"; echo "\\o /dev/null"
  cat "$here/fixtures.sql" "$m/6828_plan_billing.sql" "$m/6829_plan_billing_hardening.sql" "$m/6831_plan_billing_record_no_admin_log.sql" "$m/9500_plan_refunds_credits_codes.sql" \
    "$m"/69{00,10,25,35,45,55,65,95}_distribution_*.sql "${base[@]}"
  echo "load 'safeupdate';"   # as on live: no update or delete without a where
  cat "$up"; echo "\\echo ok  applies"
  cat "$down" "$up"; echo "\\echo ok  undone and applied again"
  cat "$test"; echo "\\echo ALL PASSED"; } | q postgres 2>&1
