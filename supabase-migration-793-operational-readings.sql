-- 793: One operational readings log for energy, mining and oil & gas, on top of mfg.res_production (190c):
-- each shift reading carries output, operating hours, downtime with reason, totaliser start/end and crew,
-- and can also take a customer meter reading (mfg.res_meter_read) that bills through res_energy_invoice.
-- res_daily_report gives the daily production report per site and shift with availability.
-- Telecom and ISP usage billing already exists (billing.isp_usage_import / isp_bill_overage, isp_cdr_*), not duplicated.
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS operating_hours numeric(6,2);
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS downtime_hours numeric(6,2) NOT NULL DEFAULT 0;
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS downtime_category text;
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS downtime_reason text;
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS reading_start numeric(18,3);
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS reading_end numeric(18,3);
ALTER TABLE mfg.res_production ADD COLUMN IF NOT EXISTS crew text;
DO $$ BEGIN
  ALTER TABLE mfg.res_production ADD CONSTRAINT res_production_downtime_chk CHECK (downtime_hours >= 0 AND downtime_hours <= 24 AND (operating_hours IS NULL OR (operating_hours >= 0 AND operating_hours + downtime_hours <= 24)));
  ALTER TABLE mfg.res_production ADD CONSTRAINT res_production_dtcat_chk CHECK (downtime_category IS NULL OR downtime_category IN ('planned_maintenance','breakdown','weather','grid_curtailment','power_outage','no_feed','safety_stop','waiting','other'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE OR REPLACE FUNCTION mfg.res_reading_log(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; qty numeric := nullif(p_data->>'quantity','')::numeric; r0 numeric := nullif(p_data->>'reading_start','')::numeric; r1 numeric := nullif(p_data->>'reading_end','')::numeric;
  dt numeric := coalesce(nullif(p_data->>'downtime_hours','')::numeric, 0); op numeric := nullif(p_data->>'operating_hours','')::numeric;
  d date := coalesce(nullif(p_data->>'log_date','')::date, current_date); meter jsonb;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF r0 IS NOT NULL AND r1 IS NOT NULL THEN
    IF r1 < r0 THEN RAISE EXCEPTION 'The closing reading is lower than the opening reading'; END IF;
    qty := coalesce(qty, r1 - r0);
  END IF;
  IF qty IS NULL THEN RAISE EXCEPTION 'Enter the output, or the opening and closing readings'; END IF;
  IF dt > 0 AND coalesce(nullif(p_data->>'downtime_category',''), '') = '' THEN RAISE EXCEPTION 'Say why the site was down'; END IF;
  IF d > current_date THEN RAISE EXCEPTION 'A reading cannot be dated in the future'; END IF;
  v := mfg.res_production_log(p_tenant, nullif(p_data->>'site_id','')::uuid, d, qty, nullif(p_data->>'value','')::numeric,
    nullif(trim(p_data->>'shift'),''), nullif(trim(p_data->>'grade'),''), nullif(trim(p_data->>'notes'),''));
  UPDATE mfg.res_production SET operating_hours = op, downtime_hours = dt, downtime_category = CASE WHEN dt > 0 THEN p_data->>'downtime_category' END,
    downtime_reason = CASE WHEN dt > 0 THEN nullif(trim(left(p_data->>'downtime_reason', 500)),'') END,
    reading_start = r0, reading_end = r1, crew = nullif(trim(left(p_data->>'crew', 200)),'')
  WHERE id = v AND tenant_id = p_tenant;
  IF nullif(p_data->>'meter_id','') IS NOT NULL AND nullif(p_data->>'meter_reading','') IS NOT NULL THEN
    meter := mfg.res_meter_read(p_tenant, (p_data->>'meter_id')::uuid, d, (p_data->>'meter_reading')::numeric);
  END IF;
  RETURN jsonb_build_object('id', v, 'quantity', qty, 'meter', meter);
END $$;

CREATE OR REPLACE FUNCTION mfg.res_daily_report(p_tenant uuid, p_from date, p_to date, p_site uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_to < p_from OR p_to - p_from > 370 THEN RAISE EXCEPTION 'Pick a range of up to a year'; END IF;
  RETURN jsonb_build_object(
    'sites', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'unit', unit) ORDER BY name) FROM mfg.res_sites WHERE tenant_id = p_tenant AND status <> 'closed'), '[]'::jsonb),
    'meters', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'unit', m.unit, 'site_id', m.site_id, 'customer', c.name,
        'last', (SELECT reading FROM mfg.res_meter_readings r WHERE r.meter_id = m.id ORDER BY read_on DESC, created_at DESC LIMIT 1)) ORDER BY m.name)
      FROM mfg.res_meters m JOIN accounting.customers c ON c.id = m.customer_id WHERE m.tenant_id = p_tenant AND m.active), '[]'::jsonb),
    'days', coalesce((SELECT jsonb_agg(day ORDER BY day->>'log_date' DESC, day->>'site') FROM (
        SELECT jsonb_build_object('log_date', p.log_date, 'site_id', s.id, 'site', s.name, 'kind', s.kind, 'unit', s.unit,
          'output', sum(p.quantity), 'value', sum(p.value), 'operating_hours', sum(p.operating_hours), 'downtime_hours', sum(p.downtime_hours),
          'availability', CASE WHEN sum(coalesce(p.operating_hours, 0) + p.downtime_hours) > 0 THEN round(100 * sum(coalesce(p.operating_hours, 0)) / sum(coalesce(p.operating_hours, 0) + p.downtime_hours), 1) END,
          'shifts', jsonb_agg(jsonb_build_object('id', p.id, 'shift', p.shift, 'quantity', p.quantity, 'operating_hours', p.operating_hours, 'downtime_hours', p.downtime_hours,
            'downtime_category', p.downtime_category, 'downtime_reason', p.downtime_reason, 'reading_start', p.reading_start, 'reading_end', p.reading_end, 'crew', p.crew, 'grade', p.grade, 'notes', p.notes) ORDER BY p.shift NULLS FIRST, p.created_at)) AS day
        FROM mfg.res_production p JOIN mfg.res_sites s ON s.id = p.site_id
        WHERE p.tenant_id = p_tenant AND p.log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR p.site_id = p_site)
        GROUP BY p.log_date, s.id, s.name, s.kind, s.unit) x), '[]'::jsonb),
    'downtime', coalesce((SELECT jsonb_agg(jsonb_build_object('category', downtime_category, 'hours', h) ORDER BY h DESC) FROM (
        SELECT downtime_category, sum(downtime_hours) h FROM mfg.res_production
        WHERE tenant_id = p_tenant AND log_date BETWEEN p_from AND p_to AND downtime_hours > 0 AND (p_site IS NULL OR site_id = p_site) GROUP BY 1) y), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION mfg.res_reading_log(uuid, jsonb), mfg.res_daily_report(uuid, date, date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mfg.res_reading_log(uuid, jsonb), mfg.res_daily_report(uuid, date, date, uuid) TO authenticated;
