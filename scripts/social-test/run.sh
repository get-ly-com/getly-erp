#!/bin/sh
# Tests 9190 on the local flow-test database in one transaction that is always rolled back. Never the live database.
cd "$(dirname "$0")/../.."
C=${DB_CONTAINER:-supabase_db_getly-flowtest}
{ echo '\set ON_ERROR_STOP on'; echo 'begin;'; echo "set local lock_timeout = '10s';"
  # What the local copy is missing compared with live
  echo "create schema if not exists sysadmin; create table if not exists sysadmin.function_backups (migration text, fn text, def text);"
  echo "select vault.create_secret(repeat('k', 40), 'einvoice_server_key') where not exists (select 1 from vault.secrets where name = 'einvoice_server_key');"
  echo "do \$\$ begin if to_regprocedure('social.import_posts(uuid,jsonb)') is null then raise notice 'loading 4203'; end if; end \$\$;"
  docker exec $C psql -U postgres -Atqc "select to_regprocedure('social.import_posts(uuid,jsonb)') is null" | grep -q t && cat supabase/migrations/4203_social_networks.sql
  cat supabase/migrations/9190_social_suite.sql
  echo '-- safe to run twice'; cat supabase/migrations/9190_social_suite.sql
  cat scripts/social-test/test.sql
  echo "select case when ok then 'ok   ' else 'FAIL ' end || name || case when ok then '' else ' :: ' || coalesce(note, '') end from st.r order by n;"
  echo "select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from st.r;"
  echo 'rollback;'
  # The undo, after removing the accounts it asks to remove
  echo 'begin;'; echo "create schema if not exists sysadmin; create table if not exists sysadmin.function_backups (migration text, fn text, def text);"
  docker exec $C psql -U postgres -Atqc "select to_regprocedure('social.import_posts(uuid,jsonb)') is null" | grep -q t && cat supabase/migrations/4203_social_networks.sql
  cat supabase/migrations/9190_social_suite.sql supabase/rollback/9190_social_suite_down.sql
  echo "select case when to_regclass('social.feeds') is null and to_regprocedure('planning.social_srv_due(text,integer)') is not null and to_regprocedure('social.move_post(uuid,uuid,timestamptz)') is null then 'ok   undo' else 'FAIL undo' end;"
  echo 'rollback;'
} | tr -d '\r' | docker exec -i $C psql -U postgres -qAt 2>&1 | grep -E 'ok   |FAIL|passed|ERROR|LINE|CONTEXT|DETAIL'
