-- 7050: Field service reports and machine alerts
--  1. field.reports_v2: measured first-time fix (no return visit to the same unit or customer within N days),
--     repeat visits, technician utilisation (time on jobs against each technician's working hours),
--     agreement target misses and escalations, average response and travel time, per technician.
--     field.reports is left as it was.
--  2. Machine alerts: machines send readings with a company device key (only a hash is stored).
--     Alert rules per unit or per kind of unit open one job (source 'alert') and notify owners and admins.
--     A reading of the unit's meter also moves the meter, so service plans by meter (7000) keep working.
-- No AI. Nothing happens until a company makes a device key and a rule.

BEGIN;

-- ============================================================ 1. Reports
CREATE OR REPLACE FUNCTION field.reports_v2(p_tenant uuid, p_from date, p_to date, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  zone text := field.zone(p_tenant);
  v_from timestamptz := p_from::timestamp AT TIME ZONE zone;
  v_to timestamptz := (p_to + 1)::timestamp AT TIME ZONE zone;
  v_days int := coalesce(p_days, 30);
BEGIN
  PERFORM field.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 731 THEN
    RAISE EXCEPTION 'Choose a date range of up to two years';
  END IF;
  IF v_days < 1 OR v_days > 180 THEN RAISE EXCEPTION 'The return visit window must be between 1 and 180 days'; END IF;
  RETURN (
    WITH done AS (
      SELECT j.* FROM field.jobs j
      WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND j.completed_at >= v_from AND j.completed_at < v_to
    ), back AS (
      -- A later job for the same unit or the same customer within the window is a return visit.
      -- Planned visits (service plans, agreements) are not counted as returns.
      SELECT d.id AS done_id, k.id AS back_id
      FROM done d JOIN field.jobs k ON k.tenant_id = p_tenant AND k.id <> d.id AND k.status <> 'cancelled'
        AND k.source NOT IN ('plan', 'agreement')
        AND k.created_at > d.completed_at AND k.created_at <= d.completed_at + v_days * interval '1 day'
        AND (k.follow_up_of = d.id
          OR (d.customer_id IS NOT NULL AND k.customer_id = d.customer_id)
          OR (d.customer_id IS NULL AND k.customer_id IS NULL AND lower(btrim(k.customer_name)) = lower(btrim(d.customer_name)))
          OR EXISTS (SELECT 1 FROM field.job_equipment a JOIN field.job_equipment b ON b.equipment_id = a.equipment_id
                     WHERE a.job_id = d.id AND b.job_id = k.id))
    ), d2 AS (
      SELECT d.*, NOT EXISTS (SELECT 1 FROM back b WHERE b.done_id = d.id) AS fixed,
        CASE WHEN d.arrived_at IS NOT NULL AND d.completed_at > d.arrived_at
          THEN extract(epoch FROM d.completed_at - d.arrived_at) / 60 END AS on_job,
        CASE WHEN d.travel_at IS NOT NULL AND d.arrived_at > d.travel_at AND d.arrived_at - d.travel_at < interval '12 hours'
          THEN extract(epoch FROM d.arrived_at - d.travel_at) / 60 END AS travel,
        CASE WHEN d.arrived_at IS NOT NULL AND d.arrived_at > d.created_at
          THEN extract(epoch FROM d.arrived_at - d.created_at) / 60 END AS response
      FROM done d
    ), sla AS (
      SELECT j.technician_id, field.sla_state(j) AS state FROM field.jobs j
      WHERE j.tenant_id = p_tenant AND j.status <> 'cancelled' AND (j.response_due IS NOT NULL OR j.resolve_due IS NOT NULL)
        AND j.created_at >= v_from AND j.created_at < v_to
    ), esc AS (
      SELECT e.*, j.technician_id FROM field.sla_escalations e JOIN field.jobs j ON j.id = e.job_id
      WHERE e.tenant_id = p_tenant AND e.created_at >= v_from AND e.created_at < v_to
    ), cal AS (
      SELECT gs::date AS d, extract(isodow FROM gs)::smallint AS dow FROM generate_series(p_from, p_to, interval '1 day') gs
    ), avail AS (
      -- Working minutes from each technician's own hours and days; 8 hours a day when the hours make no sense
      SELECT t.id AS technician_id, sum(CASE WHEN t.work_end > t.work_start
          THEN extract(epoch FROM t.work_end - t.work_start) / 60 ELSE 480 END) AS minutes
      FROM field.technicians t JOIN cal c ON c.dow = ANY (coalesce(nullif(t.work_days, '{}'), '{1,2,3,4,5}'::smallint[]))
      WHERE t.tenant_id = p_tenant AND t.active
      GROUP BY t.id
    ), per_tech AS (
      SELECT t.id, t.display_name,
        (SELECT count(*) FROM d2 WHERE d2.technician_id = t.id) AS completed,
        (SELECT round(100.0 * count(*) FILTER (WHERE fixed) / nullif(count(*), 0), 1) FROM d2 WHERE d2.technician_id = t.id) AS ftf,
        (SELECT count(DISTINCT b.back_id) FROM back b JOIN done d ON d.id = b.done_id WHERE d.technician_id = t.id) AS repeats,
        (SELECT coalesce(round(sum(on_job)), 0) FROM d2 WHERE d2.technician_id = t.id) AS on_job,
        (SELECT coalesce(round(sum(travel)), 0) FROM d2 WHERE d2.technician_id = t.id) AS travel,
        (SELECT round(avg(travel)) FROM d2 WHERE d2.technician_id = t.id) AS avg_travel,
        (SELECT round(avg(response)) FROM d2 WHERE d2.technician_id = t.id) AS avg_response,
        (SELECT count(*) FROM sla WHERE sla.technician_id = t.id AND state = 'breached') AS breaches,
        coalesce((SELECT round(minutes) FROM avail a WHERE a.technician_id = t.id), 0) AS available
      FROM field.technicians t WHERE t.tenant_id = p_tenant
    )
    SELECT jsonb_build_object(
      'from', p_from, 'to', p_to, 'return_days', v_days,
      'completed', (SELECT count(*) FROM d2),
      'first_time_fix', (SELECT round(100.0 * count(*) FILTER (WHERE fixed) / nullif(count(*), 0), 1) FROM d2),
      'repeat_visits', (SELECT count(DISTINCT back_id) FROM back),
      'jobs_with_return', (SELECT count(DISTINCT done_id) FROM back),
      'avg_response_minutes', (SELECT round(avg(response)) FROM d2),
      'avg_travel_minutes', (SELECT round(avg(travel)) FROM d2),
      'on_job_minutes', (SELECT coalesce(round(sum(on_job)), 0) FROM d2),
      'travel_minutes', (SELECT coalesce(round(sum(travel)), 0) FROM d2),
      'available_minutes', (SELECT coalesce(round(sum(minutes)), 0) FROM avail),
      'utilisation', (SELECT round(100.0 * (SELECT coalesce(sum(on_job), 0) + coalesce(sum(travel), 0) FROM d2)
          / nullif((SELECT sum(minutes) FROM avail), 0), 1)),
      'sla', (SELECT jsonb_build_object(
          'tracked', count(*),
          'breached', count(*) FILTER (WHERE state = 'breached'),
          'at_risk', count(*) FILTER (WHERE state = 'at_risk'),
          'escalations', (SELECT count(*) FROM esc),
          'escalations_open', (SELECT count(*) FROM esc WHERE acknowledged_at IS NULL)) FROM sla),
      'by_technician', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'technician_id', p.id, 'name', p.display_name, 'completed', p.completed, 'first_time_fix', p.ftf,
          'repeat_visits', p.repeats, 'on_job_minutes', p.on_job, 'travel_minutes', p.travel, 'available_minutes', p.available,
          'utilisation', round(100.0 * (p.on_job + p.travel) / nullif(p.available, 0), 1),
          'avg_response_minutes', p.avg_response, 'avg_travel_minutes', p.avg_travel, 'sla_breaches', p.breaches)
          ORDER BY p.completed DESC, lower(p.display_name))
        FROM per_tech p WHERE p.completed > 0 OR p.breaches > 0 OR p.available > 0), '[]'))
  );
END $function$;

-- ============================================================ 2. Machine alerts
ALTER TABLE field.jobs DROP CONSTRAINT IF EXISTS jobs_source_check;
ALTER TABLE field.jobs ADD CONSTRAINT jobs_source_check
  CHECK (source = ANY (ARRAY['manual','deal','ticket','agreement','follow_up','online','plan','portal','alert']));

CREATE TABLE IF NOT EXISTS field.device_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  key_hash text NOT NULL UNIQUE,
  key_hint text NOT NULL,
  last_used_at timestamptz,
  revoked_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS device_keys_tenant_idx ON field.device_keys (tenant_id);

CREATE TABLE IF NOT EXISTS field.alert_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  equipment_id uuid REFERENCES field.equipment(id) ON DELETE CASCADE,
  equipment_kind text CHECK (equipment_kind IS NULL OR length(equipment_kind) <= 120),
  metric text NOT NULL CHECK (metric ~ '^[a-z0-9_.-]{1,60}$'),
  operator text NOT NULL CHECK (operator IN ('>', '>=', '<', '<=', '=')),
  threshold numeric NOT NULL,
  severity text NOT NULL DEFAULT 'warning' CHECK (severity IN ('info', 'warning', 'critical')),
  cooldown_minutes integer NOT NULL DEFAULT 60 CHECK (cooldown_minutes BETWEEN 0 AND 43200),
  job_type_id uuid REFERENCES field.job_types(id) ON DELETE SET NULL,
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((equipment_id IS NULL) <> (equipment_kind IS NULL))
);
CREATE INDEX IF NOT EXISTS alert_rules_tenant_idx ON field.alert_rules (tenant_id, metric) WHERE active;

CREATE TABLE IF NOT EXISTS field.device_readings (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  equipment_id uuid NOT NULL REFERENCES field.equipment(id) ON DELETE CASCADE,
  device_key_id uuid REFERENCES field.device_keys(id) ON DELETE SET NULL,
  metric text NOT NULL,
  value numeric NOT NULL,
  read_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS device_readings_unit_idx ON field.device_readings (equipment_id, metric, read_at DESC);

CREATE TABLE IF NOT EXISTS field.machine_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id uuid REFERENCES field.alert_rules(id) ON DELETE SET NULL,
  equipment_id uuid NOT NULL REFERENCES field.equipment(id) ON DELETE CASCADE,
  metric text NOT NULL,
  value numeric NOT NULL,
  message text NOT NULL,
  severity text NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('job_opened', 'job_already_open')),
  job_id uuid REFERENCES field.jobs(id) ON DELETE SET NULL,
  read_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS machine_alerts_rule_idx ON field.machine_alerts (rule_id, equipment_id, created_at DESC);
CREATE INDEX IF NOT EXISTS machine_alerts_tenant_idx ON field.machine_alerts (tenant_id, created_at DESC);

DO $rls$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['device_keys', 'alert_rules', 'device_readings', 'machine_alerts'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON field.%I FOR SELECT USING (field.is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM anon, authenticated', t);
    IF t <> 'device_keys' THEN EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t); END IF;
  END LOOP;
END $rls$;

CREATE OR REPLACE FUNCTION field.device_key_hash(p_key text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT encode(extensions.digest(convert_to(coalesce(p_key, ''), 'UTF8'), 'sha256'), 'hex')
$function$;

-- Manager: make a key. The key itself is returned once and never stored.
CREATE OR REPLACE FUNCTION field.create_device_key(p_tenant uuid, p_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_key text := 'fdk_' || encode(extensions.gen_random_bytes(24), 'hex');
  v_id uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Name the key, for example the gateway or site it is for'; END IF;
  IF (SELECT count(*) FROM field.device_keys WHERE tenant_id = p_tenant AND revoked_at IS NULL) >= 50 THEN
    RAISE EXCEPTION 'A company can have up to 50 working device keys. Turn off one you no longer use';
  END IF;
  INSERT INTO field.device_keys (tenant_id, name, key_hash, key_hint)
  VALUES (p_tenant, left(btrim(p_name), 80), field.device_key_hash(v_key), right(v_key, 4))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'key', v_key);
END $function$;

CREATE OR REPLACE FUNCTION field.revoke_device_key(p_tenant uuid, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  UPDATE field.device_keys SET revoked_at = coalesce(revoked_at, now()) WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Device key not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $function$;

CREATE OR REPLACE FUNCTION field.save_alert_rule(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_unit uuid := nullif(p_data->>'equipment_id', '')::uuid;
  v_kind text := nullif(btrim(coalesce(p_data->>'equipment_kind', '')), '');
  v_metric text := lower(btrim(coalesce(p_data->>'metric', '')));
  v_op text := coalesce(p_data->>'operator', '');
  v_threshold numeric := nullif(p_data->>'threshold', '')::numeric;
  v_severity text := coalesce(nullif(p_data->>'severity', ''), 'warning');
  v_cooldown int := coalesce(nullif(p_data->>'cooldown_minutes', '')::int, 60);
  v_type uuid := nullif(p_data->>'job_type_id', '')::uuid;
  r field.alert_rules;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the rule'; END IF;
  IF (v_unit IS NULL) = (v_kind IS NULL) THEN RAISE EXCEPTION 'Choose one unit or one kind of unit'; END IF;
  IF v_unit IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.equipment WHERE id = v_unit AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Equipment not found';
  END IF;
  IF v_metric !~ '^[a-z0-9_.-]{1,60}$' THEN RAISE EXCEPTION 'The reading name can use letters, numbers, dots, dashes and underscores'; END IF;
  IF v_op NOT IN ('>', '>=', '<', '<=', '=') THEN RAISE EXCEPTION 'Choose above, below or equal to'; END IF;
  IF v_threshold IS NULL THEN RAISE EXCEPTION 'Enter the limit'; END IF;
  IF v_severity NOT IN ('info', 'warning', 'critical') THEN RAISE EXCEPTION 'Choose how serious it is'; END IF;
  IF v_cooldown < 0 OR v_cooldown > 43200 THEN RAISE EXCEPTION 'The quiet time must be between 0 minutes and 30 days'; END IF;
  IF v_type IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.job_types WHERE id = v_type AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Job type not found';
  END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM field.alert_rules WHERE tenant_id = p_tenant) >= 500 THEN RAISE EXCEPTION 'A company can have up to 500 alert rules'; END IF;
    INSERT INTO field.alert_rules (tenant_id, name, equipment_id, equipment_kind, metric, operator, threshold, severity, cooldown_minutes, job_type_id, active)
    VALUES (p_tenant, left(v_name, 120), v_unit, left(v_kind, 120), v_metric, v_op, v_threshold, v_severity, v_cooldown, v_type,
      coalesce((p_data->>'active')::boolean, true))
    RETURNING * INTO r;
  ELSE
    UPDATE field.alert_rules SET name = left(v_name, 120), equipment_id = v_unit, equipment_kind = left(v_kind, 120), metric = v_metric,
      operator = v_op, threshold = v_threshold, severity = v_severity, cooldown_minutes = v_cooldown, job_type_id = v_type,
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN to_jsonb(r);
END $function$;

CREATE OR REPLACE FUNCTION field.delete_alert_rule(p_tenant uuid, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.alert_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $function$;

CREATE OR REPLACE FUNCTION field.list_machine_alerts(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'keys', coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'hint', k.key_hint, 'last_used_at', k.last_used_at,
        'revoked_at', k.revoked_at, 'created_at', k.created_at) ORDER BY k.revoked_at NULLS FIRST, k.created_at DESC)
      FROM field.device_keys k WHERE k.tenant_id = p_tenant), '[]'),
    'rules', coalesce((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('equipment_name',
        (SELECT concat_ws(' ', e.make, e.model, e.kind) || ' at ' || e.customer_name FROM field.equipment e WHERE e.id = r.equipment_id),
        'last_alert_at', (SELECT max(a.created_at) FROM field.machine_alerts a WHERE a.rule_id = r.id)) ORDER BY lower(r.name))
      FROM field.alert_rules r WHERE r.tenant_id = p_tenant), '[]'),
    'alerts', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', a.id, 'created_at', a.created_at, 'read_at', a.read_at, 'metric', a.metric, 'value', a.value,
        'message', a.message, 'severity', a.severity, 'outcome', a.outcome, 'rule_name', r.name,
        'equipment_name', concat_ws(' ', e.make, e.model, e.kind), 'customer_name', e.customer_name,
        'job', CASE WHEN j.id IS NOT NULL THEN jsonb_build_object('id', j.id, 'number', field.label(j.number), 'status', j.status) END) x
      FROM field.machine_alerts a JOIN field.equipment e ON e.id = a.equipment_id
      LEFT JOIN field.alert_rules r ON r.id = a.rule_id LEFT JOIN field.jobs j ON j.id = a.job_id
      WHERE a.tenant_id = p_tenant ORDER BY a.created_at DESC LIMIT 100) s), '[]'),
    'kinds', coalesce((SELECT jsonb_agg(DISTINCT kind ORDER BY kind) FROM field.equipment WHERE tenant_id = p_tenant AND status = 'active'), '[]'),
    'equipment', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', concat_ws(' ', e.make, e.model, e.kind) || ' at ' || e.customer_name,
        'serial_number', e.serial_number, 'meter_unit', e.meter_unit) ORDER BY lower(e.customer_name), e.kind)
      FROM field.equipment e WHERE e.tenant_id = p_tenant AND e.status = 'active'), '[]'));
END $function$;

-- Machines (or their gateway) call this with the company key. Open to anon on purpose: the key is the check.
CREATE OR REPLACE FUNCTION field.device_reading(p_key text, p_equipment_ref text, p_metric text, p_value numeric, p_at timestamptz DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  k field.device_keys;
  e field.equipment;
  r field.alert_rules;
  v_metric text := lower(btrim(coalesce(p_metric, '')));
  v_at timestamptz := coalesce(p_at, now());
  v_ref text := btrim(coalesce(p_equipment_ref, ''));
  v_job uuid;
  v_alert uuid;
  v_msg text;
  v_what text;
  v_tripped boolean;
  fired jsonb := '[]';
  meter_moved boolean := false;
  made int := 0;
BEGIN
  IF p_key IS NULL OR p_key !~ '^fdk_[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Unknown device key'; END IF;
  SELECT * INTO k FROM field.device_keys WHERE key_hash = field.device_key_hash(p_key) AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown device key'; END IF;
  IF v_metric !~ '^[a-z0-9_.-]{1,60}$' THEN RAISE EXCEPTION 'Send a reading name of letters, numbers, dots, dashes or underscores'; END IF;
  IF p_value IS NULL THEN RAISE EXCEPTION 'Send a value'; END IF;
  IF v_at > now() + interval '10 minutes' OR v_at < now() - interval '30 days' THEN RAISE EXCEPTION 'The reading time must be within the last 30 days'; END IF;

  -- The unit by its id or its serial number
  SELECT * INTO e FROM field.equipment WHERE tenant_id = k.tenant_id AND status = 'active'
    AND (id::text = lower(v_ref) OR (v_ref <> '' AND lower(serial_number) = lower(v_ref)))
  ORDER BY (id::text = lower(v_ref)) DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown equipment'; END IF;

  UPDATE field.device_keys SET last_used_at = now() WHERE id = k.id AND (last_used_at IS NULL OR last_used_at < now() - interval '1 minute');
  INSERT INTO field.device_readings (tenant_id, equipment_id, device_key_id, metric, value, read_at)
  VALUES (k.tenant_id, e.id, k.id, v_metric, p_value, v_at);

  -- Meter readings keep service plans by meter (7000) up to date. Lower numbers than the last are ignored.
  IF e.meter_unit IS NOT NULL AND v_metric IN ('meter', e.meter_unit) AND p_value >= 0
     AND (e.meter_reading IS NULL OR p_value > e.meter_reading) THEN
    INSERT INTO field.equipment_readings (tenant_id, equipment_id, reading, read_at, note, created_by)
    VALUES (k.tenant_id, e.id, p_value, v_at, left('From device key ' || k.name, 300), NULL);
    UPDATE field.equipment SET meter_reading = p_value, meter_read_at = v_at, updated_at = now() WHERE id = e.id RETURNING * INTO e;
    meter_moved := true;
    IF e.auto_jobs THEN made := field.equipment_plan_jobs(k.tenant_id, 50); END IF;
  END IF;

  v_what := concat_ws(' ', e.make, e.model, e.kind);
  FOR r IN
    SELECT * FROM field.alert_rules
    WHERE tenant_id = k.tenant_id AND active AND metric = v_metric
      AND (equipment_id = e.id OR (equipment_id IS NULL AND lower(equipment_kind) = lower(e.kind)))
  LOOP
    v_tripped := CASE r.operator WHEN '>' THEN p_value > r.threshold WHEN '>=' THEN p_value >= r.threshold
      WHEN '<' THEN p_value < r.threshold WHEN '<=' THEN p_value <= r.threshold ELSE p_value = r.threshold END;
    CONTINUE WHEN NOT v_tripped;
    -- One reading at a time per rule and unit, so two readings at once cannot both open a job
    PERFORM pg_advisory_xact_lock(hashtextextended(r.id::text || e.id::text, 7050));
    CONTINUE WHEN EXISTS (SELECT 1 FROM field.machine_alerts a WHERE a.rule_id = r.id AND a.equipment_id = e.id
      AND a.created_at > now() - r.cooldown_minutes * interval '1 minute');

    v_msg := left(r.name || ': ' || v_metric || ' is ' || trim(to_char(p_value, 'FM999G999G999G990D####'))
      || ' (limit ' || CASE r.operator WHEN '>' THEN 'above ' WHEN '>=' THEN 'at or above ' WHEN '<' THEN 'below '
        WHEN '<=' THEN 'at or below ' ELSE 'equal to ' END || trim(to_char(r.threshold, 'FM999G999G999G990D####')) || ')', 300);

    SELECT a.job_id INTO v_job FROM field.machine_alerts a JOIN field.jobs j ON j.id = a.job_id
    WHERE a.rule_id = r.id AND a.equipment_id = e.id AND j.status NOT IN ('completed', 'cancelled')
    ORDER BY a.created_at DESC LIMIT 1;

    IF v_job IS NOT NULL THEN
      INSERT INTO field.machine_alerts (tenant_id, rule_id, equipment_id, metric, value, message, severity, outcome, job_id, read_at)
      VALUES (k.tenant_id, r.id, e.id, v_metric, p_value, v_msg, r.severity, 'job_already_open', v_job, v_at) RETURNING id INTO v_alert;
      INSERT INTO field.job_events (tenant_id, job_id, status, note)
      SELECT k.tenant_id, j.id, j.status, left('Machine alert again. ' || v_msg, 300) FROM field.jobs j WHERE j.id = v_job;
    ELSE
      v_job := field.save_job_core(k.tenant_id, NULL, jsonb_build_object(
        'title', left('Alert: ' || r.name || ' on ' || v_what, 200),
        'customer_id', coalesce(e.customer_id::text, ''),
        'customer_name', CASE WHEN e.customer_id IS NULL THEN e.customer_name ELSE '' END,
        'site_address', coalesce(e.site_address, ''),
        'job_type_id', coalesce(r.job_type_id::text, ''),
        'description', v_msg || '. Reading taken ' || to_char(v_at AT TIME ZONE field.zone(k.tenant_id), 'FMDy DD Mon YYYY HH24:MI') || '.',
        'priority', CASE r.severity WHEN 'critical' THEN 'urgent' WHEN 'warning' THEN 'high' ELSE 'normal' END), 'alert');
      INSERT INTO field.job_equipment (tenant_id, job_id, equipment_id, note) VALUES (k.tenant_id, v_job, e.id, 'Machine alert');
      INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (k.tenant_id, v_job, 'new', left('Opened by a machine alert. ' || v_msg, 300));
      INSERT INTO field.machine_alerts (tenant_id, rule_id, equipment_id, metric, value, message, severity, outcome, job_id, read_at)
      VALUES (k.tenant_id, r.id, e.id, v_metric, p_value, v_msg, r.severity, 'job_opened', v_job, v_at) RETURNING id INTO v_alert;
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      SELECT k.tenant_id, m.user_id,
        left(CASE r.severity WHEN 'critical' THEN 'Urgent machine alert: ' ELSE 'Machine alert: ' END || v_what || ' at ' || e.customer_name, 200),
        v_msg || '. A job was opened for it.',
        '/dashboard/field/machine-alerts', 'field-alert:' || r.id || ':' || e.id || ':' || v_job
      FROM public.tenant_members m WHERE m.tenant_id = k.tenant_id AND m.role IN ('owner', 'admin')
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END IF;
    fired := fired || jsonb_build_object('rule', r.name, 'alert_id', v_alert, 'job_id', v_job);
    v_job := NULL;
  END LOOP;

  RETURN jsonb_build_object('saved', true, 'meter_updated', meter_moved, 'plan_jobs_made', made, 'alerts', fired);
END $function$;

-- ============================================================ grants
DO $grants$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.reports_v2(uuid, date, date, integer)', 'field.create_device_key(uuid, text)', 'field.revoke_device_key(uuid, uuid)',
    'field.save_alert_rule(uuid, uuid, jsonb)', 'field.delete_alert_rule(uuid, uuid)', 'field.list_machine_alerts(uuid)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $grants$;
REVOKE ALL ON FUNCTION field.device_key_hash(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION field.device_reading(text, text, text, numeric, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.device_reading(text, text, text, numeric, timestamptz) TO anon, authenticated, service_role;

COMMIT;
