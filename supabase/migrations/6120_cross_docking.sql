-- Cross-docking runs: one row per saved plan of receipts matched to outbound need
-- Migration 6120: warehouse schema and warehouse.cross_dock_runs (tenant-scoped, RLS via public.tenant_members)
-- The plan is computed by accounting-service cross-dock-calc.js; this table keeps the input and result.

CREATE SCHEMA IF NOT EXISTS warehouse;
GRANT USAGE ON SCHEMA warehouse TO authenticated;

CREATE TABLE IF NOT EXISTS warehouse.cross_dock_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  inbound JSONB NOT NULL,
  outbound JSONB NOT NULL,
  plan JSONB NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS cross_dock_runs_tenant_created_idx
  ON warehouse.cross_dock_runs (tenant_id, created_at DESC);

ALTER TABLE warehouse.cross_dock_runs ENABLE ROW LEVEL SECURITY;

CREATE POLICY cross_dock_runs_view ON warehouse.cross_dock_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY cross_dock_runs_insert ON warehouse.cross_dock_runs FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY cross_dock_runs_delete ON warehouse.cross_dock_runs FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

GRANT SELECT, INSERT, DELETE ON warehouse.cross_dock_runs TO authenticated;
