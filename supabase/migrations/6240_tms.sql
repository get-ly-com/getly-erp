-- Transportation management (TMS)
-- Migration 6240: inventory.tms_rate_cards (each carrier service's prices) and
-- inventory.tms_route_plans (a saved, optimised delivery route for one vehicle).
-- The rules live in backend/services/inventory-service/tms-calc.js; routes in tms.js.
-- The shop's courier labels (commerce.couriers, commerce.shipments) are left as they are:
-- rate cards hold the carrier name as text, so they work for any carrier, booked there or not.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

CREATE TABLE IF NOT EXISTS inventory.tms_rate_cards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  carrier TEXT NOT NULL CHECK (length(trim(carrier)) > 0),
  service TEXT NOT NULL DEFAULT 'Standard',
  zones TEXT[] NOT NULL DEFAULT '{}',
  distance_bands JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(distance_bands) = 'array'),
  weight_breaks JSONB NOT NULL CHECK (jsonb_typeof(weight_breaks) = 'array' AND jsonb_array_length(weight_breaks) > 0),
  base_fee NUMERIC(14,4) NOT NULL DEFAULT 0 CHECK (base_fee >= 0),
  min_charge NUMERIC(14,4) NOT NULL DEFAULT 0 CHECK (min_charge >= 0),
  fuel_surcharge_pct NUMERIC(7,3) NOT NULL DEFAULT 0 CHECK (fuel_surcharge_pct >= 0),
  transit_days INTEGER NOT NULL CHECK (transit_days >= 0),
  volumetric_divisor NUMERIC(10,2) NOT NULL DEFAULT 5000 CHECK (volumetric_divisor > 0),
  currency TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (cardinality(zones) > 0 OR jsonb_array_length(distance_bands) > 0),
  UNIQUE (tenant_id, carrier, service)
);

CREATE TABLE IF NOT EXISTS inventory.tms_route_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) > 0),
  vehicle TEXT,
  route_date DATE,
  depot JSONB NOT NULL,
  stops JSONB NOT NULL CHECK (jsonb_typeof(stops) = 'array'),
  total_km NUMERIC(12,2) NOT NULL CHECK (total_km >= 0),
  estimated_minutes INTEGER NOT NULL CHECK (estimated_minutes >= 0),
  total_load_kg NUMERIC(14,3) NOT NULL DEFAULT 0 CHECK (total_load_kg >= 0),
  capacity_kg NUMERIC(14,3) CHECK (capacity_kg > 0),
  over_capacity BOOLEAN NOT NULL DEFAULT false,
  warnings JSONB NOT NULL DEFAULT '[]'::jsonb,
  inputs JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS inventory_tms_rate_cards_tenant_idx ON inventory.tms_rate_cards (tenant_id, is_active);
CREATE INDEX IF NOT EXISTS inventory_tms_route_plans_tenant_idx ON inventory.tms_route_plans (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_tms_route_plans_created_by_idx ON inventory.tms_route_plans (created_by);
CREATE INDEX IF NOT EXISTS inventory_tms_rate_cards_created_by_idx ON inventory.tms_rate_cards (created_by);

ALTER TABLE inventory.tms_rate_cards ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_tms_rate_cards_view ON inventory.tms_rate_cards FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_tms_rate_cards_insert ON inventory.tms_rate_cards FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_tms_rate_cards_update ON inventory.tms_rate_cards FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_tms_rate_cards_delete ON inventory.tms_rate_cards FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE inventory.tms_route_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_tms_route_plans_view ON inventory.tms_route_plans FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_tms_route_plans_insert ON inventory.tms_route_plans FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_tms_route_plans_delete ON inventory.tms_route_plans FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.tms_rate_cards TO authenticated;
GRANT SELECT, INSERT, DELETE ON inventory.tms_route_plans TO authenticated;
