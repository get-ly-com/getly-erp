-- 790: Season plan per field with a field activity log on crop cycles: planting, spraying with product + rate,
-- fertiliser, irrigation, scouting, harvest with yield. Harvest rolls the yield up onto the crop cycle;
-- an activity with a cost also lands in projects.crop_costs so cost-per-unit stays in one place.
CREATE TABLE IF NOT EXISTS projects.crop_activities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  cycle_id uuid NOT NULL REFERENCES projects.crop_cycles(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('planting','spraying','fertiliser','irrigation','scouting','harvest','other')),
  planned_on date,
  done_on date,
  product text,
  rate numeric(14,4),
  rate_unit text,
  area_done numeric(14,3),
  quantity numeric(16,3),
  quantity_unit text,
  operator text,
  weather text,
  reentry_hours int,
  cost numeric(14,2),
  cost_id uuid REFERENCES projects.crop_costs(id) ON DELETE SET NULL,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crop_activities_cycle_idx ON projects.crop_activities (tenant_id, cycle_id);
CREATE INDEX IF NOT EXISTS crop_activities_cost_idx ON projects.crop_activities (cost_id);
ALTER TABLE projects.crop_activities ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.crop_activities FROM anon, authenticated;

CREATE OR REPLACE FUNCTION projects.crop_season_plan(p_tenant uuid, p_season text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object(
    'seasons', coalesce((SELECT jsonb_agg(DISTINCT season) FROM projects.crop_cycles WHERE tenant_id = p_tenant AND season IS NOT NULL), '[]'::jsonb),
    'cycles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'field_name', c.field_name, 'crop', c.crop, 'variety', c.variety, 'season', c.season,
        'area', c.area, 'area_unit', c.area_unit, 'planted_on', c.planted_on, 'expected_harvest', c.expected_harvest, 'harvested_on', c.harvested_on,
        'yield_qty', c.yield_qty, 'yield_unit', c.yield_unit, 'status', c.status,
        'yield_per_area', CASE WHEN c.area > 0 AND c.yield_qty IS NOT NULL THEN round(c.yield_qty / c.area, 3) END,
        'costs', coalesce((SELECT sum(amount) FROM projects.crop_costs k WHERE k.cycle_id = c.id), 0),
        'activities', coalesce((SELECT jsonb_agg(to_jsonb(a) - 'tenant_id' ORDER BY coalesce(a.done_on, a.planned_on), a.created_at) FROM projects.crop_activities a WHERE a.cycle_id = c.id), '[]'::jsonb))
      ORDER BY c.field_name, c.planted_on)
      FROM projects.crop_cycles c WHERE c.tenant_id = p_tenant AND (p_season IS NULL OR c.season = p_season)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.crop_activity_save(p_tenant uuid, p_cycle uuid, p_data jsonb, p_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; c projects.crop_cycles; k text := coalesce(nullif(p_data->>'kind',''), 'other');
  d_done date := nullif(p_data->>'done_on','')::date; v_cost numeric := round(nullif(p_data->>'cost','')::numeric, 2); v_cost_id uuid;
  v_qty numeric := nullif(p_data->>'quantity','')::numeric;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO c FROM projects.crop_cycles WHERE id = p_cycle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Crop cycle not found'; END IF;
  IF k NOT IN ('planting','spraying','fertiliser','irrigation','scouting','harvest','other') THEN RAISE EXCEPTION 'Pick what was done'; END IF;
  IF d_done IS NULL AND nullif(p_data->>'planned_on','') IS NULL THEN RAISE EXCEPTION 'Enter the planned date or the date it was done'; END IF;
  IF k IN ('spraying','fertiliser') AND (coalesce(trim(p_data->>'product'),'') = '' OR nullif(p_data->>'rate','') IS NULL) THEN RAISE EXCEPTION 'Enter the product and the rate applied'; END IF;
  IF k = 'harvest' AND d_done IS NOT NULL AND (v_qty IS NULL OR v_qty <= 0) THEN RAISE EXCEPTION 'Enter the yield harvested'; END IF;
  IF v_cost IS NOT NULL AND v_cost < 0 THEN RAISE EXCEPTION 'Cost cannot be negative'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.crop_activities (tenant_id, cycle_id, kind, created_by) VALUES (p_tenant, p_cycle, k, auth.uid()) RETURNING id INTO v;
  ELSE
    SELECT cost_id INTO v_cost_id FROM projects.crop_activities WHERE id = v AND tenant_id = p_tenant AND cycle_id = p_cycle;
    IF NOT FOUND THEN RAISE EXCEPTION 'Activity not found'; END IF;
  END IF;
  -- keep the linked cost line in step with the activity (only once it is done)
  IF v_cost IS NOT NULL AND v_cost > 0 AND d_done IS NOT NULL THEN
    IF v_cost_id IS NULL THEN
      INSERT INTO projects.crop_costs (tenant_id, cycle_id, cost_date, category, amount, memo, created_by)
      VALUES (p_tenant, p_cycle, d_done, CASE k WHEN 'spraying' THEN 'chemicals' WHEN 'fertiliser' THEN 'fertiliser' WHEN 'planting' THEN 'seed' WHEN 'harvest' THEN 'labour' ELSE 'other' END,
        v_cost, left(initcap(k) || coalesce(': ' || nullif(trim(p_data->>'product'),''), ''), 200), auth.uid()) RETURNING id INTO v_cost_id;
    ELSE
      UPDATE projects.crop_costs SET amount = v_cost, cost_date = d_done WHERE id = v_cost_id;
    END IF;
  ELSIF v_cost_id IS NOT NULL THEN
    UPDATE projects.crop_activities SET cost_id = NULL WHERE id = v;
    DELETE FROM projects.crop_costs WHERE id = v_cost_id; v_cost_id := NULL;
  END IF;
  UPDATE projects.crop_activities SET kind = k, planned_on = nullif(p_data->>'planned_on','')::date, done_on = d_done,
    product = nullif(trim(p_data->>'product'),''), rate = nullif(p_data->>'rate','')::numeric, rate_unit = nullif(trim(p_data->>'rate_unit'),''),
    area_done = nullif(p_data->>'area_done','')::numeric, quantity = v_qty, quantity_unit = nullif(trim(p_data->>'quantity_unit'),''),
    operator = nullif(trim(p_data->>'operator'),''), weather = nullif(trim(p_data->>'weather'),''), reentry_hours = nullif(p_data->>'reentry_hours','')::int,
    cost = v_cost, cost_id = v_cost_id, notes = nullif(trim(left(p_data->>'notes', 1000)),'')
  WHERE id = v;
  -- roll planting and harvest onto the cycle
  IF k = 'planting' AND d_done IS NOT NULL THEN
    UPDATE projects.crop_cycles SET planted_on = coalesce(planted_on, d_done), status = CASE WHEN status = 'planned' THEN 'planted' ELSE status END WHERE id = c.id;
  END IF;
  IF k = 'harvest' AND d_done IS NOT NULL THEN
    UPDATE projects.crop_cycles SET harvested_on = greatest(coalesce(harvested_on, d_done), d_done),
      yield_qty = (SELECT sum(quantity) FROM projects.crop_activities WHERE cycle_id = c.id AND kind = 'harvest' AND done_on IS NOT NULL),
      yield_unit = coalesce(nullif(trim(p_data->>'quantity_unit'),''), yield_unit), status = 'harvested'
    WHERE id = c.id;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.crop_activity_remove(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a projects.crop_activities;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.crop_activities WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO a;
  IF NOT FOUND THEN RAISE EXCEPTION 'Activity not found'; END IF;
  IF a.cost_id IS NOT NULL THEN DELETE FROM projects.crop_costs WHERE id = a.cost_id; END IF;
  IF a.kind = 'harvest' THEN
    UPDATE projects.crop_cycles SET yield_qty = (SELECT sum(quantity) FROM projects.crop_activities WHERE cycle_id = a.cycle_id AND kind = 'harvest' AND done_on IS NOT NULL) WHERE id = a.cycle_id;
  END IF;
END $$;

REVOKE ALL ON FUNCTION projects.crop_season_plan(uuid, text), projects.crop_activity_save(uuid, uuid, jsonb, uuid), projects.crop_activity_remove(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.crop_season_plan(uuid, text), projects.crop_activity_save(uuid, uuid, jsonb, uuid), projects.crop_activity_remove(uuid, uuid) TO authenticated;
