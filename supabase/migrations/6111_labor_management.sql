-- WMS labour management
-- Migration 6111: inventory.labour_plans (a saved plan) and inventory.labour_assignments (each task's worker and hours,
-- or the reason it could not be assigned).
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

CREATE TABLE IF NOT EXISTS inventory.labour_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  utilisation DOUBLE PRECISION NOT NULL DEFAULT 1 CHECK (utilisation > 0 AND utilisation <= 1),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory.labour_assignments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES inventory.labour_plans(id) ON DELETE CASCADE,
  task_id TEXT,
  zone TEXT,
  worker_id TEXT,
  hours NUMERIC(10,4) NOT NULL DEFAULT 0 CHECK (hours >= 0),
  reason TEXT,
  CHECK (worker_id IS NOT NULL OR reason IS NOT NULL)
);

CREATE INDEX IF NOT EXISTS inventory_labour_plans_tenant_idx ON inventory.labour_plans (tenant_id, created_at);
CREATE INDEX IF NOT EXISTS inventory_labour_assignments_plan_idx ON inventory.labour_assignments (plan_id);

ALTER TABLE inventory.labour_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_labour_plans_view ON inventory.labour_plans FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock', 'auditor')));
CREATE POLICY inventory_labour_plans_insert ON inventory.labour_plans FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY inventory_labour_plans_update ON inventory.labour_plans FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY inventory_labour_plans_delete ON inventory.labour_plans FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE inventory.labour_assignments ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_labour_assignments_view ON inventory.labour_assignments FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock', 'auditor')));
CREATE POLICY inventory_labour_assignments_write ON inventory.labour_assignments FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));

GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.labour_plans TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.labour_assignments TO authenticated;
