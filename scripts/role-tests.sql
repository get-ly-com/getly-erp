-- Role access tests: does each kind of user get exactly what they should, and nothing more?
-- Run as postgres / service role (Supabase SQL editor or psql):
--   psql "$DATABASE_URL" -f scripts/role-tests.sql
-- Every test change is rolled back. The result says how many passed and lists every failed check.
--
-- Covered:
--   SuperAdmin  platform actions need a platform admin AND a two-factor sign-in; anon is refused
--   Company     owner can do everything in their own company, nothing in another company
--   Employee    viewer can view but not create, approve or manage access; sees only own company rows
--   Staff self  My Work returns only the person's own HR items; strangers get nothing
--   Customer    sees and answers only their own quotes, once; can't use supplier views
--   Supplier    confirms only their own approved orders, no past dates; can't read customer quotes
--   Records     industry screens follow per-screen rules (rec_<code>.<action>) and the records module

-- The suite now lives in the database (migration 486, sysadmin.role_tests_body) so it runs before every
-- deploy (node scripts/deploy.mjs) and every hour. Run it now and see the result:
SELECT sysadmin.run_role_tests('manual');
-- Recent runs:
SELECT at, ok, passed, failed, source FROM sysadmin.role_test_runs ORDER BY at DESC LIMIT 10;
