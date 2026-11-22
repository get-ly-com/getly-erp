# Applying database migrations safely

Every DDL change (CREATE/ALTER/DROP, CREATE OR REPLACE FUNCTION, GRANT/REVOKE) makes PostgREST reload its
schema cache. This database has 34 exposed schemas and about 5,500 functions, so the reload query is slow.
The `authenticator` role has `statement_timeout = 8s`; under load the reload query passes 8 seconds, is
cancelled, and PostgREST answers every API call with **503 PGRST002 "Could not query the database for the
schema cache. Retrying."** until a reload succeeds.

On 2026-11-20, seven migrations applied one after another (17:10–17:14 UTC) caused about five minutes of
503s for every user (600+ failed requests).

## Rules for every session

1. **One apply per change set.** Put everything for a feature in one migration file and apply it with a
   single `apply_migration` call. Never apply a series of small fixes one after another; batch them.
2. **Test before you apply.** Check logic in a `DO $$ ... RAISE EXCEPTION 'RESULT ...' $$` block through
   `execute_sql`. It rolls back, but note that DDL inside it can still trigger a reload, so keep test DDL
   to a minimum and prefer testing existing functions.
3. **Quiet hours for big batches.** Several migrations, or anything that rewrites many functions, goes in
   outside 07:00–19:00 in the main customer time zones, or in one batch at a time with a pause in between.
4. **Check after.** Run `select toStartOfMinute(timestamp) m, countIf(toInt32OrZero(log_attributes['response.status_code'])=503) e
   from logs where source='edge_logs' group by m order by m desc limit 10` in the Supabase logs, and wait for
   503s to stop before the next apply.
5. **New functions default to PUBLIC execute.** Always `REVOKE EXECUTE ... FROM PUBLIC, anon` and grant
   to `authenticated` (or the intended role). `sysadmin.role_tests_new_screens` (migration 821) checks the
   2026-11-20 functions; add new private functions to its list.

## Lasting fix (applied 2026-11-20 19:51 UTC)

Applied with the owner's go-ahead. Proof: the next reload logged "Schema cache queried in 8327.7 milliseconds" (over the old 8s limit) and loaded fine with zero 503s.

Give only the schema-cache login more time; API requests keep their own limits, because PostgREST applies
the `authenticated` (8s) and `anon` (3s) role settings per request:

```sql
ALTER ROLE authenticator SET statement_timeout = '60s';
NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';
```

Fewer exposed schemas or fewer functions also shortens the reload.
