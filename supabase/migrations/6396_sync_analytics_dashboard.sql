-- Gap register category 52 "Data Synchronization": "Sync analytics dashboard" (MEDIUM).
--
-- Before writing this, the live database was checked thoroughly (via Supabase MCP execute_sql on
-- project tgnlwebvbuppafytztym). Finding: the run-history logging this gap asks for already exists,
-- in three independent places -- nothing was missing to build from scratch:
--   - planning.sync_jobs / planning.sync_runs: a complete, already-wired generic sync-job framework
--     (planning.sync_tick(), planning.sync_record_result(), planning.sync_run_now(), a cron job
--     "data-sync-tick" ticking every 5 minutes). It has 0 rows today because no tenant has configured
--     a sync job yet, not because the logging is missing.
--   - accounting.bank_feeds: one row per connected bank feed connection, carrying its last sync
--     outcome (last_sync_at, synced_through, last_error). Real, wired, 0 rows today because no tenant
--     has connected a bank feed yet (see memory: bank feeds need the tenant's own connector keys).
--   - accounting.fx_feed_log: a real per-run log for the FX-rate-feed cron job, written by
--     accounting.fx_feed_apply(). 0 rows today for the same reason -- feeds are configured per tenant.
--
-- What was actually missing: a *reporting* view over this data. None of it was exposed through any
-- backend route or any frontend page (grep across backend/services and frontend found nothing), and
-- the one existing aggregation function over the generic framework -- planning.sync_hub() -- is gated
-- to owner/admin only (it is a *management* hub, built for running/configuring syncs, not for read-
-- only reporting). This migration does not touch sync_hub, sync_tick, sync_record_result or any other
-- existing sync code; the new GET /sync/dashboard route added in the same change (accounting-service:
-- sync-dashboard.js, sync-dashboard-calc.js) reads straight from these tables and does its own
-- aggregation in JS, the same pattern already used by GET /sox-controls/dashboard.
--
-- The one real, additive gap this migration fixes: planning.sync_jobs and planning.sync_runs only
-- grant SELECT to owner/admin ("managers_read", for the management hub). accounting.bank_feeds and
-- accounting.fx_feed_log already allow any tenant member to SELECT (see their "tenant_rows" /
-- "access_view" policies) -- i.e. they are already at the standard reporting access level used
-- throughout this project (owner, admin, accountant, viewer; confirmed live: the only four roles
-- public.tenant_members.role allows). This adds one new SELECT policy to each of sync_jobs and
-- sync_runs, additive alongside the existing managers-only policy (Postgres combines permissive
-- policies with OR, so nothing already granted is narrowed), so accountant and viewer can read the
-- generic sync framework's dashboard too, matching bank_feeds and fx_feed_log.
--
-- Idempotent (DROP POLICY IF EXISTS before each CREATE POLICY). Additive: no table/column changes, no
-- data changes, no change to any existing policy, function or cron job.
-- NOT APPLIED. Live database apply needs the founder's yes.

DROP POLICY IF EXISTS sync_jobs_reporting_read ON planning.sync_jobs;
CREATE POLICY sync_jobs_reporting_read ON planning.sync_jobs FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin', 'accountant', 'viewer')
  ));

DROP POLICY IF EXISTS sync_runs_reporting_read ON planning.sync_runs;
CREATE POLICY sync_runs_reporting_read ON planning.sync_runs FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin', 'accountant', 'viewer')
  ));
