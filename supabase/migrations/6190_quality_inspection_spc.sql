-- Quality inspection and statistical process control (SPC)
-- Migration 6190: quality.inspection_plans (plan header), quality.plan_characteristics (what is measured and its limits),
-- quality.plan_sampling_rules (sample size and accept number per lot-size band), quality.inspections (one row per lot decision),
-- quality.inspection_measurements (each measured value; SPC charts read these).
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS quality;
GRANT USAGE ON SCHEMA quality TO authenticated;

CREATE TABLE IF NOT EXISTS quality.inspection_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS quality.plan_characteristics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES quality.inspection_plans(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  lsl NUMERIC(18,6),
  usl NUMERIC(18,6),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (lsl IS NOT NULL OR usl IS NOT NULL),
  CHECK (lsl IS NULL OR usl IS NULL OR lsl <= usl),
  UNIQUE (plan_id, name)
);

CREATE TABLE IF NOT EXISTS quality.plan_sampling_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES quality.inspection_plans(id) ON DELETE CASCADE,
  lot_min INTEGER NOT NULL CHECK (lot_min >= 1),
  lot_max INTEGER NOT NULL,
  sample_size INTEGER NOT NULL CHECK (sample_size >= 1),
  accept_number INTEGER NOT NULL CHECK (accept_number >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (lot_max >= lot_min),
  CHECK (sample_size <= lot_min),
  CHECK (accept_number < sample_size),
  UNIQUE (plan_id, lot_min)
);

CREATE TABLE IF NOT EXISTS quality.inspections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES quality.inspection_plans(id) ON DELETE RESTRICT,
  lot_ref TEXT,
  lot_size INTEGER NOT NULL CHECK (lot_size >= 1),
  sample_size INTEGER NOT NULL CHECK (sample_size >= 1),
  accept_number INTEGER NOT NULL CHECK (accept_number >= 0),
  defect_count INTEGER NOT NULL CHECK (defect_count >= 0),
  defective_units INTEGER[] NOT NULL DEFAULT '{}',
  decision TEXT NOT NULL CHECK (decision IN ('accept', 'reject')),
  inspected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (decision = 'accept' OR defect_count > accept_number),
  CHECK (decision = 'reject' OR defect_count <= accept_number)
);

CREATE TABLE IF NOT EXISTS quality.inspection_measurements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sequence_no BIGINT GENERATED ALWAYS AS IDENTITY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  inspection_id UUID NOT NULL REFERENCES quality.inspections(id) ON DELETE CASCADE,
  characteristic_id UUID NOT NULL REFERENCES quality.plan_characteristics(id) ON DELETE CASCADE,
  unit_no INTEGER NOT NULL CHECK (unit_no >= 1),
  value NUMERIC(18,6) NOT NULL,
  measured_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (inspection_id, characteristic_id, unit_no)
);

CREATE INDEX IF NOT EXISTS quality_plans_tenant_idx ON quality.inspection_plans (tenant_id);
CREATE INDEX IF NOT EXISTS quality_characteristics_plan_idx ON quality.plan_characteristics (plan_id);
CREATE INDEX IF NOT EXISTS quality_rules_plan_idx ON quality.plan_sampling_rules (plan_id);
CREATE INDEX IF NOT EXISTS quality_inspections_plan_idx ON quality.inspections (plan_id, inspected_at DESC);
CREATE INDEX IF NOT EXISTS quality_measurements_char_idx ON quality.inspection_measurements (characteristic_id, sequence_no);
CREATE INDEX IF NOT EXISTS quality_measurements_inspection_idx ON quality.inspection_measurements (inspection_id);

ALTER TABLE quality.inspection_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY quality_plans_view ON quality.inspection_plans FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY quality_plans_write ON quality.inspection_plans FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

ALTER TABLE quality.plan_characteristics ENABLE ROW LEVEL SECURITY;
CREATE POLICY quality_characteristics_view ON quality.plan_characteristics FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY quality_characteristics_write ON quality.plan_characteristics FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

ALTER TABLE quality.plan_sampling_rules ENABLE ROW LEVEL SECURITY;
CREATE POLICY quality_rules_view ON quality.plan_sampling_rules FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY quality_rules_write ON quality.plan_sampling_rules FOR ALL
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

ALTER TABLE quality.inspections ENABLE ROW LEVEL SECURITY;
CREATE POLICY quality_inspections_view ON quality.inspections FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY quality_inspections_insert ON quality.inspections FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

ALTER TABLE quality.inspection_measurements ENABLE ROW LEVEL SECURITY;
CREATE POLICY quality_measurements_view ON quality.inspection_measurements FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));
CREATE POLICY quality_measurements_insert ON quality.inspection_measurements FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON quality.inspection_plans TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON quality.plan_characteristics TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON quality.plan_sampling_rules TO authenticated;
GRANT SELECT, INSERT ON quality.inspections TO authenticated;
GRANT SELECT, INSERT ON quality.inspection_measurements TO authenticated;

-- Multi-row writes go through one function each, so a plan or a lot is stored whole or not at all.
-- SECURITY INVOKER: the caller's RLS policies still decide who may write.
CREATE OR REPLACE FUNCTION quality.save_inspection_plan(p_tenant_id UUID, p_name TEXT, p_characteristics JSONB, p_sampling JSONB)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = quality, public
AS $$
DECLARE
  v_plan_id UUID;
BEGIN
  INSERT INTO quality.inspection_plans (tenant_id, name)
  VALUES (p_tenant_id, btrim(p_name))
  RETURNING id INTO v_plan_id;

  INSERT INTO quality.plan_characteristics (tenant_id, plan_id, name, lsl, usl)
  SELECT p_tenant_id, v_plan_id, btrim(c->>'name'), NULLIF(c->>'lsl', '')::NUMERIC, NULLIF(c->>'usl', '')::NUMERIC
  FROM jsonb_array_elements(p_characteristics) AS c;

  INSERT INTO quality.plan_sampling_rules (tenant_id, plan_id, lot_min, lot_max, sample_size, accept_number)
  SELECT p_tenant_id, v_plan_id, (r->>'lotMin')::INTEGER, (r->>'lotMax')::INTEGER, (r->>'sampleSize')::INTEGER, (r->>'acceptNumber')::INTEGER
  FROM jsonb_array_elements(p_sampling) AS r;

  RETURN v_plan_id;
END;
$$;

CREATE OR REPLACE FUNCTION quality.save_lot_inspection(
  p_tenant_id UUID,
  p_plan_id UUID,
  p_lot_ref TEXT,
  p_lot_size INTEGER,
  p_sample_size INTEGER,
  p_accept_number INTEGER,
  p_defect_count INTEGER,
  p_defective_units INTEGER[],
  p_decision TEXT,
  p_measurements JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = quality, public
AS $$
DECLARE
  v_inspection_id UUID;
BEGIN
  INSERT INTO quality.inspections (tenant_id, plan_id, lot_ref, lot_size, sample_size, accept_number, defect_count, defective_units, decision)
  VALUES (p_tenant_id, p_plan_id, NULLIF(btrim(p_lot_ref), ''), p_lot_size, p_sample_size, p_accept_number, p_defect_count, p_defective_units, p_decision)
  RETURNING id INTO v_inspection_id;

  INSERT INTO quality.inspection_measurements (tenant_id, inspection_id, characteristic_id, unit_no, value)
  SELECT p_tenant_id, v_inspection_id, (m->>'characteristicId')::UUID, (m->>'unitNo')::INTEGER, (m->>'value')::NUMERIC
  FROM jsonb_array_elements(p_measurements) AS m;

  RETURN v_inspection_id;
END;
$$;

GRANT EXECUTE ON FUNCTION quality.save_inspection_plan(UUID, TEXT, JSONB, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION quality.save_lot_inspection(UUID, UUID, TEXT, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER[], TEXT, JSONB) TO authenticated;
