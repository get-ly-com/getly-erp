-- Gap register: category 27 "Marketing Automation", category 28 "Campaign Management".
-- Wave 12, build/g12-marketing-core.
--
-- Findings checked live before writing anything here (read-only execute_sql against
-- tgnlwebvbuppafytztym; no DDL run):
--   - A prior closing-audit wave found the entire `marketing` schema (campaigns, journeys,
--     journey_steps, journey_runs, ab_tests, mms/sms/push/wa_campaigns, and ~60 more tables)
--     live in the database with real columns, RLS enabled, and in some cases a few rows of
--     seed data -- but ZERO backend code anywhere in the repo references the `marketing`
--     schema (confirmed again here: `grep -ril marketing backend/services` returns nothing).
--   - Every one of the ~85 tables in the `marketing` schema has rowsecurity = true, but
--     `pg_policies` shows ONLY SELECT policies (`access_view` keyed off
--     access.readable_tenants('marketing.view'), and in many tables also a `tenant_rows`
--     policy keyed off marketing.is_member(tenant_id)). There is not a single INSERT, UPDATE,
--     DELETE or ALL policy anywhere in the schema. With RLS enabled and no write policy,
--     Postgres denies all writes by default -- these tables have only ever been written by a
--     service-role connection that bypasses RLS entirely (e.g. direct SQL / Supabase Studio),
--     never by an application using the user's own session as this codebase's services do.
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer. This migration never references any other role.
--   - This wave wires marketing.campaigns (basic CRUD) and marketing.journeys (journey
--     definition CRUD + activate/pause) into crm-service for the first time. Since nothing
--     currently reads or writes these two tables through the app, and the new crm-service
--     routes run queries as the signed-in user (anon key + the user's own JWT, same pattern as
--     every other crm-service route), exposing INSERT/UPDATE/DELETE through those routes with
--     no write RLS policy would either (a) fail outright, because RLS denies by default, or
--     (b) if a service-role key were used instead, be a brand-new unauthenticated-write
--     vulnerability that does not exist today (today nothing writes to these tables at all via
--     the app). Routes are added only after the write policies below exist.
--   - marketing.journey_steps turned out NOT to be a step-definition table: its live columns
--     are (run_id, node_id, tenant_id, journey_id, outcome, at) -- a per-run execution-outcome
--     log, and its 6 existing rows are clearly synthetic placeholder seed data ("Node Id 493",
--     "Outcome 106"), not a real envisioned shape. The actual journey definition lives in
--     marketing.journeys.steps (jsonb array) and marketing.journeys.graph (jsonb), both
--     defaulting to empty on every live row. journey_steps and journey_runs (the per-contact
--     run-state table) are NOT given write policies or routes here: this wave explicitly does
--     not build a step-execution runner or any send/dispatch engine (that is out of scope --
--     see the service file's header comment), so nothing in this wave ever writes to them.
--     They remain exactly as orphaned as before for a future wave to pick up alongside the
--     actual runner.
--
-- What this adds, mirroring the `tenant_writes` policy shape already used on
-- accounting.invoices / crm.contacts / crm.deals / inventory.items / etc (ALL command, writer
-- is any tenant member whose role is not 'viewer' -- i.e. owner, admin or accountant):
--   - marketing.campaigns: tenant_writes (ALL, role <> 'viewer')
--   - marketing.journeys: tenant_writes (ALL, role <> 'viewer')
-- The existing SELECT-only policies (access_view, tenant_rows) are untouched.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

DROP POLICY IF EXISTS tenant_writes ON marketing.campaigns;
CREATE POLICY tenant_writes ON marketing.campaigns
  FOR ALL
  USING (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  )
  WITH CHECK (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  );

DROP POLICY IF EXISTS tenant_writes ON marketing.journeys;
CREATE POLICY tenant_writes ON marketing.journeys
  FOR ALL
  USING (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  )
  WITH CHECK (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  );
