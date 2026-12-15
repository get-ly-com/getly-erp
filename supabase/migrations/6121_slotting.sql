-- Slotting runs: one row per saved pick-location plan (fast movers placed in the closest slots that fit)
-- Migration 6121: warehouse.slotting_runs (tenant-scoped, RLS via public.tenant_members)
-- The plan is computed by accounting-service slotting-calc.js; this table keeps the input and result.

CREATE SCHEMA IF NOT EXISTS warehouse;
GRANT USAGE ON SCHEMA warehouse TO authenticated;

CREATE TABLE IF NOT EXISTS warehouse.slotting_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  skus JSONB NOT NULL,
  slots JSONB NOT NULL,
  plan JSONB NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS slotting_runs_tenant_created_idx
  ON warehouse.slotting_runs (tenant_id, created_at DESC);

ALTER TABLE warehouse.slotting_runs ENABLE ROW LEVEL SECURITY;

CREATE POLICY slotting_runs_view ON warehouse.slotting_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY slotting_runs_insert ON warehouse.slotting_runs FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY slotting_runs_delete ON warehouse.slotting_runs FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

GRANT SELECT, INSERT, DELETE ON warehouse.slotting_runs TO authenticated;
