-- 144: Devices GPS + geofences, alert follow-ups (field job / maintenance), Discovery contact lookup (Hunter.io, bring your own key)
-- Additive. Existing iot functions are left as they are; positions and geofence rules run from a trigger on iot.readings.

-- ============================================================================
-- Part 1. Devices: position, geofences, speed
-- ============================================================================

-- Devices send position as ordinary readings: metric "lat", "lng" and (optionally) "speed" (km/h)
ALTER TABLE iot.devices
  ADD COLUMN IF NOT EXISTS last_lat DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS last_lng DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS last_speed DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS last_position_at TIMESTAMPTZ;

CREATE TABLE IF NOT EXISTS iot.geofences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  shape TEXT NOT NULL CHECK (shape IN ('circle', 'polygon')),
  center_lat DOUBLE PRECISION CHECK (center_lat BETWEEN -90 AND 90),
  center_lng DOUBLE PRECISION CHECK (center_lng BETWEEN -180 AND 180),
  radius_m DOUBLE PRECISION CHECK (radius_m BETWEEN 10 AND 500000),
  polygon JSONB CHECK (polygon IS NULL OR jsonb_typeof(polygon) = 'array'),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (shape <> 'circle' OR (center_lat IS NOT NULL AND center_lng IS NOT NULL AND radius_m IS NOT NULL)),
  CHECK (shape <> 'polygon' OR (polygon IS NOT NULL AND jsonb_array_length(polygon) BETWEEN 3 AND 200))
);
CREATE INDEX IF NOT EXISTS geofences_tenant_idx ON iot.geofences (tenant_id);
ALTER TABLE iot.geofences ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON iot.geofences;
CREATE POLICY member_rows ON iot.geofences FOR SELECT TO authenticated USING (iot.is_member(tenant_id));
REVOKE ALL ON iot.geofences FROM PUBLIC, anon;
GRANT SELECT ON iot.geofences TO authenticated;

ALTER TABLE iot.rules
  ADD COLUMN IF NOT EXISTS geofence_id UUID REFERENCES iot.geofences(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS speed_limit DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS geo_inside BOOLEAN,
  ADD COLUMN IF NOT EXISTS create_field_job BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE iot.rules DROP CONSTRAINT IF EXISTS rules_kind_check;
ALTER TABLE iot.rules ADD CONSTRAINT rules_kind_check CHECK (kind IN ('threshold', 'offline', 'geofence_exit', 'geofence_enter', 'speed'));
ALTER TABLE iot.rules DROP CONSTRAINT IF EXISTS rules_geo_check;
ALTER TABLE iot.rules ADD CONSTRAINT rules_geo_check CHECK (kind NOT IN ('geofence_exit', 'geofence_enter') OR geofence_id IS NOT NULL);
ALTER TABLE iot.rules DROP CONSTRAINT IF EXISTS rules_speed_check;
ALTER TABLE iot.rules ADD CONSTRAINT rules_speed_check CHECK (kind <> 'speed' OR (speed_limit IS NOT NULL AND speed_limit > 0 AND speed_limit <= 2000));

ALTER TABLE iot.alerts
  ADD COLUMN IF NOT EXISTS lat DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS lng DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS field_job_id UUID,
  ADD COLUMN IF NOT EXISTS field_job_note TEXT;
ALTER TABLE iot.alerts DROP CONSTRAINT IF EXISTS alerts_kind_check;
ALTER TABLE iot.alerts ADD CONSTRAINT alerts_kind_check CHECK (kind IN ('threshold', 'offline', 'geofence_exit', 'geofence_enter', 'speed'));

-- Distance in metres between two points (haversine)
CREATE OR REPLACE FUNCTION iot.distance_m(a_lat DOUBLE PRECISION, a_lng DOUBLE PRECISION, b_lat DOUBLE PRECISION, b_lng DOUBLE PRECISION)
RETURNS DOUBLE PRECISION LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT 2 * 6371000 * asin(sqrt(
    power(sin(radians(b_lat - a_lat) / 2), 2) +
    cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2)));
$$;

-- Is the point inside the fence? Polygons are [[lat, lng], ...], checked by ray casting.
CREATE OR REPLACE FUNCTION iot.inside(g iot.geofences, p_lat DOUBLE PRECISION, p_lng DOUBLE PRECISION)
RETURNS BOOLEAN LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  n INT;
  i INT;
  j INT;
  yi DOUBLE PRECISION; xi DOUBLE PRECISION; yj DOUBLE PRECISION; xj DOUBLE PRECISION;
  hit BOOLEAN := false;
BEGIN
  IF p_lat IS NULL OR p_lng IS NULL THEN RETURN NULL; END IF;
  IF g.shape = 'circle' THEN
    RETURN iot.distance_m(g.center_lat, g.center_lng, p_lat, p_lng) <= g.radius_m;
  END IF;
  n := jsonb_array_length(g.polygon);
  j := n - 1;
  FOR i IN 0 .. n - 1 LOOP
    yi := (g.polygon->i->>0)::double precision; xi := (g.polygon->i->>1)::double precision;
    yj := (g.polygon->j->>0)::double precision; xj := (g.polygon->j->>1)::double precision;
    IF ((yi > p_lat) <> (yj > p_lat)) AND (p_lng < (xj - xi) * (p_lat - yi) / (yj - yi) + xi) THEN
      hit := NOT hit;
    END IF;
    j := i;
  END LOOP;
  RETURN hit;
END;
$$;

-- Checks the position rules of one device against its latest position
CREATE OR REPLACE FUNCTION iot.check_position(p_device UUID, p_simulated BOOLEAN)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  dev iot.devices;
  r iot.rules;
  g iot.geofences;
  now_inside BOOLEAN;
  opened INT := 0;
  new_id UUID;
BEGIN
  SELECT * INTO dev FROM iot.devices d WHERE d.id = p_device;
  IF NOT FOUND OR NOT dev.active THEN RETURN 0; END IF;
  FOR r IN SELECT x.* FROM iot.rules x WHERE x.device_id = p_device AND x.enabled AND x.kind IN ('geofence_exit', 'geofence_enter', 'speed') LOOP
    new_id := NULL;
    IF r.kind = 'speed' THEN
      IF dev.last_speed IS NULL THEN CONTINUE; END IF;
      IF dev.last_speed > r.speed_limit THEN
        new_id := iot.open_alert(r, dev.last_speed,
          format('%s is going %s km/h, over the limit of %s km/h.', dev.name, iot.fmt(dev.last_speed), iot.fmt(r.speed_limit)), p_simulated);
      ELSE
        UPDATE iot.alerts a SET status = 'resolved', resolved_at = now() WHERE a.rule_id = r.id AND a.status <> 'resolved';
      END IF;
    ELSE
      IF dev.last_lat IS NULL THEN CONTINUE; END IF;
      SELECT * INTO g FROM iot.geofences f WHERE f.id = r.geofence_id;
      IF NOT FOUND THEN CONTINUE; END IF;
      now_inside := iot.inside(g, dev.last_lat, dev.last_lng);
      -- The first position only sets where the device is. Alerts are for crossing the line.
      IF r.geo_inside IS NOT NULL THEN
        IF r.kind = 'geofence_exit' THEN
          IF r.geo_inside AND NOT now_inside THEN
            new_id := iot.open_alert(r, NULL, format('%s left %s.', dev.name, g.name), p_simulated);
          ELSIF now_inside THEN
            UPDATE iot.alerts a SET status = 'resolved', resolved_at = now() WHERE a.rule_id = r.id AND a.status <> 'resolved';
          END IF;
        ELSE
          IF NOT r.geo_inside AND now_inside THEN
            new_id := iot.open_alert(r, NULL, format('%s entered %s.', dev.name, g.name), p_simulated);
          ELSIF NOT now_inside THEN
            UPDATE iot.alerts a SET status = 'resolved', resolved_at = now() WHERE a.rule_id = r.id AND a.status <> 'resolved';
          END IF;
        END IF;
      END IF;
      UPDATE iot.rules x SET geo_inside = now_inside, last_checked_at = now() WHERE x.id = r.id;
    END IF;
    IF new_id IS NOT NULL THEN
      UPDATE iot.alerts a SET lat = dev.last_lat, lng = dev.last_lng WHERE a.id = new_id;
      opened := opened + 1;
    END IF;
  END LOOP;
  RETURN opened;
END;
$$;

-- After readings land: keep the last position of each device and check its position rules
CREATE OR REPLACE FUNCTION iot.after_readings()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    WITH pos AS (
      SELECT n.device_id, n.ts, bool_or(n.simulated) AS simulated,
        max(n.value) FILTER (WHERE n.metric = 'lat') AS lat,
        max(n.value) FILTER (WHERE n.metric = 'lng') AS lng,
        max(n.value) FILTER (WHERE n.metric = 'speed') AS speed
      FROM fresh n WHERE n.metric IN ('lat', 'lng', 'speed')
      GROUP BY n.device_id, n.ts
    )
    SELECT DISTINCT ON (x.device_id) x.* FROM pos x
    WHERE (x.lat IS NOT NULL AND x.lng IS NOT NULL AND x.lat BETWEEN -90 AND 90 AND x.lng BETWEEN -180 AND 180) OR x.speed IS NOT NULL
    ORDER BY x.device_id, x.ts DESC
  LOOP
    UPDATE iot.devices d SET
      last_lat = CASE WHEN p.lat IS NOT NULL AND p.lng IS NOT NULL AND p.lat BETWEEN -90 AND 90 AND p.lng BETWEEN -180 AND 180 THEN p.lat ELSE d.last_lat END,
      last_lng = CASE WHEN p.lat IS NOT NULL AND p.lng IS NOT NULL AND p.lat BETWEEN -90 AND 90 AND p.lng BETWEEN -180 AND 180 THEN p.lng ELSE d.last_lng END,
      last_speed = coalesce(p.speed, d.last_speed),
      last_position_at = p.ts
    WHERE d.id = p.device_id AND (d.last_position_at IS NULL OR d.last_position_at <= p.ts);
    IF FOUND THEN
      BEGIN
        PERFORM iot.check_position(p.device_id, p.simulated);
      EXCEPTION WHEN others THEN
        RAISE WARNING 'iot position rules failed for %: %', p.device_id, SQLERRM;
      END;
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS zz_positions ON iot.readings;
CREATE TRIGGER zz_positions AFTER INSERT ON iot.readings
  REFERENCING NEW TABLE AS fresh FOR EACH STATEMENT EXECUTE FUNCTION iot.after_readings();

-- Maintenance requests from alerts. iot.open_alert already calls this when it exists.
CREATE OR REPLACE FUNCTION mfg.request_maintenance_from_iot(p_tenant UUID, p_equipment UUID, p_title TEXT, p_message TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM mfg.equipment e WHERE e.id = p_equipment AND e.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Equipment not found';
  END IF;
  -- One open request per machine from alerts is enough
  SELECT r.id INTO saved FROM mfg.maint_requests r
    WHERE r.tenant_id = p_tenant AND r.equipment_id = p_equipment AND r.status IN ('new', 'in_progress') AND r.note = 'Raised by a device alert'
    LIMIT 1;
  IF saved IS NOT NULL THEN RETURN saved; END IF;
  INSERT INTO mfg.maint_requests (tenant_id, number, equipment_id, kind, title, description, priority, note)
    VALUES (p_tenant, mfg.next_number(p_tenant, 'maint_requests'), p_equipment, 'corrective',
      left(coalesce(nullif(btrim(p_title), ''), 'Device alert'), 200), left(p_message, 4000), 'high', 'Raised by a device alert')
    RETURNING id INTO saved;
  RETURN saved;
END;
$$;
REVOKE ALL ON FUNCTION mfg.request_maintenance_from_iot(UUID, UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

-- Field service jobs from alerts, for rules that ask for one
CREATE OR REPLACE FUNCTION iot.alert_field_job()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r iot.rules;
  dev iot.devices;
  job UUID;
BEGIN
  IF NEW.simulated OR NEW.rule_id IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO r FROM iot.rules x WHERE x.id = NEW.rule_id;
  IF NOT FOUND OR NOT r.create_field_job THEN RETURN NULL; END IF;
  SELECT * INTO dev FROM iot.devices d WHERE d.id = NEW.device_id;
  BEGIN
    job := field.save_job_core(NEW.tenant_id, NULL, jsonb_build_object(
      'title', left('Check ' || dev.name || ': ' || r.name, 200),
      'customer_name', left(coalesce((SELECT t.name FROM public.tenants t WHERE t.id = NEW.tenant_id), 'Our company') || ' (internal)', 200),
      'description', left(NEW.message || E'\n\nRaised by a device alert in Devices.', 4000),
      'site_address', left(coalesce(dev.location_text, ''), 500),
      'site_lat', CASE WHEN dev.last_lat IS NOT NULL THEN round(dev.last_lat::numeric, 6)::text ELSE '' END,
      'site_lng', CASE WHEN dev.last_lng IS NOT NULL THEN round(dev.last_lng::numeric, 6)::text ELSE '' END,
      'priority', 'high'), 'manual');
    UPDATE iot.alerts a SET field_job_id = job WHERE a.id = NEW.id;
  EXCEPTION WHEN others THEN
    UPDATE iot.alerts a SET field_job_note = 'The field service job could not be made.' WHERE a.id = NEW.id;
  END;
  RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS zz_field_job ON iot.alerts;
CREATE TRIGGER zz_field_job AFTER INSERT ON iot.alerts FOR EACH ROW EXECUTE FUNCTION iot.alert_field_job();

REVOKE ALL ON FUNCTION iot.after_readings(), iot.alert_field_job(), iot.check_position(UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- geofences API

CREATE OR REPLACE FUNCTION iot.geofence_json(g iot.geofences)
RETURNS JSON LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT json_build_object('id', g.id, 'name', g.name, 'shape', g.shape, 'center_lat', g.center_lat, 'center_lng', g.center_lng,
    'radius_m', g.radius_m, 'polygon', g.polygon,
    'rules', (SELECT count(*) FROM iot.rules r WHERE r.geofence_id = g.id), 'updated_at', g.updated_at);
$$;

CREATE OR REPLACE FUNCTION iot.save_geofence(p_tenant UUID, p_geofence UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_shape TEXT := coalesce(p_data->>'shape', 'circle');
  v_lat DOUBLE PRECISION;
  v_lng DOUBLE PRECISION;
  v_radius DOUBLE PRECISION;
  v_poly JSONB;
  pt JSONB;
  saved iot.geofences;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the area a name of up to 80 characters'; END IF;
  IF v_shape = 'circle' THEN
    IF jsonb_typeof(p_data->'center_lat') IS DISTINCT FROM 'number' OR jsonb_typeof(p_data->'center_lng') IS DISTINCT FROM 'number' THEN
      RAISE EXCEPTION 'Enter the centre as latitude and longitude numbers';
    END IF;
    v_lat := (p_data->>'center_lat')::double precision;
    v_lng := (p_data->>'center_lng')::double precision;
    IF v_lat NOT BETWEEN -90 AND 90 OR v_lng NOT BETWEEN -180 AND 180 THEN
      RAISE EXCEPTION 'Latitude goes from -90 to 90 and longitude from -180 to 180';
    END IF;
    IF jsonb_typeof(p_data->'radius_m') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'Enter the radius in metres'; END IF;
    v_radius := (p_data->>'radius_m')::double precision;
    IF v_radius NOT BETWEEN 10 AND 500000 THEN RAISE EXCEPTION 'The radius must be between 10 metres and 500 km'; END IF;
  ELSIF v_shape = 'polygon' THEN
    v_poly := p_data->'polygon';
    IF jsonb_typeof(v_poly) IS DISTINCT FROM 'array' OR jsonb_array_length(v_poly) NOT BETWEEN 3 AND 200 THEN
      RAISE EXCEPTION 'An area needs between 3 and 200 corner points';
    END IF;
    FOR pt IN SELECT e FROM jsonb_array_elements(v_poly) e LOOP
      IF jsonb_typeof(pt) <> 'array' OR jsonb_array_length(pt) <> 2 OR jsonb_typeof(pt->0) <> 'number' OR jsonb_typeof(pt->1) <> 'number'
         OR (pt->>0)::double precision NOT BETWEEN -90 AND 90 OR (pt->>1)::double precision NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'Each corner must be a latitude, longitude pair';
      END IF;
    END LOOP;
  ELSE
    RAISE EXCEPTION 'Choose a circle or an outline';
  END IF;

  IF p_geofence IS NULL THEN
    IF (SELECT count(*) FROM iot.geofences g WHERE g.tenant_id = p_tenant) >= 200 THEN RAISE EXCEPTION 'A company can have up to 200 areas'; END IF;
    INSERT INTO iot.geofences (tenant_id, name, shape, center_lat, center_lng, radius_m, polygon, created_by)
      VALUES (p_tenant, v_name, v_shape, v_lat, v_lng, v_radius, v_poly, auth.uid()) RETURNING * INTO saved;
  ELSE
    UPDATE iot.geofences g SET name = v_name, shape = v_shape, center_lat = v_lat, center_lng = v_lng, radius_m = v_radius,
        polygon = v_poly, updated_at = now()
      WHERE g.id = p_geofence AND g.tenant_id = p_tenant RETURNING * INTO saved;
    IF saved.id IS NULL THEN RAISE EXCEPTION 'Area not found'; END IF;
    -- The line moved, so start fresh from the next position
    UPDATE iot.rules r SET geo_inside = NULL WHERE r.geofence_id = saved.id;
  END IF;
  RETURN iot.geofence_json(saved);
END;
$$;

CREATE OR REPLACE FUNCTION iot.delete_geofence(p_tenant UUID, p_geofence UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE iot.alerts a SET status = 'resolved', resolved_at = now(), resolved_by = auth.uid()
    WHERE a.status <> 'resolved' AND a.rule_id IN (SELECT r.id FROM iot.rules r WHERE r.geofence_id = p_geofence AND r.tenant_id = p_tenant);
  DELETE FROM iot.geofences g WHERE g.id = p_geofence AND g.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Area not found'; END IF;
END;
$$;

-- Everything the map page needs
CREATE OR REPLACE FUNCTION iot.map(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM iot.require_reader(p_tenant);
  RETURN json_build_object(
    'is_manager', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')),
    'devices', (SELECT coalesce(json_agg(json_build_object('id', d.id, 'name', d.name, 'kind', d.kind, 'active', d.active,
        'simulated', d.simulated, 'lat', d.last_lat, 'lng', d.last_lng, 'speed', d.last_speed, 'position_at', d.last_position_at,
        'status', CASE WHEN NOT d.active THEN 'archived' ELSE iot.status_of(d.last_seen_at, d.offline_after_minutes) END,
        'open_alerts', (SELECT count(*) FROM iot.alerts a WHERE a.device_id = d.id AND a.status <> 'resolved'))
        ORDER BY lower(d.name)), '[]'::json) FROM iot.devices d WHERE d.tenant_id = p_tenant),
    'geofences', (SELECT coalesce(json_agg(iot.geofence_json(g) ORDER BY lower(g.name)), '[]'::json) FROM iot.geofences g WHERE g.tenant_id = p_tenant),
    'field_ready', to_regclass('field.jobs') IS NOT NULL
  );
END;
$$;

-- Position rules ("leaves an area", "enters an area", "over speed"). Threshold and offline rules still use iot.save_rule.
CREATE OR REPLACE FUNCTION iot.save_geo_rule(p_tenant UUID, p_rule UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_device UUID := nullif(p_data->>'device_id', '')::uuid;
  v_kind TEXT := p_data->>'kind';
  v_fence UUID := nullif(p_data->>'geofence_id', '')::uuid;
  v_speed DOUBLE PRECISION;
  v_notify BOOLEAN := coalesce((p_data->>'notify')::boolean, true);
  v_task BOOLEAN := coalesce((p_data->>'create_task')::boolean, false);
  v_maint BOOLEAN := coalesce((p_data->>'create_maintenance')::boolean, false);
  v_job BOOLEAN := coalesce((p_data->>'create_field_job')::boolean, false);
  v_enabled BOOLEAN := coalesce((p_data->>'enabled')::boolean, true);
  new_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the rule a name of up to 80 characters'; END IF;
  IF v_device IS NULL OR NOT EXISTS (SELECT 1 FROM iot.devices d WHERE d.id = v_device AND d.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Pick the device this rule watches';
  END IF;
  IF v_kind IN ('geofence_exit', 'geofence_enter') THEN
    IF v_fence IS NULL OR NOT EXISTS (SELECT 1 FROM iot.geofences g WHERE g.id = v_fence AND g.tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Pick the area to watch';
    END IF;
  ELSIF v_kind = 'speed' THEN
    IF jsonb_typeof(p_data->'speed_limit') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'Enter the speed limit in km/h'; END IF;
    v_speed := (p_data->>'speed_limit')::double precision;
    IF v_speed <= 0 OR v_speed > 2000 THEN RAISE EXCEPTION 'The speed limit must be between 1 and 2000 km/h'; END IF;
    v_fence := NULL;
  ELSE
    RAISE EXCEPTION 'Choose leaves an area, enters an area or over speed';
  END IF;

  IF p_rule IS NULL THEN
    IF (SELECT count(*) FROM iot.rules r WHERE r.tenant_id = p_tenant) >= (iot.limits()->>'rules_per_company')::int THEN
      RAISE EXCEPTION 'A company can have up to % rules', iot.limits()->>'rules_per_company';
    END IF;
    INSERT INTO iot.rules (tenant_id, device_id, name, kind, metric, geofence_id, speed_limit, for_minutes,
        notify, create_maintenance, create_task, create_field_job, enabled, created_by)
      VALUES (p_tenant, v_device, v_name, v_kind, CASE WHEN v_kind = 'speed' THEN 'speed' END, v_fence, v_speed, 0,
        v_notify, v_maint, v_task, v_job, v_enabled, auth.uid())
      RETURNING id INTO new_id;
    RETURN json_build_object('id', new_id);
  END IF;

  UPDATE iot.rules r SET device_id = v_device, name = v_name, kind = v_kind, metric = CASE WHEN v_kind = 'speed' THEN 'speed' END,
      op = NULL, threshold = NULL, offline_minutes = NULL, for_minutes = 0, geofence_id = v_fence, speed_limit = v_speed, geo_inside = NULL,
      notify = v_notify, create_maintenance = v_maint, create_task = v_task, create_field_job = v_job, enabled = v_enabled, updated_at = now()
    WHERE r.id = p_rule AND r.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  UPDATE iot.alerts a SET status = 'resolved', resolved_at = now(), resolved_by = auth.uid() WHERE a.rule_id = p_rule AND a.status <> 'resolved';
  RETURN json_build_object('id', p_rule);
END;
$$;

-- The field job option for any rule (threshold and offline rules are saved by iot.save_rule first)
CREATE OR REPLACE FUNCTION iot.set_rule_field_job(p_tenant UUID, p_rule UUID, p_on BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE iot.rules r SET create_field_job = coalesce(p_on, false) WHERE r.id = p_rule AND r.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$$;

-- Extra fields for the rules and alerts lists, merged by id on the page
CREATE OR REPLACE FUNCTION iot.rules_extra(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM iot.require_reader(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', r.id, 'geofence_id', r.geofence_id, 'geofence_name', g.name,
      'speed_limit', r.speed_limit, 'create_field_job', r.create_field_job)), '[]'::json)
    FROM iot.rules r LEFT JOIN iot.geofences g ON g.id = r.geofence_id WHERE r.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION iot.alerts_extra(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM iot.require_reader(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', a.id, 'lat', a.lat, 'lng', a.lng, 'field_job_id', a.field_job_id,
      'field_job_note', a.field_job_note)), '[]'::json)
    FROM (SELECT * FROM iot.alerts x WHERE x.tenant_id = p_tenant AND (x.field_job_id IS NOT NULL OR x.field_job_note IS NOT NULL OR x.lat IS NOT NULL)
      ORDER BY x.opened_at DESC LIMIT 500) a);
END;
$$;

REVOKE ALL ON FUNCTION iot.save_geofence(UUID, UUID, JSONB), iot.delete_geofence(UUID, UUID), iot.map(UUID),
  iot.save_geo_rule(UUID, UUID, JSONB), iot.set_rule_field_job(UUID, UUID, BOOLEAN), iot.rules_extra(UUID), iot.alerts_extra(UUID),
  iot.geofence_json(iot.geofences), iot.inside(iot.geofences, DOUBLE PRECISION, DOUBLE PRECISION),
  iot.distance_m(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION iot.save_geofence(UUID, UUID, JSONB), iot.delete_geofence(UUID, UUID), iot.map(UUID),
  iot.save_geo_rule(UUID, UUID, JSONB), iot.set_rule_field_job(UUID, UUID, BOOLEAN), iot.rules_extra(UUID), iot.alerts_extra(UUID)
  TO authenticated;

-- ============================================================================
-- Part 2. Discovery: find people at a prospect's company (Hunter.io, your own key)
-- ============================================================================

CREATE TABLE IF NOT EXISTS discovery.enrich_connectors (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL DEFAULT 'hunter' CHECK (provider IN ('hunter')),
  secret_id UUID,
  is_active BOOLEAN NOT NULL DEFAULT true,
  searches INT NOT NULL DEFAULT 0,
  verifications INT NOT NULL DEFAULT 0,
  last_used_at TIMESTAMPTZ,
  last_error TEXT,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE discovery.enrich_connectors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discovery.enrich_connectors FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS discovery.contacts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prospect_id UUID REFERENCES discovery.prospects(id) ON DELETE SET NULL,
  domain TEXT NOT NULL CHECK (length(domain) <= 253),
  company TEXT CHECK (length(company) <= 200),
  name TEXT CHECK (length(name) <= 200),
  title TEXT CHECK (length(title) <= 200),
  email TEXT NOT NULL CHECK (length(email) <= 254),
  confidence INT CHECK (confidence BETWEEN 0 AND 100),
  verified BOOLEAN,
  verify_status TEXT CHECK (length(verify_status) <= 40),
  verified_at TIMESTAMPTZ,
  linkedin TEXT CHECK (length(linkedin) <= 300),
  source TEXT NOT NULL DEFAULT 'hunter',
  crm_contact_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, email)
);
CREATE INDEX IF NOT EXISTS discovery_contacts_domain_idx ON discovery.contacts (tenant_id, domain);
ALTER TABLE discovery.contacts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON discovery.contacts;
CREATE POLICY member_rows ON discovery.contacts FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = contacts.tenant_id AND m.user_id = auth.uid()));
REVOKE ALL ON discovery.contacts FROM PUBLIC, anon;
GRANT SELECT ON discovery.contacts TO authenticated;

CREATE OR REPLACE FUNCTION discovery.clean_domain(p TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT nullif(regexp_replace(regexp_replace(regexp_replace(lower(btrim(coalesce(p, ''))), '^[a-z]+://', ''), '[/?#:].*$', ''), '^www\.', ''), '');
$$;

CREATE OR REPLACE FUNCTION discovery.enrich_connector(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c discovery.enrich_connectors;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM discovery.enrich_connectors WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'connected', c.tenant_id IS NOT NULL AND c.secret_id IS NOT NULL AND c.is_active,
    'provider', coalesce(c.provider, 'hunter'), 'has_key', c.secret_id IS NOT NULL, 'is_active', coalesce(c.is_active, false),
    'searches', coalesce(c.searches, 0), 'verifications', coalesce(c.verifications, 0), 'last_used_at', c.last_used_at,
    'last_error', c.last_error, 'updated_at', c.updated_at,
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')));
END;
$$;

-- Same pattern as commerce.save_card_connector: the key goes to Vault, '' removes it
CREATE OR REPLACE FUNCTION discovery.save_enrich_connector(p_tenant UUID, p_secret TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE old UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can connect a contact provider';
  END IF;
  IF p_secret IS NOT NULL AND p_secret <> '' AND btrim(p_secret) !~ '^[A-Za-z0-9]{20,80}$' THEN
    RAISE EXCEPTION 'That doesn’t look like a Hunter API key. Copy it from hunter.io, under API.';
  END IF;
  INSERT INTO discovery.enrich_connectors (tenant_id, provider, is_active, updated_by, updated_at)
    VALUES (p_tenant, 'hunter', coalesce(p_active, true), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by, updated_at = now();
  SELECT secret_id INTO old FROM discovery.enrich_connectors WHERE tenant_id = p_tenant;
  IF p_secret = '' AND old IS NOT NULL THEN
    UPDATE discovery.enrich_connectors SET secret_id = NULL, last_error = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = old;
  ELSIF p_secret IS NOT NULL AND p_secret <> '' THEN
    IF old IS NOT NULL THEN PERFORM vault.update_secret(old, btrim(p_secret));
    ELSE UPDATE discovery.enrich_connectors SET secret_id = vault.create_secret(btrim(p_secret), 'enrich_connector_' || p_tenant, 'Contact lookup key') WHERE tenant_id = p_tenant;
    END IF;
    UPDATE discovery.enrich_connectors SET last_error = NULL WHERE tenant_id = p_tenant;
  END IF;
END;
$$;

-- Server only (EINVOICE_SERVER_KEY): hands the key to /api/discovery/contacts for one call
CREATE OR REPLACE FUNCTION discovery.enrich_server_context(p_key TEXT, p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c discovery.enrich_connectors; v_secret TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Viewers can’t look up contacts' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO c FROM discovery.enrich_connectors WHERE tenant_id = p_tenant AND is_active AND secret_id IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contact lookup isn’t connected. An owner or admin can add a Hunter key on this page.'; END IF;
  SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id;
  RETURN json_build_object('provider', c.provider, 'secret', v_secret);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.contact_json(c discovery.contacts)
RETURNS JSON LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT json_build_object('id', c.id, 'prospect_id', c.prospect_id, 'domain', c.domain, 'company', c.company, 'name', c.name,
    'title', c.title, 'email', c.email, 'confidence', c.confidence, 'verified', c.verified, 'verify_status', c.verify_status,
    'verified_at', c.verified_at, 'linkedin', c.linkedin, 'crm_contact_id', c.crm_contact_id, 'created_at', c.created_at);
$$;

-- Saves what the provider found. p_usage: 'search' or 'verify' (counted), p_error: what went wrong, if anything.
CREATE OR REPLACE FUNCTION discovery.save_contacts(p_tenant UUID, p_domain TEXT, p_company TEXT, p_prospect UUID, p_rows JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_domain TEXT := discovery.clean_domain(p_domain);
  item JSONB;
  v_email TEXT;
  saved INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_domain IS NULL OR v_domain !~ '^[a-z0-9.-]+\.[a-z]{2,}$' THEN RAISE EXCEPTION 'Enter a company website, like acme.com'; END IF;
  IF p_prospect IS NOT NULL AND NOT EXISTS (SELECT 1 FROM discovery.prospects p WHERE p.id = p_prospect AND p.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Prospect not found';
  END IF;
  IF jsonb_typeof(coalesce(p_rows, '[]')) <> 'array' OR jsonb_array_length(coalesce(p_rows, '[]')) > 100 THEN
    RAISE EXCEPTION 'Too many people at once';
  END IF;
  FOR item IN SELECT e FROM jsonb_array_elements(coalesce(p_rows, '[]')) e LOOP
    v_email := lower(btrim(coalesce(item->>'email', '')));
    CONTINUE WHEN v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254;
    INSERT INTO discovery.contacts AS c (tenant_id, prospect_id, domain, company, name, title, email, confidence, linkedin, verified, verify_status, created_by)
      VALUES (p_tenant, p_prospect, v_domain, left(nullif(btrim(p_company), ''), 200), left(nullif(btrim(item->>'name'), ''), 200),
        left(nullif(btrim(item->>'title'), ''), 200), v_email,
        CASE WHEN jsonb_typeof(item->'confidence') = 'number' THEN least(100, greatest(0, (item->>'confidence')::numeric::int)) END,
        CASE WHEN coalesce(item->>'linkedin', '') ~ '^https://' THEN left(item->>'linkedin', 300) END,
        CASE item->>'verify_status' WHEN 'valid' THEN true WHEN 'invalid' THEN false END,
        left(nullif(item->>'verify_status', ''), 40), auth.uid())
      ON CONFLICT (tenant_id, email) DO UPDATE SET
        name = coalesce(EXCLUDED.name, c.name), title = coalesce(EXCLUDED.title, c.title),
        confidence = coalesce(EXCLUDED.confidence, c.confidence), linkedin = coalesce(EXCLUDED.linkedin, c.linkedin),
        prospect_id = coalesce(c.prospect_id, EXCLUDED.prospect_id), company = coalesce(c.company, EXCLUDED.company);
    saved := saved + 1;
  END LOOP;
  UPDATE discovery.enrich_connectors SET searches = searches + 1, last_used_at = now(), last_error = NULL WHERE tenant_id = p_tenant;
  RETURN json_build_object('saved', saved, 'contacts', discovery.contacts_list(p_tenant, v_domain));
END;
$$;

CREATE OR REPLACE FUNCTION discovery.contact_for_verify(p_tenant UUID, p_contact UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c discovery.contacts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM discovery.contacts x WHERE x.id = p_contact AND x.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contact not found'; END IF;
  RETURN discovery.contact_json(c);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.save_verification(p_tenant UUID, p_contact UUID, p_status TEXT, p_score INT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c discovery.contacts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('valid', 'invalid', 'accept_all', 'webmail', 'disposable', 'unknown') THEN RAISE EXCEPTION 'Unknown result'; END IF;
  UPDATE discovery.contacts x SET verify_status = p_status, verified = CASE p_status WHEN 'valid' THEN true WHEN 'invalid' THEN false END,
      verified_at = now(), confidence = coalesce(least(100, greatest(0, p_score)), x.confidence)
    WHERE x.id = p_contact AND x.tenant_id = p_tenant RETURNING * INTO c;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Contact not found'; END IF;
  UPDATE discovery.enrich_connectors SET verifications = verifications + 1, last_used_at = now() WHERE tenant_id = p_tenant;
  RETURN discovery.contact_json(c);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.note_enrich_error(p_tenant UUID, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE discovery.enrich_connectors SET last_error = left(p_error, 300) WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION discovery.contacts_list(p_tenant UUID, p_domain TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_domain TEXT := discovery.clean_domain(p_domain);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(json_agg(discovery.contact_json(c) ORDER BY c.domain, c.verified IS NOT TRUE, c.confidence DESC NULLS LAST, c.name), '[]'::json)
    FROM (SELECT * FROM discovery.contacts x WHERE x.tenant_id = p_tenant AND (v_domain IS NULL OR x.domain = v_domain)
      ORDER BY x.created_at DESC LIMIT 500) c);
END;
$$;

-- Prospects with a website, for the "who to look up" picker
CREATE OR REPLACE FUNCTION discovery.lookup_targets(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(json_agg(x ORDER BY x.score DESC NULLS LAST, x.company), '[]'::json) FROM (
    SELECT p.id, p.company, discovery.clean_domain(p.website) AS domain, p.score, p.status,
      (SELECT count(*) FROM discovery.contacts c WHERE c.tenant_id = p_tenant AND c.domain = discovery.clean_domain(p.website)) AS people
    FROM discovery.prospects p
    WHERE p.tenant_id = p_tenant AND p.status <> 'dismissed' AND discovery.clean_domain(p.website) ~ '^[a-z0-9.-]+\.[a-z]{2,}$'
    ORDER BY p.created_at DESC LIMIT 200) x);
END;
$$;

-- "Add to CRM": a CRM contact per person, under a CRM company for the domain
CREATE OR REPLACE FUNCTION discovery.contacts_to_crm(p_tenant UUID, p_contacts UUID[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c discovery.contacts;
  v_company UUID;
  v_contact UUID;
  added INT := 0;
  linked INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Viewers can’t add to CRM' USING ERRCODE = '42501';
  END IF;
  IF coalesce(array_length(p_contacts, 1), 0) = 0 THEN RAISE EXCEPTION 'Pick at least one person'; END IF;
  IF array_length(p_contacts, 1) > 100 THEN RAISE EXCEPTION 'Add up to 100 people at a time'; END IF;
  FOR c IN SELECT * FROM discovery.contacts x WHERE x.tenant_id = p_tenant AND x.id = ANY (p_contacts) FOR UPDATE LOOP
    IF c.crm_contact_id IS NOT NULL AND EXISTS (SELECT 1 FROM crm.contacts k WHERE k.id = c.crm_contact_id) THEN CONTINUE; END IF;
    SELECT k.id INTO v_contact FROM crm.contacts k WHERE k.tenant_id = p_tenant AND lower(k.email) = c.email LIMIT 1;
    IF v_contact IS NOT NULL THEN
      linked := linked + 1;
    ELSE
      SELECT co.id INTO v_company FROM crm.companies co
        WHERE co.tenant_id = p_tenant AND (discovery.clean_domain(co.website) = c.domain OR lower(co.name) = lower(coalesce(c.company, c.domain)))
        ORDER BY (discovery.clean_domain(co.website) = c.domain) DESC NULLS LAST LIMIT 1;
      IF v_company IS NULL THEN
        INSERT INTO crm.companies (tenant_id, name, website, owner_id)
          VALUES (p_tenant, left(coalesce(c.company, c.domain), 200), 'https://' || c.domain, auth.uid()) RETURNING id INTO v_company;
      END IF;
      INSERT INTO crm.contacts (tenant_id, name, email, job_title, company_id, owner_id, source, notes)
        VALUES (p_tenant, coalesce(c.name, split_part(c.email, '@', 1)), c.email, c.title, v_company, auth.uid(), 'Discovery',
          concat_ws(E'\n', 'Found with contact lookup (' || c.source || ').',
            CASE WHEN c.verify_status IS NOT NULL THEN 'Email check: ' || c.verify_status END,
            CASE WHEN c.confidence IS NOT NULL THEN 'Confidence: ' || c.confidence || '%' END, c.linkedin))
        RETURNING id INTO v_contact;
      added := added + 1;
    END IF;
    UPDATE discovery.contacts x SET crm_contact_id = v_contact WHERE x.id = c.id;
    v_company := NULL; v_contact := NULL;
  END LOOP;
  RETURN json_build_object('added', added, 'linked', linked);
END;
$$;

REVOKE ALL ON FUNCTION discovery.clean_domain(TEXT), discovery.enrich_connector(UUID), discovery.save_enrich_connector(UUID, TEXT, BOOLEAN),
  discovery.enrich_server_context(TEXT, UUID), discovery.contact_json(discovery.contacts),
  discovery.save_contacts(UUID, TEXT, TEXT, UUID, JSONB), discovery.contact_for_verify(UUID, UUID),
  discovery.save_verification(UUID, UUID, TEXT, INT), discovery.note_enrich_error(UUID, TEXT),
  discovery.contacts_list(UUID, TEXT), discovery.lookup_targets(UUID), discovery.contacts_to_crm(UUID, UUID[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.enrich_connector(UUID), discovery.save_enrich_connector(UUID, TEXT, BOOLEAN),
  discovery.enrich_server_context(TEXT, UUID), discovery.save_contacts(UUID, TEXT, TEXT, UUID, JSONB), discovery.contact_for_verify(UUID, UUID),
  discovery.save_verification(UUID, UUID, TEXT, INT), discovery.note_enrich_error(UUID, TEXT),
  discovery.contacts_list(UUID, TEXT), discovery.lookup_targets(UUID), discovery.contacts_to_crm(UUID, UUID[]) TO authenticated;

NOTIFY pgrst, 'reload schema';
