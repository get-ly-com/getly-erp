-- Dock schedule runs: one row per saved door allocation (bookings placed on doors without overlap)
-- Migration 6122: warehouse.dock_schedule_runs (tenant-scoped, RLS via public.tenant_members)
-- The plan is computed by accounting-service dock-schedule-calc.js; this table keeps the input and result.

CREATE SCHEMA IF NOT EXISTS warehouse;
GRANT USAGE ON SCHEMA warehouse TO authenticated;

CREATE TABLE IF NOT EXISTS warehouse.dock_schedule_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  doors JSONB NOT NULL,
  bookings JSONB NOT NULL,
  plan JSONB NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS dock_schedule_runs_tenant_created_idx
  ON warehouse.dock_schedule_runs (tenant_id, created_at DESC);

ALTER TABLE warehouse.dock_schedule_runs ENABLE ROW LEVEL SECURITY;

CREATE POLICY dock_schedule_runs_view ON warehouse.dock_schedule_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY dock_schedule_runs_insert ON warehouse.dock_schedule_runs FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));
CREATE POLICY dock_schedule_runs_delete ON warehouse.dock_schedule_runs FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

GRANT SELECT, INSERT, DELETE ON warehouse.dock_schedule_runs TO authenticated;
