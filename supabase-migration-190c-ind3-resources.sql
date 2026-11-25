-- 190c: Resources sectors (round 3)
--   Mining, oil and gas, energy: sites/wells/plants, daily production in each site's own unit,
--     equipment running hours (on mfg.equipment, so mfg maintenance schedules fire by hours),
--     HSE incident log with actions, royalties/levies at company-entered rates posted to the books,
--     energy meters with readings and invoicing per offtaker.
--   Fishing and aquaculture: vessels, trips, catch by species, crew shares (posted as wages payable);
--     ponds/cages, stocked batches, feed/mortality/sample logs, FCR, harvest into stock at cost per kg.
-- Additive only. Rates and rules are entered by the company; nothing here encodes a legal rate.

-- =============================================================================================
-- Resources (mfg schema)
-- =============================================================================================
CREATE TABLE IF NOT EXISTS mfg.res_sites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'mine' CHECK (kind IN ('mine','quarry','well','field','plant','solar','wind','hydro','other')),
  unit text NOT NULL DEFAULT 'tonne',
  unit_price numeric(14,4),
  licence_ref text,
  location text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','paused','closed')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.res_production (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  log_date date NOT NULL,
  shift text,
  quantity numeric(16,4) NOT NULL CHECK (quantity >= 0),
  unit text NOT NULL,
  value numeric(16,2) NOT NULL DEFAULT 0 CHECK (value >= 0),
  grade text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS res_production_site_idx ON mfg.res_production (tenant_id, site_id, log_date);

CREATE TABLE IF NOT EXISTS mfg.res_equipment_hours (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  equipment_id uuid NOT NULL REFERENCES mfg.equipment(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  log_date date NOT NULL,
  hours numeric(8,2) NOT NULL CHECK (hours > 0 AND hours <= 24),
  operator text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS mfg.res_incidents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  occurred_on date NOT NULL,
  kind text NOT NULL DEFAULT 'injury' CHECK (kind IN ('injury','near_miss','spill','fire','environmental','property','vehicle','other')),
  severity text NOT NULL DEFAULT 'low' CHECK (severity IN ('low','medium','high','critical')),
  people_hurt int NOT NULL DEFAULT 0 CHECK (people_hurt >= 0),
  lost_days int NOT NULL DEFAULT 0 CHECK (lost_days >= 0),
  title text NOT NULL,
  description text,
  root_cause text,
  reported_to_authority boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
  closed_on date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.res_incident_actions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  incident_id uuid NOT NULL REFERENCES mfg.res_incidents(id) ON DELETE CASCADE,
  action text NOT NULL,
  owner_name text,
  due_on date,
  done_on date,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS mfg.res_levy_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  name text NOT NULL,
  basis text NOT NULL CHECK (basis IN ('per_unit','percent_of_value')),
  rate numeric(14,6) NOT NULL CHECK (rate >= 0),
  payable_to text,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.res_levy_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  total numeric(16,2) NOT NULL,
  entry_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.res_levy_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  run_id uuid NOT NULL REFERENCES mfg.res_levy_runs(id),
  rule_id uuid NOT NULL REFERENCES mfg.res_levy_rules(id),
  production_id uuid NOT NULL REFERENCES mfg.res_production(id),
  amount numeric(16,2) NOT NULL,
  UNIQUE (rule_id, production_id)
);

CREATE TABLE IF NOT EXISTS mfg.res_meters (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  name text NOT NULL,
  unit text NOT NULL DEFAULT 'kWh',
  tariff numeric(14,6) NOT NULL CHECK (tariff >= 0),
  multiplier numeric(12,4) NOT NULL DEFAULT 1 CHECK (multiplier > 0),
  opening_reading numeric(18,3) NOT NULL DEFAULT 0,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.res_meter_readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  meter_id uuid NOT NULL REFERENCES mfg.res_meters(id),
  read_on date NOT NULL,
  reading numeric(18,3) NOT NULL,
  previous numeric(18,3) NOT NULL,
  consumption numeric(18,3) NOT NULL CHECK (consumption >= 0),
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS res_meter_readings_idx ON mfg.res_meter_readings (tenant_id, meter_id, read_on);

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION mfg.res_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN RETURN projects.require_editor(p_tenant); END $$;

CREATE OR REPLACE FUNCTION mfg.res_site_check(p_tenant uuid, p_site uuid, p_required boolean DEFAULT true) RETURNS mfg.res_sites
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s mfg.res_sites;
BEGIN
  IF p_site IS NULL THEN
    IF p_required THEN RAISE EXCEPTION 'Choose a site'; END IF;
    RETURN NULL;
  END IF;
  SELECT * INTO s FROM mfg.res_sites WHERE id = p_site AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Site not found'; END IF;
  RETURN s;
END $$;

-- ---------------------------------------------------------------- overview (one call for the page)
CREATE OR REPLACE FUNCTION mfg.res_overview(p_tenant uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d1 date := COALESCE(p_from, date_trunc('month', current_date)::date); d2 date := COALESCE(p_to, current_date);
  my_role text := projects.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'from', d1, 'to', d2, 'can_post', my_role IN ('owner','admin'),
    'sites', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'kind', s.kind, 'unit', s.unit, 'unit_price', s.unit_price,
        'licence_ref', s.licence_ref, 'location', s.location, 'status', s.status, 'notes', s.notes,
        'period_qty', (SELECT COALESCE(sum(p.quantity),0) FROM mfg.res_production p WHERE p.site_id = s.id AND p.tenant_id = p_tenant AND p.log_date BETWEEN d1 AND d2),
        'period_value', (SELECT COALESCE(sum(p.value),0) FROM mfg.res_production p WHERE p.site_id = s.id AND p.tenant_id = p_tenant AND p.log_date BETWEEN d1 AND d2),
        'last_log', (SELECT max(p.log_date) FROM mfg.res_production p WHERE p.site_id = s.id AND p.tenant_id = p_tenant)) ORDER BY s.name)
      FROM mfg.res_sites s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'production', COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.log_date DESC, x.created_at DESC) FROM (
        SELECT p.id, p.site_id, s.name AS site, p.log_date, p.shift, p.quantity, p.unit, p.value, p.grade, p.notes, p.created_at,
          EXISTS (SELECT 1 FROM mfg.res_levy_lines l WHERE l.production_id = p.id) AS levied
        FROM mfg.res_production p JOIN mfg.res_sites s ON s.id = p.site_id
        WHERE p.tenant_id = p_tenant AND p.log_date BETWEEN d1 AND d2 LIMIT 500) x), '[]'::jsonb),
    'equipment', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'category', e.category, 'usage_hours', e.usage_hours, 'status', e.status,
        'period_hours', (SELECT COALESCE(sum(h.hours),0) FROM mfg.res_equipment_hours h WHERE h.equipment_id = e.id AND h.tenant_id = p_tenant AND h.log_date BETWEEN d1 AND d2),
        'next_service', (SELECT jsonb_build_object('name', m.name, 'hours_left', m.last_done_hours + m.every_hours - e.usage_hours)
           FROM mfg.maint_schedules m WHERE m.equipment_id = e.id AND m.tenant_id = p_tenant AND m.active AND m.every_hours IS NOT NULL
           ORDER BY m.last_done_hours + m.every_hours - e.usage_hours LIMIT 1),
        'open_requests', (SELECT count(*) FROM mfg.maint_requests r WHERE r.equipment_id = e.id AND r.tenant_id = p_tenant AND r.status IN ('new','in_progress'))) ORDER BY e.name)
      FROM mfg.equipment e WHERE e.tenant_id = p_tenant AND e.status = 'active'), '[]'::jsonb),
    'hours', COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.log_date DESC, x.created_at DESC) FROM (
        SELECT h.id, h.log_date, h.hours, h.operator, e.name AS equipment, s.name AS site, h.created_at
        FROM mfg.res_equipment_hours h JOIN mfg.equipment e ON e.id = h.equipment_id LEFT JOIN mfg.res_sites s ON s.id = h.site_id
        WHERE h.tenant_id = p_tenant AND h.log_date BETWEEN d1 AND d2 LIMIT 300) x), '[]'::jsonb),
    'incidents', COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.occurred_on DESC, x.created_at DESC) FROM (
        SELECT i.*, s.name AS site,
          COALESCE((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'action', a.action, 'owner_name', a.owner_name, 'due_on', a.due_on, 'done_on', a.done_on) ORDER BY a.created_at)
            FROM mfg.res_incident_actions a WHERE a.incident_id = i.id AND a.tenant_id = p_tenant), '[]'::jsonb) AS actions
        FROM mfg.res_incidents i LEFT JOIN mfg.res_sites s ON s.id = i.site_id WHERE i.tenant_id = p_tenant LIMIT 300) x), '[]'::jsonb),
    'safety', jsonb_build_object(
        'days_since_lost_time', (SELECT current_date - max(occurred_on) FROM mfg.res_incidents WHERE tenant_id = p_tenant AND lost_days > 0),
        'open', (SELECT count(*) FROM mfg.res_incidents WHERE tenant_id = p_tenant AND status = 'open'),
        'actions_overdue', (SELECT count(*) FROM mfg.res_incident_actions WHERE tenant_id = p_tenant AND done_on IS NULL AND due_on < current_date),
        'year_lost_days', (SELECT COALESCE(sum(lost_days),0) FROM mfg.res_incidents WHERE tenant_id = p_tenant AND occurred_on >= date_trunc('year', current_date))),
    'levy_rules', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'basis', r.basis, 'rate', r.rate, 'payable_to', r.payable_to,
        'active', r.active, 'site_id', r.site_id, 'site', s.name) ORDER BY r.name)
      FROM mfg.res_levy_rules r LEFT JOIN mfg.res_sites s ON s.id = r.site_id WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'levy_runs', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'period_from', r.period_from, 'period_to', r.period_to, 'total', r.total,
        'entry_id', r.entry_id, 'created_at', r.created_at) ORDER BY r.created_at DESC)
      FROM mfg.res_levy_runs r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'meters', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'unit', m.unit, 'tariff', m.tariff, 'multiplier', m.multiplier,
        'opening_reading', m.opening_reading, 'active', m.active, 'site_id', m.site_id, 'site', s.name, 'customer_id', m.customer_id, 'customer', c.name,
        'last_reading', (SELECT r.reading FROM mfg.res_meter_readings r WHERE r.meter_id = m.id ORDER BY r.read_on DESC, r.created_at DESC LIMIT 1),
        'last_read_on', (SELECT max(r.read_on) FROM mfg.res_meter_readings r WHERE r.meter_id = m.id),
        'unbilled', (SELECT COALESCE(sum(r.consumption),0) FROM mfg.res_meter_readings r WHERE r.meter_id = m.id AND r.invoice_id IS NULL)) ORDER BY c.name, m.name)
      FROM mfg.res_meters m JOIN accounting.customers c ON c.id = m.customer_id LEFT JOIN mfg.res_sites s ON s.id = m.site_id WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'readings', COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.read_on DESC, x.created_at DESC) FROM (
        SELECT r.id, r.meter_id, m.name AS meter, m.unit, r.read_on, r.reading, r.previous, r.consumption, r.invoice_id, r.created_at
        FROM mfg.res_meter_readings r JOIN mfg.res_meters m ON m.id = r.meter_id WHERE r.tenant_id = p_tenant LIMIT 200) x), '[]'::jsonb),
    'customers', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name) FROM accounting.customers c
      WHERE c.tenant_id = p_tenant AND COALESCE(c.is_active, true)), '[]'::jsonb)
  );
END $$;

-- ---------------------------------------------------------------- sites and production
CREATE OR REPLACE FUNCTION mfg.res_site_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Enter a name for the site'; END IF;
  IF COALESCE(trim(p_data->>'unit'),'') = '' THEN RAISE EXCEPTION 'Choose the unit this site produces in'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.res_sites (tenant_id, name, unit) VALUES (p_tenant, left(trim(p_data->>'name'),120), left(trim(p_data->>'unit'),20)) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.res_sites WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Site not found';
  END IF;
  UPDATE mfg.res_sites SET name = left(trim(p_data->>'name'),120), unit = left(trim(p_data->>'unit'),20),
    kind = COALESCE(NULLIF(p_data->>'kind',''),'mine'), unit_price = NULLIF(p_data->>'unit_price','')::numeric,
    licence_ref = NULLIF(trim(p_data->>'licence_ref'),''), location = NULLIF(trim(p_data->>'location'),''),
    status = COALESCE(NULLIF(p_data->>'status',''),'active'), notes = NULLIF(trim(p_data->>'notes'),'')
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_production_log(p_tenant uuid, p_site uuid, p_date date, p_quantity numeric,
  p_value numeric DEFAULT NULL, p_shift text DEFAULT NULL, p_grade text DEFAULT NULL, p_notes text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s mfg.res_sites; v uuid;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  s := mfg.res_site_check(p_tenant, p_site);
  IF p_quantity IS NULL OR p_quantity < 0 THEN RAISE EXCEPTION 'Enter how much was produced'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Production date cannot be in the future'; END IF;
  IF p_value IS NOT NULL AND p_value < 0 THEN RAISE EXCEPTION 'Value cannot be negative'; END IF;
  INSERT INTO mfg.res_production (tenant_id, site_id, log_date, shift, quantity, unit, value, grade, notes, created_by)
  VALUES (p_tenant, s.id, p_date, NULLIF(trim(p_shift),''), p_quantity, s.unit,
    round(COALESCE(p_value, p_quantity * COALESCE(s.unit_price, 0)), 2), NULLIF(trim(p_grade),''), NULLIF(trim(p_notes),''), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_production_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF EXISTS (SELECT 1 FROM mfg.res_levy_lines WHERE production_id = p_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Royalties have already been posted on this entry, so it cannot be removed. Log a correcting entry instead.';
  END IF;
  DELETE FROM mfg.res_production WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Entry not found'; END IF;
END $$;

-- ---------------------------------------------------------------- equipment hours (drives mfg maintenance by hours)
CREATE OR REPLACE FUNCTION mfg.res_hours_log(p_tenant uuid, p_equipment uuid, p_date date, p_hours numeric,
  p_site uuid DEFAULT NULL, p_operator text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE made int; total numeric;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, false);
  IF NOT EXISTS (SELECT 1 FROM mfg.equipment WHERE id = p_equipment AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  IF p_hours IS NULL OR p_hours <= 0 OR p_hours > 24 THEN RAISE EXCEPTION 'Running hours for one day must be between 0 and 24'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Date cannot be in the future'; END IF;
  INSERT INTO mfg.res_equipment_hours (tenant_id, equipment_id, site_id, log_date, hours, operator, created_by)
  VALUES (p_tenant, p_equipment, p_site, p_date, p_hours, NULLIF(trim(p_operator),''), auth.uid());
  UPDATE mfg.equipment SET usage_hours = COALESCE(usage_hours,0) + p_hours WHERE id = p_equipment AND tenant_id = p_tenant RETURNING usage_hours INTO total;
  made := mfg.plan_maintenance(p_tenant, 14);
  RETURN jsonb_build_object('usage_hours', total, 'maintenance_raised', made);
END $$;

-- ---------------------------------------------------------------- HSE incidents
CREATE OR REPLACE FUNCTION mfg.res_incident_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; st text := COALESCE(NULLIF(p_data->>'status',''),'open');
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF COALESCE(trim(p_data->>'title'),'') = '' THEN RAISE EXCEPTION 'Say briefly what happened'; END IF;
  IF NULLIF(p_data->>'occurred_on','') IS NULL OR (p_data->>'occurred_on')::date > current_date THEN RAISE EXCEPTION 'Enter the date it happened'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.res_incidents (tenant_id, occurred_on, title, created_by) VALUES (p_tenant, (p_data->>'occurred_on')::date, trim(p_data->>'title'), auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.res_incidents WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Incident not found';
  END IF;
  UPDATE mfg.res_incidents SET site_id = NULLIF(p_data->>'site_id','')::uuid, occurred_on = (p_data->>'occurred_on')::date,
    kind = COALESCE(NULLIF(p_data->>'kind',''),'injury'), severity = COALESCE(NULLIF(p_data->>'severity',''),'low'),
    people_hurt = COALESCE(NULLIF(p_data->>'people_hurt','')::int,0), lost_days = COALESCE(NULLIF(p_data->>'lost_days','')::int,0),
    title = left(trim(p_data->>'title'),200), description = NULLIF(trim(p_data->>'description'),''), root_cause = NULLIF(trim(p_data->>'root_cause'),''),
    reported_to_authority = COALESCE((p_data->>'reported_to_authority')::boolean, false),
    status = st, closed_on = CASE WHEN st = 'closed' THEN COALESCE(closed_on, current_date) END
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_incident_action(p_tenant uuid, p_incident uuid, p_action text, p_owner text DEFAULT NULL, p_due date DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM mfg.res_incidents WHERE id = p_incident AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Incident not found'; END IF;
  IF COALESCE(trim(p_action),'') = '' THEN RAISE EXCEPTION 'Describe the action'; END IF;
  INSERT INTO mfg.res_incident_actions (tenant_id, incident_id, action, owner_name, due_on)
  VALUES (p_tenant, p_incident, left(trim(p_action),500), NULLIF(trim(p_owner),''), p_due) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_incident_action_done(p_tenant uuid, p_action uuid, p_done boolean DEFAULT true) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  UPDATE mfg.res_incident_actions SET done_on = CASE WHEN p_done THEN current_date END WHERE id = p_action AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Action not found'; END IF;
END $$;

-- ---------------------------------------------------------------- royalties and levies
CREATE OR REPLACE FUNCTION mfg.res_levy_rule_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; r numeric := NULLIF(p_data->>'rate','')::numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the royalty or levy'; END IF;
  IF COALESCE(p_data->>'basis','') NOT IN ('per_unit','percent_of_value') THEN RAISE EXCEPTION 'Choose how it is worked out'; END IF;
  IF r IS NULL OR r < 0 THEN RAISE EXCEPTION 'Enter the rate your licence or agreement sets'; END IF;
  IF p_data->>'basis' = 'percent_of_value' AND r > 100 THEN RAISE EXCEPTION 'A percentage cannot be more than 100'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.res_levy_rules (tenant_id, name, basis, rate) VALUES (p_tenant, trim(p_data->>'name'), p_data->>'basis', r) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.res_levy_rules WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rule not found';
  ELSIF EXISTS (SELECT 1 FROM mfg.res_levy_lines WHERE rule_id = v) AND NOT EXISTS (SELECT 1 FROM mfg.res_levy_rules WHERE id = v AND basis = p_data->>'basis' AND rate = r) THEN
    RAISE EXCEPTION 'This rate has already been posted. Turn it off and add a new rule for the new rate, so past postings stay as they were.';
  END IF;
  UPDATE mfg.res_levy_rules SET name = left(trim(p_data->>'name'),120), basis = p_data->>'basis', rate = r,
    site_id = NULLIF(p_data->>'site_id','')::uuid, payable_to = NULLIF(trim(p_data->>'payable_to'),''),
    active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

-- Works out royalties on production in the period that has not been charged yet; posts only when p_post
CREATE OR REPLACE FUNCTION mfg.res_levy_run(p_tenant uuid, p_from date, p_to date, p_post boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE lines jsonb; tot numeric; run uuid; entry uuid; exp_acct uuid; liab_acct uuid;
BEGIN
  IF p_post THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_post THEN PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19030)); END IF;
  CREATE TEMP TABLE IF NOT EXISTS res_levy_calc (rule_id uuid, production_id uuid, amount numeric) ON COMMIT DROP;
  DELETE FROM res_levy_calc;
  INSERT INTO res_levy_calc
  SELECT r.id, p.id, round(CASE WHEN r.basis = 'per_unit' THEN p.quantity * r.rate ELSE p.value * r.rate / 100 END, 2)
  FROM mfg.res_levy_rules r JOIN mfg.res_production p ON p.tenant_id = r.tenant_id AND (r.site_id IS NULL OR r.site_id = p.site_id)
  WHERE r.tenant_id = p_tenant AND r.active AND p.log_date BETWEEN p_from AND p_to
    AND NOT EXISTS (SELECT 1 FROM mfg.res_levy_lines l WHERE l.rule_id = r.id AND l.production_id = p.id);
  SELECT COALESCE(sum(amount),0) INTO tot FROM res_levy_calc;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('rule', x.rule, 'site', x.site, 'basis', x.basis, 'rate', x.rate, 'quantity', x.qty, 'unit', x.unit, 'value', x.val, 'amount', x.amt, 'payable_to', x.payable_to) ORDER BY x.rule, x.site), '[]'::jsonb)
  INTO lines FROM (
    SELECT r.name AS rule, s.name AS site, r.basis, r.rate, r.payable_to, sum(p.quantity) qty, max(p.unit) unit, sum(p.value) val, sum(c.amount) amt
    FROM res_levy_calc c JOIN mfg.res_levy_rules r ON r.id = c.rule_id JOIN mfg.res_production p ON p.id = c.production_id JOIN mfg.res_sites s ON s.id = p.site_id
    GROUP BY r.id, r.name, s.name, r.basis, r.rate, r.payable_to) x;
  IF p_post THEN
    IF tot <= 0 THEN RAISE EXCEPTION 'Nothing to post for this period'; END IF;
    exp_acct := accounting.migration_ensure_account(p_tenant, '6450', 'Royalties and Levies', 'expense');
    liab_acct := accounting.migration_ensure_account(p_tenant, '2450', 'Royalties and Levies Payable', 'liability');
    INSERT INTO mfg.res_levy_runs (tenant_id, period_from, period_to, total, created_by) VALUES (p_tenant, p_from, p_to, tot, auth.uid()) RETURNING id INTO run;
    entry := accounting.insert_entry(p_tenant, LEAST(p_to, current_date), format('Royalties and levies on production %s to %s', p_from, p_to), 'accrual', run, NULL,
      jsonb_build_array(jsonb_build_object('account_id', exp_acct, 'debit', tot), jsonb_build_object('account_id', liab_acct, 'credit', tot)));
    UPDATE mfg.res_levy_runs SET entry_id = entry WHERE id = run;
    INSERT INTO mfg.res_levy_lines (tenant_id, run_id, rule_id, production_id, amount) SELECT p_tenant, run, rule_id, production_id, amount FROM res_levy_calc;
  END IF;
  DELETE FROM res_levy_calc;
  RETURN jsonb_build_object('total', tot, 'lines', lines, 'run_id', run, 'entry_id', entry, 'posted', p_post);
END $$;

-- ---------------------------------------------------------------- energy meters and offtaker invoicing
CREATE OR REPLACE FUNCTION mfg.res_meter_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; cust uuid := NULLIF(p_data->>'customer_id','')::uuid; t numeric := NULLIF(p_data->>'tariff','')::numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF cust IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the customer who buys from this meter'; END IF;
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the meter'; END IF;
  IF t IS NULL OR t < 0 THEN RAISE EXCEPTION 'Enter the agreed price per unit'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.res_meters (tenant_id, customer_id, name, tariff, opening_reading)
    VALUES (p_tenant, cust, trim(p_data->>'name'), t, COALESCE(NULLIF(p_data->>'opening_reading','')::numeric,0)) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.res_meters WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Meter not found';
  END IF;
  UPDATE mfg.res_meters SET customer_id = cust, name = left(trim(p_data->>'name'),120), tariff = t,
    site_id = NULLIF(p_data->>'site_id','')::uuid, unit = COALESCE(NULLIF(trim(p_data->>'unit'),''),'kWh'),
    multiplier = COALESCE(NULLIF(p_data->>'multiplier','')::numeric,1), active = COALESCE((p_data->>'active')::boolean, true),
    opening_reading = CASE WHEN EXISTS (SELECT 1 FROM mfg.res_meter_readings WHERE meter_id = v) THEN opening_reading
      ELSE COALESCE(NULLIF(p_data->>'opening_reading','')::numeric,0) END
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_meter_read(p_tenant uuid, p_meter uuid, p_date date, p_reading numeric) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m mfg.res_meters; prev numeric; prev_on date; used numeric;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO m FROM mfg.res_meters WHERE id = p_meter AND tenant_id = p_tenant FOR UPDATE;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Meter not found'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Reading date cannot be in the future'; END IF;
  SELECT reading, read_on INTO prev, prev_on FROM mfg.res_meter_readings WHERE meter_id = m.id ORDER BY read_on DESC, created_at DESC LIMIT 1;
  IF prev_on IS NOT NULL AND p_date < prev_on THEN RAISE EXCEPTION 'The last reading was on %. Enter readings in date order.', prev_on; END IF;
  prev := COALESCE(prev, m.opening_reading);
  IF p_reading IS NULL OR p_reading < prev THEN RAISE EXCEPTION 'The reading cannot be lower than the last one (%)', prev; END IF;
  used := round((p_reading - prev) * m.multiplier, 3);
  INSERT INTO mfg.res_meter_readings (tenant_id, meter_id, read_on, reading, previous, consumption, created_by)
  VALUES (p_tenant, m.id, p_date, p_reading, prev, used, auth.uid());
  RETURN jsonb_build_object('consumption', used, 'unit', m.unit, 'amount', round(used * m.tariff, 2));
END $$;

-- One invoice per customer for every unbilled reading on their meters (sent, so it posts to receivables and sales)
CREATE OR REPLACE FUNCTION mfg.res_energy_invoice(p_tenant uuid, p_customer uuid, p_due_days int DEFAULT 15) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE lines jsonb; inv uuid; d1 date; d2 date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || p_customer::text, 19031));
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  SELECT jsonb_agg(jsonb_build_object('description', left(format('%s: %s %s (readings %s to %s)', m.name, x.used, m.unit, x.d1, x.d2), 500),
           'quantity', x.used, 'unit_price', m.tariff) ORDER BY m.name), min(x.d1), max(x.d2)
  INTO lines, d1, d2
  FROM (SELECT r.meter_id, sum(r.consumption) used, min(r.read_on) d1, max(r.read_on) d2 FROM mfg.res_meter_readings r
        WHERE r.tenant_id = p_tenant AND r.invoice_id IS NULL AND r.consumption > 0 GROUP BY r.meter_id) x
  JOIN mfg.res_meters m ON m.id = x.meter_id AND m.customer_id = p_customer AND m.tenant_id = p_tenant;
  IF lines IS NULL THEN RAISE EXCEPTION 'No unbilled readings for this customer'; END IF;
  inv := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date + GREATEST(COALESCE(p_due_days,15),0), NULL, NULL, NULL,
    lines, left(format('Energy supplied %s to %s', d1, d2), 500), true);
  UPDATE mfg.res_meter_readings r SET invoice_id = inv
  FROM mfg.res_meters m WHERE m.id = r.meter_id AND m.customer_id = p_customer AND r.tenant_id = p_tenant AND r.invoice_id IS NULL;
  RETURN inv;
END $$;

-- =============================================================================================
-- Fishing and aquaculture (projects schema, next to the farm)
-- =============================================================================================
CREATE TABLE IF NOT EXISTS projects.vessels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  registration text,
  home_port text,
  crew_share_pct numeric(5,2) NOT NULL DEFAULT 50 CHECK (crew_share_pct BETWEEN 0 AND 100),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.fish_trips (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  vessel_id uuid NOT NULL REFERENCES projects.vessels(id),
  departed_on date NOT NULL,
  returned_on date,
  landing_port text,
  expenses numeric(14,2) NOT NULL DEFAULT 0 CHECK (expenses >= 0),
  crew_share_pct numeric(5,2) NOT NULL,
  status text NOT NULL DEFAULT 'at_sea' CHECK (status IN ('at_sea','landed','settled')),
  settled_entry_id uuid,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.fish_catch (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  trip_id uuid NOT NULL REFERENCES projects.fish_trips(id) ON DELETE CASCADE,
  species text NOT NULL,
  weight_kg numeric(12,2) NOT NULL CHECK (weight_kg >= 0),
  price_per_kg numeric(12,4) NOT NULL DEFAULT 0 CHECK (price_per_kg >= 0),
  landed_value numeric(14,2) GENERATED ALWAYS AS (round(weight_kg * price_per_kg, 2)) STORED,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.fish_crew (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  trip_id uuid NOT NULL REFERENCES projects.fish_trips(id) ON DELETE CASCADE,
  name text NOT NULL,
  role text,
  shares numeric(6,2) NOT NULL DEFAULT 1 CHECK (shares > 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS projects.aqua_units (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'pond' CHECK (kind IN ('pond','cage','tank','raceway','other')),
  size numeric(12,2),
  size_unit text NOT NULL DEFAULT 'm2',
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.aqua_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  unit_id uuid NOT NULL REFERENCES projects.aqua_units(id),
  species text NOT NULL,
  stocked_on date NOT NULL,
  stocked_count int NOT NULL CHECK (stocked_count > 0),
  stocked_avg_g numeric(10,2) NOT NULL DEFAULT 0 CHECK (stocked_avg_g >= 0),
  stock_cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (stock_cost >= 0),
  status text NOT NULL DEFAULT 'growing' CHECK (status IN ('growing','harvested','lost')),
  harvested_on date,
  harvested_kg numeric(12,2),
  harvest_item_id uuid REFERENCES inventory.items(id),
  cost_per_kg numeric(14,4),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.aqua_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  batch_id uuid NOT NULL REFERENCES projects.aqua_batches(id) ON DELETE CASCADE,
  log_date date NOT NULL,
  kind text NOT NULL CHECK (kind IN ('feed','mortality','sample','cost')),
  qty numeric(12,3) NOT NULL DEFAULT 0 CHECK (qty >= 0),
  cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  note text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS aqua_logs_batch_idx ON projects.aqua_logs (tenant_id, batch_id, log_date);

-- ---------------------------------------------------------------- fishing
CREATE OR REPLACE FUNCTION projects.fish_trip_figures(p_trip uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('gross', g.gross, 'catch_kg', g.kg, 'net', g.gross - t.expenses,
    'crew_pool', round(GREATEST(g.gross - t.expenses, 0) * t.crew_share_pct / 100, 2),
    'owner_share', round(GREATEST(g.gross - t.expenses, 0) - GREATEST(g.gross - t.expenses, 0) * t.crew_share_pct / 100, 2),
    'total_shares', c.shares,
    'per_share', CASE WHEN c.shares > 0 THEN round(GREATEST(g.gross - t.expenses, 0) * t.crew_share_pct / 100 / c.shares, 2) END)
  FROM projects.fish_trips t,
    LATERAL (SELECT COALESCE(sum(landed_value),0) gross, COALESCE(sum(weight_kg),0) kg FROM projects.fish_catch WHERE trip_id = t.id) g,
    LATERAL (SELECT COALESCE(sum(shares),0) shares FROM projects.fish_crew WHERE trip_id = t.id) c
  WHERE t.id = p_trip;
$$;

CREATE OR REPLACE FUNCTION projects.fishing_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE my_role text := projects.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_post', my_role IN ('owner','admin'),
    'vessels', COALESCE((SELECT jsonb_agg(row_to_json(v)::jsonb ORDER BY v.name) FROM projects.vessels v WHERE v.tenant_id = p_tenant), '[]'::jsonb),
    'trips', COALESCE((SELECT jsonb_agg(x ORDER BY x->>'departed_on' DESC) FROM (
      SELECT row_to_json(t)::jsonb || jsonb_build_object('vessel', v.name) || projects.fish_trip_figures(t.id)
        || jsonb_build_object(
          'catch', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'species', c.species, 'weight_kg', c.weight_kg, 'price_per_kg', c.price_per_kg, 'landed_value', c.landed_value) ORDER BY c.created_at)
            FROM projects.fish_catch c WHERE c.trip_id = t.id), '[]'::jsonb),
          'crew', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'role', c.role, 'shares', c.shares) ORDER BY c.created_at)
            FROM projects.fish_crew c WHERE c.trip_id = t.id), '[]'::jsonb)) AS x
      FROM projects.fish_trips t JOIN projects.vessels v ON v.id = t.vessel_id WHERE t.tenant_id = p_tenant LIMIT 300) s), '[]'::jsonb),
    'species_year', COALESCE((SELECT jsonb_agg(jsonb_build_object('species', species, 'kg', kg, 'value', val) ORDER BY val DESC) FROM (
      SELECT c.species, sum(c.weight_kg) kg, sum(c.landed_value) val FROM projects.fish_catch c JOIN projects.fish_trips t ON t.id = c.trip_id
      WHERE c.tenant_id = p_tenant AND t.departed_on >= date_trunc('year', current_date) GROUP BY c.species) s), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.vessel_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Enter the vessel name'; END IF;
  IF v IS NULL THEN INSERT INTO projects.vessels (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.vessels WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vessel not found'; END IF;
  UPDATE projects.vessels SET name = left(trim(p_data->>'name'),120), registration = NULLIF(trim(p_data->>'registration'),''),
    home_port = NULLIF(trim(p_data->>'home_port'),''), crew_share_pct = COALESCE(NULLIF(p_data->>'crew_share_pct','')::numeric, 50),
    active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_trip_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; ves projects.vessels; t projects.fish_trips;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO ves FROM projects.vessels WHERE id = NULLIF(p_data->>'vessel_id','')::uuid AND tenant_id = p_tenant;
  IF ves.id IS NULL THEN RAISE EXCEPTION 'Choose the vessel'; END IF;
  IF NULLIF(p_data->>'departed_on','') IS NULL THEN RAISE EXCEPTION 'Enter the departure date'; END IF;
  IF NULLIF(p_data->>'returned_on','')::date < (p_data->>'departed_on')::date THEN RAISE EXCEPTION 'Return date is before departure'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.fish_trips (tenant_id, vessel_id, departed_on, crew_share_pct, created_by)
    VALUES (p_tenant, ves.id, (p_data->>'departed_on')::date, ves.crew_share_pct, auth.uid()) RETURNING id INTO v;
  ELSE
    SELECT * INTO t FROM projects.fish_trips WHERE id = v AND tenant_id = p_tenant;
    IF t.id IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
    IF t.status = 'settled' THEN RAISE EXCEPTION 'This trip is settled and can no longer change'; END IF;
  END IF;
  UPDATE projects.fish_trips SET vessel_id = ves.id, departed_on = (p_data->>'departed_on')::date, returned_on = NULLIF(p_data->>'returned_on','')::date,
    landing_port = NULLIF(trim(p_data->>'landing_port'),''), expenses = COALESCE(NULLIF(p_data->>'expenses','')::numeric,0),
    crew_share_pct = COALESCE(NULLIF(p_data->>'crew_share_pct','')::numeric, crew_share_pct),
    status = CASE WHEN NULLIF(p_data->>'returned_on','') IS NOT NULL THEN 'landed' ELSE 'at_sea' END,
    notes = NULLIF(trim(p_data->>'notes'),'')
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_trip_open(p_tenant uuid, p_trip uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE st text;
BEGIN
  SELECT status INTO st FROM projects.fish_trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF st IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF st = 'settled' THEN RAISE EXCEPTION 'This trip is settled and can no longer change'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_catch_add(p_tenant uuid, p_trip uuid, p_species text, p_weight_kg numeric, p_price_per_kg numeric DEFAULT 0) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  PERFORM projects.fish_trip_open(p_tenant, p_trip);
  IF COALESCE(trim(p_species),'') = '' THEN RAISE EXCEPTION 'Enter the species'; END IF;
  IF p_weight_kg IS NULL OR p_weight_kg < 0 THEN RAISE EXCEPTION 'Enter the weight'; END IF;
  INSERT INTO projects.fish_catch (tenant_id, trip_id, species, weight_kg, price_per_kg)
  VALUES (p_tenant, p_trip, left(trim(p_species),80), p_weight_kg, COALESCE(p_price_per_kg,0)) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_crew_add(p_tenant uuid, p_trip uuid, p_name text, p_shares numeric DEFAULT 1, p_role text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  PERFORM projects.fish_trip_open(p_tenant, p_trip);
  IF COALESCE(trim(p_name),'') = '' THEN RAISE EXCEPTION 'Enter the crew member''s name'; END IF;
  IF p_shares IS NULL OR p_shares <= 0 THEN RAISE EXCEPTION 'Shares must be more than zero'; END IF;
  INSERT INTO projects.fish_crew (tenant_id, trip_id, name, role, shares) VALUES (p_tenant, p_trip, left(trim(p_name),120), NULLIF(trim(p_role),''), p_shares) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_line_remove(p_tenant uuid, p_kind text, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tr uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_kind = 'catch' THEN SELECT trip_id INTO tr FROM projects.fish_catch WHERE id = p_id AND tenant_id = p_tenant;
  ELSE SELECT trip_id INTO tr FROM projects.fish_crew WHERE id = p_id AND tenant_id = p_tenant; END IF;
  IF tr IS NULL THEN RAISE EXCEPTION 'Line not found'; END IF;
  PERFORM projects.fish_trip_open(p_tenant, tr);
  IF p_kind = 'catch' THEN DELETE FROM projects.fish_catch WHERE id = p_id; ELSE DELETE FROM projects.fish_crew WHERE id = p_id; END IF;
END $$;

-- Settles the trip: the crew pool is posted as wages owed (Dr Salaries and Wages, Cr Wages Payable). Owner/admin only.
CREATE OR REPLACE FUNCTION projects.fish_trip_settle(p_tenant uuid, p_trip uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.fish_trips; f jsonb; pool numeric; entry uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM projects.fish_trips WHERE id = p_trip AND tenant_id = p_tenant FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status = 'settled' THEN RAISE EXCEPTION 'This trip is already settled'; END IF;
  IF t.status <> 'landed' THEN RAISE EXCEPTION 'Enter the return date before settling'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.fish_crew WHERE trip_id = t.id) THEN RAISE EXCEPTION 'Add the crew and their shares first'; END IF;
  f := projects.fish_trip_figures(t.id);
  pool := (f->>'crew_pool')::numeric;
  IF pool > 0 THEN
    entry := accounting.insert_entry(p_tenant, COALESCE(t.returned_on, current_date),
      format('Crew shares, %s trip %s to %s', (SELECT name FROM projects.vessels WHERE id = t.vessel_id), t.departed_on, t.returned_on),
      'accrual', t.id, NULL, accounting.transfer_lines(p_tenant, '6200', '2500', pool));
  END IF;
  UPDATE projects.fish_trips SET status = 'settled', settled_entry_id = entry WHERE id = t.id;
  RETURN f || jsonb_build_object('entry_id', entry);
END $$;

-- ---------------------------------------------------------------- aquaculture
CREATE OR REPLACE FUNCTION projects.aqua_batch_figures(p_batch uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('feed_kg', l.feed, 'mortality', l.dead, 'alive', b.stocked_count - l.dead,
    'survival_pct', round((b.stocked_count - l.dead)::numeric * 100 / b.stocked_count, 1),
    'avg_g', COALESCE(l.last_avg, b.stocked_avg_g),
    'biomass_kg', round(CASE WHEN b.status = 'harvested' THEN b.harvested_kg ELSE (b.stocked_count - l.dead) * COALESCE(l.last_avg, b.stocked_avg_g) / 1000 END, 2),
    'stocked_kg', round(b.stocked_count * b.stocked_avg_g / 1000, 2),
    'total_cost', b.stock_cost + l.cost,
    'fcr', CASE WHEN (CASE WHEN b.status = 'harvested' THEN b.harvested_kg ELSE (b.stocked_count - l.dead) * COALESCE(l.last_avg, b.stocked_avg_g) / 1000 END)
                     - b.stocked_count * b.stocked_avg_g / 1000 > 0 AND l.feed > 0
           THEN round(l.feed / ((CASE WHEN b.status = 'harvested' THEN b.harvested_kg ELSE (b.stocked_count - l.dead) * COALESCE(l.last_avg, b.stocked_avg_g) / 1000 END)
                     - b.stocked_count * b.stocked_avg_g / 1000), 2) END)
  FROM projects.aqua_batches b,
    LATERAL (SELECT COALESCE(sum(qty) FILTER (WHERE kind = 'feed'),0) feed, COALESCE(sum(qty) FILTER (WHERE kind = 'mortality'),0)::int dead,
      COALESCE(sum(cost),0) cost,
      (SELECT qty FROM projects.aqua_logs s WHERE s.batch_id = b.id AND s.kind = 'sample' ORDER BY s.log_date DESC, s.created_at DESC LIMIT 1) last_avg
      FROM projects.aqua_logs WHERE batch_id = b.id) l
  WHERE b.id = p_batch;
$$;

CREATE OR REPLACE FUNCTION projects.aqua_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE my_role text := projects.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_post', my_role IN ('owner','admin'),
    'units', COALESCE((SELECT jsonb_agg(row_to_json(u)::jsonb ORDER BY u.name) FROM projects.aqua_units u WHERE u.tenant_id = p_tenant), '[]'::jsonb),
    'batches', COALESCE((SELECT jsonb_agg(x ORDER BY x->>'stocked_on' DESC) FROM (
      SELECT row_to_json(b)::jsonb || jsonb_build_object('unit', u.name, 'item', i.name) || projects.aqua_batch_figures(b.id)
        || jsonb_build_object('logs', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'log_date', l.log_date, 'kind', l.kind, 'qty', l.qty, 'cost', l.cost, 'note', l.note) ORDER BY l.log_date DESC, l.created_at DESC)
          FROM projects.aqua_logs l WHERE l.batch_id = b.id), '[]'::jsonb)) AS x
      FROM projects.aqua_batches b JOIN projects.aqua_units u ON u.id = b.unit_id LEFT JOIN inventory.items i ON i.id = b.harvest_item_id
      WHERE b.tenant_id = p_tenant LIMIT 300) s), '[]'::jsonb),
    'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'unit', i.unit) ORDER BY i.name) FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_unit_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the pond or cage'; END IF;
  IF v IS NULL THEN INSERT INTO projects.aqua_units (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.aqua_units WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pond or cage not found'; END IF;
  UPDATE projects.aqua_units SET name = left(trim(p_data->>'name'),120), kind = COALESCE(NULLIF(p_data->>'kind',''),'pond'),
    size = NULLIF(p_data->>'size','')::numeric, size_unit = COALESCE(NULLIF(p_data->>'size_unit',''),'m2'),
    active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_batch_stock(p_tenant uuid, p_unit uuid, p_species text, p_stocked_on date, p_count int,
  p_avg_g numeric DEFAULT 0, p_cost numeric DEFAULT 0, p_notes text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.aqua_units WHERE id = p_unit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pond or cage not found'; END IF;
  IF COALESCE(trim(p_species),'') = '' THEN RAISE EXCEPTION 'Enter the species'; END IF;
  IF p_count IS NULL OR p_count <= 0 THEN RAISE EXCEPTION 'Enter how many were stocked'; END IF;
  IF p_stocked_on IS NULL OR p_stocked_on > current_date THEN RAISE EXCEPTION 'Enter the stocking date'; END IF;
  IF COALESCE(p_avg_g,0) < 0 OR COALESCE(p_cost,0) < 0 THEN RAISE EXCEPTION 'Weight and cost cannot be negative'; END IF;
  INSERT INTO projects.aqua_batches (tenant_id, unit_id, species, stocked_on, stocked_count, stocked_avg_g, stock_cost, notes, created_by)
  VALUES (p_tenant, p_unit, left(trim(p_species),80), p_stocked_on, p_count, COALESCE(p_avg_g,0), COALESCE(p_cost,0), NULLIF(trim(p_notes),''), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

-- kind: feed (qty = kg, cost = what it cost), mortality (qty = number dead), sample (qty = average weight in grams), cost (other costs)
CREATE OR REPLACE FUNCTION projects.aqua_log_add(p_tenant uuid, p_batch uuid, p_kind text, p_date date, p_qty numeric DEFAULT 0, p_cost numeric DEFAULT 0, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b projects.aqua_batches; alive int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO b FROM projects.aqua_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF b.status <> 'growing' THEN RAISE EXCEPTION 'This batch is closed'; END IF;
  IF p_kind NOT IN ('feed','mortality','sample','cost') THEN RAISE EXCEPTION 'Choose what you are logging'; END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < b.stocked_on THEN RAISE EXCEPTION 'Date must be between stocking and today'; END IF;
  IF COALESCE(p_qty,0) < 0 OR COALESCE(p_cost,0) < 0 THEN RAISE EXCEPTION 'Amounts cannot be negative'; END IF;
  IF p_kind = 'mortality' THEN
    IF p_qty <> trunc(p_qty) OR p_qty <= 0 THEN RAISE EXCEPTION 'Enter how many died as a whole number'; END IF;
    alive := ((projects.aqua_batch_figures(b.id))->>'alive')::int;
    IF p_qty > alive THEN RAISE EXCEPTION 'Only % are left in this batch', alive; END IF;
  ELSIF p_kind IN ('feed','sample') AND COALESCE(p_qty,0) <= 0 THEN RAISE EXCEPTION 'Enter the amount';
  ELSIF p_kind = 'cost' AND COALESCE(p_cost,0) <= 0 THEN RAISE EXCEPTION 'Enter the cost';
  END IF;
  INSERT INTO projects.aqua_logs (tenant_id, batch_id, log_date, kind, qty, cost, note, created_by)
  VALUES (p_tenant, b.id, p_date, p_kind, COALESCE(p_qty,0), COALESCE(p_cost,0), NULLIF(trim(p_note),''), auth.uid());
  RETURN projects.aqua_batch_figures(b.id);
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_log_remove(p_tenant uuid, p_log uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF EXISTS (SELECT 1 FROM projects.aqua_logs l JOIN projects.aqua_batches b ON b.id = l.batch_id WHERE l.id = p_log AND l.tenant_id = p_tenant AND b.status <> 'growing') THEN
    RAISE EXCEPTION 'This batch is closed';
  END IF;
  DELETE FROM projects.aqua_logs WHERE id = p_log AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Log line not found'; END IF;
END $$;

-- Harvest: whole kilograms go into the chosen stock item at the batch's full cost per kg
-- (stock posting Dr Inventory, Cr Stock Adjustments moves the already-expensed feed and seed cost into stock).
CREATE OR REPLACE FUNCTION projects.aqua_harvest(p_tenant uuid, p_batch uuid, p_kg numeric, p_item uuid, p_date date DEFAULT current_date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b projects.aqua_batches; whole int; total numeric; per_kg numeric; f jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM projects.aqua_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF b.status <> 'growing' THEN RAISE EXCEPTION 'This batch has already been closed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the stock item to receive the harvest into'; END IF;
  whole := round(p_kg)::int;
  IF p_kg IS NULL OR whole <= 0 THEN RAISE EXCEPTION 'Enter the harvested weight in kg'; END IF;
  total := ((projects.aqua_batch_figures(b.id))->>'total_cost')::numeric;
  per_kg := round(total / whole, 4);
  PERFORM inventory.adjust_stock(p_tenant, p_item, whole, format('Harvest: %s batch stocked %s', b.species, b.stocked_on), per_kg, false, NULL);
  UPDATE projects.aqua_batches SET status = 'harvested', harvested_on = COALESCE(p_date, current_date), harvested_kg = p_kg,
    harvest_item_id = p_item, cost_per_kg = per_kg WHERE id = b.id;
  f := projects.aqua_batch_figures(b.id);
  RETURN f || jsonb_build_object('stocked_kg_into_item', whole, 'cost_per_kg', per_kg);
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_batch_lost(p_tenant uuid, p_batch uuid, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.aqua_batches SET status = 'lost', notes = concat_ws(E'\n', notes, NULLIF(trim(p_note),''))
  WHERE id = p_batch AND tenant_id = p_tenant AND status = 'growing';
  IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found or already closed'; END IF;
END $$;

-- =============================================================================================
-- RLS and grants: tables are reached only through the functions above
-- =============================================================================================
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['mfg.res_sites','mfg.res_production','mfg.res_equipment_hours','mfg.res_incidents','mfg.res_incident_actions',
    'mfg.res_levy_rules','mfg.res_levy_runs','mfg.res_levy_lines','mfg.res_meters','mfg.res_meter_readings',
    'projects.vessels','projects.fish_trips','projects.fish_catch','projects.fish_crew','projects.aqua_units','projects.aqua_batches','projects.aqua_logs'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'mfg' AND p.proname LIKE 'res\_%')
       OR (n.nspname = 'projects' AND (p.proname LIKE 'fish\_%' OR p.proname LIKE 'aqua\_%' OR p.proname IN ('vessel_save','fishing_overview')))
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname NOT IN ('res_editor','res_site_check','fish_trip_figures','fish_trip_open','aqua_batch_figures') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
