-- Activity-based costing (ABC)
-- Migration 6100: costing.activities (cost pools) and costing.activity_drivers (units each cost object used).
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS costing;
GRANT USAGE ON SCHEMA costing TO authenticated;

CREATE TABLE IF NOT EXISTS costing.activities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  pool_amount NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (pool_amount >= 0),
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start),
  UNIQUE (tenant_id, name, period_start)
);

CREATE TABLE IF NOT EXISTS costing.activity_drivers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  activity_id UUID NOT NULL REFERENCES costing.activities(id) ON DELETE CASCADE,
  driver_name TEXT NOT NULL,
  cost_object TEXT NOT NULL,
  units NUMERIC(14,4) NOT NULL DEFAULT 0 CHECK (units >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (activity_id, cost_object)
);

CREATE INDEX IF NOT EXISTS costing_activities_tenant_idx ON costing.activities (tenant_id, period_start);
CREATE INDEX IF NOT EXISTS costing_drivers_activity_idx ON costing.activity_drivers (activity_id);

ALTER TABLE costing.activities ENABLE ROW LEVEL SECURITY;
CREATE POLICY costing_activities_view ON costing.activities FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY costing_activities_insert ON costing.activities FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));
CREATE POLICY costing_activities_update ON costing.activities FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));
CREATE POLICY costing_activities_delete ON costing.activities FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE costing.activity_drivers ENABLE ROW LEVEL SECURITY;
CREATE POLICY costing_drivers_view ON costing.activity_drivers FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY costing_drivers_write ON costing.activity_drivers FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON costing.activities TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON costing.activity_drivers TO authenticated;
