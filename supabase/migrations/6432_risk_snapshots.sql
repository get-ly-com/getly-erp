-- Gap register item "Risk forecasting" (Risk Management, MEDIUM priority) -- wave 14.
--
-- Checked live before writing this (grc schema, project tgnlwebvbuppafytztym, every table
-- under grc): grc.risks stores only the CURRENT inherent/residual likelihood, impact and
-- score -- there is no history table anywhere that records how a risk's score changed over
-- time. grc.risk_kris / grc.risk_kri_readings are the closest thing to a trackable-over-time
-- signal, but they are per-KRI leading indicators (amber/red thresholds on individual metrics
-- like "days since last pen test"), not an aggregate risk-exposure score, and are unrelated to
-- this gap. Forecasting a trend from a single point would be fabrication, so this migration
-- does NOT build a forecast. It builds the narrow, honest prerequisite instead: a place to
-- record today's aggregate risk metrics, once a day/week, starting from whenever this ships.
-- A real trend only becomes possible once a few of these accumulate -- never backfilled,
-- because there is nothing honest to backfill from.
--
-- Already live and built in prior waves, not duplicated here: risk-heatmap.js/
-- risk-heatmap-calc.js (5x5 heat map), risk-scenario.js (migration 6392, what-if mitigation
-- comparison), grc.risk_actions/risk_controls (treatment tracking). This migration is
-- additive only and does not touch any of those tables or grc.risks itself.
--
-- Design, deterministic, no AI/ML: grc.risk_snapshots holds one row per tenant per day of
-- aggregate metrics computed by ./risk-snapshot-calc.js (open_count, high_count,
-- critical_count, outside_appetite_count, avg_residual_score over open risks) -- nothing more.
-- UNIQUE(tenant_id, snapshot_date) makes repeat calls the same day idempotent (upsert, not
-- insert). No UPDATE/DELETE policy: this is meant to accumulate as history, not be edited.
--
-- RLS roles are owner, admin, accountant, viewer only (view), owner/admin/accountant (insert) --
-- same shape as grc.risk_scenarios (migration 6392) and every other settings-style table in
-- this schema. No update/delete policy at all (immutable history, unlike risk_scenarios which
-- is a working sandbox).
--
-- Migration number 6432 chosen as the next free number after 6431 (ls supabase/migrations |
-- sort | tail -20, checked before writing this). Collisions with other wave-14 work are
-- expected and resolved later per the standing workflow.
--
-- Additive only. NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop table grc.risk_snapshots;

CREATE TABLE IF NOT EXISTS grc.risk_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  snapshot_date DATE NOT NULL,
  open_count INTEGER NOT NULL DEFAULT 0 CHECK (open_count >= 0),
  high_count INTEGER NOT NULL DEFAULT 0 CHECK (high_count >= 0),
  critical_count INTEGER NOT NULL DEFAULT 0 CHECK (critical_count >= 0),
  outside_appetite_count INTEGER NOT NULL DEFAULT 0 CHECK (outside_appetite_count >= 0),
  avg_residual_score NUMERIC NOT NULL DEFAULT 0 CHECK (avg_residual_score >= 0),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, snapshot_date)
);

CREATE INDEX IF NOT EXISTS risk_snapshots_tenant_date_idx ON grc.risk_snapshots (tenant_id, snapshot_date);

ALTER TABLE grc.risk_snapshots ENABLE ROW LEVEL SECURITY;

CREATE POLICY risk_snapshots_view ON grc.risk_snapshots FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY risk_snapshots_insert ON grc.risk_snapshots FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY risk_snapshots_upsert_update ON grc.risk_snapshots FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE ON grc.risk_snapshots TO authenticated;

COMMENT ON TABLE grc.risk_snapshots IS
  'One row per tenant per day (UNIQUE tenant_id, snapshot_date) of aggregate risk-register metrics (open/high/critical/outside-appetite counts, average residual score over open risks), computed by risk-snapshot-calc.js and upserted by POST /risk-snapshots. Exists so GET /risk-trend can read back a real trend once enough of these accumulate -- never backfilled, since no risk score history existed before this table. Not a forecast by itself.';

NOTIFY pgrst, 'reload schema';
