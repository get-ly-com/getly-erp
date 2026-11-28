# Flow test (country × trade, A to Z)

Opens a brand-new company for each country × trade pair on a **local** copy of the database and walks it end to end:
sign up → country pack → trade pack → profile → customer → trade steps → tax invoice → books → payment → employee → pay run → salary file → trial balance → outsider blocked.
Every flow runs inside `BEGIN … ROLLBACK`, so nothing is kept. The runner refuses any database that has `supabase_migrations` (all live projects have it).

## One-time setup

```powershell
cd D:\getly-restore\flowtest-db
supabase start -x studio,mailpit,storage-api,realtime,edge-runtime,logflare,vector,imgproxy,postgres-meta,supavisor
```
Then load a dump of live (roles.sql, schema.sql, data.sql from `D:\getly-git-backups\db-<date>`) into `supabase_db_getly-flowtest` with psql, plus any unapplied migration you want to test (e.g. 1671).

## Run

```powershell
node scripts/flow-test/run.mjs --tier 0 --install   # UAE x commercial cleaning (reloads run_flow.sql)
node scripts/flow-test/run.mjs --tier 1 --workers 6 # every country x commercial cleaning
node scripts/flow-test/run.mjs --tier 2 --workers 6 # UAE x every trade
node scripts/flow-test/run.mjs --tier 3 --workers 6 # every country x one trade per pack
node scripts/flow-test/run.mjs --tier 4 --workers 8 # all 214 x 1,350 (~2-3 h)
node scripts/flow-test/run.mjs --country SA,GB --pack cleaning_facility
```
Results go to `scripts/flow-test/results/<name>.html` (failures grouped by cause plus a step grid) and `.json`.

## Adding a trade's own steps

Most trades only run the shared spine today. Add pack-specific steps in `flowtest.trade_steps` in `run_flow.sql` (cleaning_facility is the example: weekday visits, dispatch board time zone).
