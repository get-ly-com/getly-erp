-- Quality inspection linkage: ties the acceptance-sampling plans and lot decisions in migration 6190
-- (quality.inspection_plans / quality.inspections) to the product they inspect and to the manufacturing
-- or receiving event they cover.
--
-- Finding this migration closes: 6190 built a correct AQL sampling-plan + SPC engine, but
-- quality.inspection_plans had no product link (just a free-standing named plan) and
-- quality.inspections had no link to a work order or an incoming goods receipt (just a free-text
-- lot_ref). mfg.qc_points/qc_checks already tie single-measurement checks to item_id/work_centre_id
-- and order_id/bill_id, but has no sampling-plan/AQL concept at all. This migration closes the
-- narrow gap on the quality.* side so its sampling math can be pointed at a real product and a real
-- manufacturing order or receipt, instead of staying a disconnected, unused schema (0 rows live).
--
-- item_id and order_id are cross-service references (inventory.items, mfg.orders) stored as plain
-- UUIDs with no FK, matching the existing convention in mfg.qc_points.item_id / mfg.qc_checks.order_id
-- — these services do not take cross-schema FKs on each other's tables.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

ALTER TABLE quality.inspection_plans
  ADD COLUMN IF NOT EXISTS item_id UUID,
  ADD COLUMN IF NOT EXISTS stage TEXT;

ALTER TABLE quality.inspection_plans
  DROP CONSTRAINT IF EXISTS inspection_plans_stage_check;
ALTER TABLE quality.inspection_plans
  ADD CONSTRAINT inspection_plans_stage_check CHECK (stage IS NULL OR stage IN ('incoming', 'in_process', 'finished'));

CREATE INDEX IF NOT EXISTS quality_plans_item_idx ON quality.inspection_plans (item_id) WHERE item_id IS NOT NULL;

ALTER TABLE quality.inspections
  ADD COLUMN IF NOT EXISTS order_id UUID,
  ADD COLUMN IF NOT EXISTS receipt_ref TEXT;

CREATE INDEX IF NOT EXISTS quality_inspections_order_idx ON quality.inspections (order_id) WHERE order_id IS NOT NULL;

-- Both save_* functions gain optional, defaulted trailing parameters. Postgres identifies a function by
-- its full parameter list, so the old 4-arg / 10-arg signatures are dropped first instead of left behind
-- as dead overloads.
DROP FUNCTION IF EXISTS quality.save_inspection_plan(UUID, TEXT, JSONB, JSONB);
DROP FUNCTION IF EXISTS quality.save_lot_inspection(UUID, UUID, TEXT, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER[], TEXT, JSONB);

CREATE OR REPLACE FUNCTION quality.save_inspection_plan(
  p_tenant_id UUID,
  p_name TEXT,
  p_characteristics JSONB,
  p_sampling JSONB,
  p_item_id UUID DEFAULT NULL,
  p_stage TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = quality, public
AS $$
DECLARE
  v_plan_id UUID;
BEGIN
  INSERT INTO quality.inspection_plans (tenant_id, name, item_id, stage)
  VALUES (p_tenant_id, btrim(p_name), p_item_id, p_stage)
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
  p_measurements JSONB,
  p_order_id UUID DEFAULT NULL,
  p_receipt_ref TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = quality, public
AS $$
DECLARE
  v_inspection_id UUID;
BEGIN
  INSERT INTO quality.inspections (tenant_id, plan_id, lot_ref, order_id, receipt_ref, lot_size, sample_size, accept_number, defect_count, defective_units, decision)
  VALUES (p_tenant_id, p_plan_id, NULLIF(btrim(p_lot_ref), ''), p_order_id, NULLIF(btrim(p_receipt_ref), ''), p_lot_size, p_sample_size, p_accept_number, p_defect_count, p_defective_units, p_decision)
  RETURNING id INTO v_inspection_id;

  INSERT INTO quality.inspection_measurements (tenant_id, inspection_id, characteristic_id, unit_no, value)
  SELECT p_tenant_id, v_inspection_id, (m->>'characteristicId')::UUID, (m->>'unitNo')::INTEGER, (m->>'value')::NUMERIC
  FROM jsonb_array_elements(p_measurements) AS m;

  RETURN v_inspection_id;
END;
$$;

GRANT EXECUTE ON FUNCTION quality.save_inspection_plan(UUID, TEXT, JSONB, JSONB, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION quality.save_lot_inspection(UUID, UUID, TEXT, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER[], TEXT, JSONB, UUID, TEXT) TO authenticated;
