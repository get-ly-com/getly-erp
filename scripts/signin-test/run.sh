#!/bin/sh
# Tests 8765-8767 on a throwaway local Postgres that it creates and removes. Never touches the live database.
set -e
cd "$(dirname "$0")/../.."
B="${PGBIN:-/c/Program Files/PostgreSQL/18/bin}"; P=55467; D=$(mktemp -d)/pg
"$B/initdb" -D "$D" -U postgres -A trust -E UTF8 --no-locale -N >/dev/null
"$B/pg_ctl" -D "$D" -o "-p $P -h 127.0.0.1 -F" -l "$D.log" -w start >/dev/null
trap '"$B/pg_ctl" -D "$D" -m immediate stop >/dev/null; rm -rf "$D" "$D.log"' EXIT
q() { "$B/psql" -h 127.0.0.1 -p $P -U postgres -q -v ON_ERROR_STOP=1 "$@"; }
M=supabase/migrations
q -f scripts/signin-test/stubs.sql -f $M/8765_login_speed_bump.sql -f $M/8766_signin_protection.sql -f $M/8767_signin_expiry_emails_alerts.sql -o /dev/null
q -f $M/8766_signin_protection.sql -f $M/8767_signin_expiry_emails_alerts.sql -o /dev/null 2>/dev/null   # safe to run twice
q -f scripts/signin-test/test.sql | grep -E 'FAIL|passed'

# two lockouts at the same moment from different addresses: the second must wait and count both
q -c "truncate net.sent, security.login_locks, security.signin_alerts" -c "select public.signin_alerts_save(t.u('1'),2,false,null,null) from (select t.me('a')) x" -o /dev/null
q -c "begin; insert into security.login_locks (email,ip,user_id,tries,ends_at) values ('c@x.com','10.0.0.1',t.u('c'),5,now()+interval '1 hour'); select pg_sleep(1.5); commit" -o /dev/null &
sleep 0.5
q -c "insert into security.login_locks (email,ip,user_id,tries,ends_at) values ('c@x.com','10.0.0.2',t.u('c'),5,now()+interval '1 hour')" -o /dev/null
wait $!
[ "$(q -At -c 'select count(*) from net.sent')" = 1 ] && echo " overlapping lockouts: passed" || echo " FAIL overlapping lockouts"

# undo, then apply again: a blocked person gets their membership back, nothing is left behind
q -c "select public.signin_block_add(t.u('1'),'person',null,t.u('c'),'undo test',null) from (select t.me('a')) x" -o /dev/null
q -f supabase/rollback/8766_8767_signin_protection_down.sql -o /dev/null 2>/dev/null
U=$(q -At -c "select access.base_role(t.u('1'),t.u('c')) is not null and access.signin_ok(t.u('1')) and to_regclass('access.blocks') is null and not exists (select 1 from pg_proc where proname like 'signin\_%' and pronamespace='public'::regnamespace) and not exists (select 1 from cron.job where jobname like 'signin-%')")
q -f $M/8766_signin_protection.sql -f $M/8767_signin_expiry_emails_alerts.sql -o /dev/null 2>/dev/null
[ "$U" = t ] && echo " undo and apply again: passed" || echo " FAIL undo"
