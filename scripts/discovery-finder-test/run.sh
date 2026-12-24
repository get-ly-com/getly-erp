#!/usr/bin/env bash
# Tests 9480 on a throwaway database. Usage: bash scripts/discovery-finder-test/run.sh <container with Postgres>
# Makes its own database in that container and removes only that one at the end.
set -euo pipefail
c="${1:?name the test container}"; here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."; db="discovery_finder_$$"
q() { docker exec -i "$c" psql -U supabase_admin -h 127.0.0.1 -d "$1" -v ON_ERROR_STOP=1 -q -t -A; }
trap 'echo "drop database if exists $db with (force);" | q postgres' EXIT
# The research tables, budget and save functions as they are live, up to the nightly job
base() { sed '/^-- -* server (nightly)/,$d' "$root/supabase-migration-151-discovery-agent.sql"; }
newer() { sed '/^-- add_to_crm/,$d; /^CREATE OR REPLACE FUNCTION discovery.add_to_crm/,$d' "$root/supabase-migration-291-discovery-company-contacts.sql"; sed '/^-- Registry evidence/,$d' "$root/supabase-migration-292-discovery-new-companies.sql"; }
up="$root/supabase/migrations/9480_discovery_finder.sql"; down="$root/supabase/rollback/9480_discovery_finder_down.sql"
{ echo "create database $db template template0;"; echo "\\connect $db"; echo "set client_min_messages = warning;"; cat "$here/fixtures.sql"; base
  newer; cat "$up"; echo "\\echo ok  applies"; cat "$down" "$up"; echo "\\echo ok  undone and applied again"
  echo "set client_min_messages = notice;"; cat "$here/test.sql"; echo "\\echo ALL PASSED"; } | q postgres 2>&1 | grep -v '^$'
