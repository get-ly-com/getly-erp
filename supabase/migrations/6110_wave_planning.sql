-- WMS wave planning
-- Migration 6110: inventory.wave_plans (a saved plan) and inventory.wave_orders (each order's share of a wave).
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

CREATE TABLE IF NOT EXISTS inventory.wave_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  max_lines INTEGER NOT NULL CHECK (max_lines >= 1),
  max_units NUMERIC(14,4) NOT NULL CHECK (max_units >= 1),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory.wave_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES inventory.wave_plans(id) ON DELETE CASCADE,
  wave_number INTEGER NOT NULL CHECK (wave_number >= 1),
  cut_off TIMESTAMPTZ NOT NULL,
  zone TEXT NOT NULL,
  priority NUMERIC NOT NULL,
  order_id TEXT NOT NULL,
  lines INTEGER NOT NULL CHECK (lines >= 0),
  units NUMERIC(14,4) NOT NULL CHECK (units >= 0),
  partial BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (plan_id, wave_number, order_id)
);

CREATE INDEX IF NOT EXISTS inventory_wave_plans_tenant_idx ON inventory.wave_plans (tenant_id, created_at);
CREATE INDEX IF NOT EXISTS inventory_wave_orders_plan_idx ON inventory.wave_orders (plan_id);

ALTER TABLE inventory.wave_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_wave_plans_view ON inventory.wave_plans FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock', 'auditor')));
CREATE POLICY inventory_wave_plans_insert ON inventory.wave_plans FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY inventory_wave_plans_update ON inventory.wave_plans FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY inventory_wave_plans_delete ON inventory.wave_plans FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE inventory.wave_orders ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_wave_orders_view ON inventory.wave_orders FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock', 'auditor')));
CREATE POLICY inventory_wave_orders_write ON inventory.wave_orders FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));

GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.wave_plans TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.wave_orders TO authenticated;
