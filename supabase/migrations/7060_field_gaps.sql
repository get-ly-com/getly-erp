-- 7060: field service gaps
--  1. Machine readings: at most 120 readings per device key per minute (trigger on field.device_readings).
--  2. Crew booking: "Book anyway" now works for a lead without a valid certificate (it used to fail in certs_guard).
BEGIN;

CREATE OR REPLACE FUNCTION field.device_readings_rate()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.device_key_id IS NOT NULL AND (
    SELECT count(*) FROM field.device_readings r
    WHERE r.device_key_id = NEW.device_key_id AND r.created_at > now() - interval '1 minute') >= 120 THEN
    RAISE EXCEPTION 'Too many readings from this device. Wait a minute and try again';
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS device_readings_rate ON field.device_readings;
CREATE TRIGGER device_readings_rate BEFORE INSERT ON field.device_readings
  FOR EACH ROW EXECUTE FUNCTION field.device_readings_rate();

CREATE OR REPLACE FUNCTION field.schedule_job_crew(p_tenant uuid, p_job uuid, p_crew uuid, p_date date, p_time time, p_minutes integer, p_force boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  c field.field_crews;
  j field.jobs;
  zone text := field.zone(p_tenant);
  v_minutes int;
  v_start timestamptz;
  v_end timestamptz;
  warnings jsonb := '[]';
  m record;
  w jsonb;
  missing text[];
  res jsonb;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.field_crews WHERE id = p_crew AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT c.active THEN RAISE EXCEPTION 'Crew not found'; END IF;
  IF c.lead_id IS NULL OR NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = c.lead_id AND active) THEN
    RAISE EXCEPTION 'Give % a lead first', c.name;
  END IF;
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF p_date IS NULL OR p_time IS NULL THEN RAISE EXCEPTION 'Choose a day and a time'; END IF;
  v_minutes := coalesce(p_minutes, j.estimated_minutes);
  IF v_minutes IS NULL OR v_minutes < 15 OR v_minutes > 1440 THEN RAISE EXCEPTION 'A job takes between 15 minutes and 24 hours'; END IF;
  v_start := (p_date + p_time) AT TIME ZONE zone;
  v_end := v_start + v_minutes * interval '1 minute';

  FOR m IN SELECT t.id, t.display_name FROM field.field_crew_members cm JOIN field.technicians t ON t.id = cm.technician_id
    WHERE cm.crew_id = c.id AND t.active ORDER BY t.id <> c.lead_id, lower(t.display_name) LOOP
    FOR w IN SELECT * FROM jsonb_array_elements(field.conflicts(p_tenant, m.id, v_start, v_end, p_job)) LOOP
      -- Skills are a crew-wide matter; only report them for the lead to avoid noise
      CONTINUE WHEN w->>'kind' = 'skill' AND m.id <> c.lead_id;
      warnings := warnings || jsonb_build_object('kind', w->>'kind', 'technician', m.display_name,
        'message', CASE WHEN position(m.display_name IN w->>'message') > 0 THEN w->>'message' ELSE m.display_name || ': ' || (w->>'message') END);
    END LOOP;
    IF m.id = c.lead_id THEN
      missing := field.cert_gaps(m.id, j.required_certs, p_date);
      IF cardinality(missing) > 0 THEN
        warnings := warnings || jsonb_build_object('kind', 'cert', 'technician', m.display_name,
          'message', m.display_name || ' has no valid ' || array_to_string(missing, ', '));
      END IF;
    END IF;
  END LOOP;
  IF jsonb_array_length(warnings) > 0 AND NOT coalesce(p_force, false) THEN
    RETURN jsonb_build_object('saved', false, 'warnings', warnings);
  END IF;

  -- Schedule the lead first (a technician change clears any old crew), then mark the crew
  -- Book anyway: let the lead's certificate check pass only when the user forced the booking
  IF coalesce(p_force, false) THEN PERFORM set_config('field.allow_uncertified', 'on', true); END IF;
  res := field.schedule_job(p_tenant, j.id, c.lead_id, p_date, p_time, v_minutes, true);
  PERFORM set_config('field.allow_uncertified', 'off', true);
  UPDATE field.jobs SET crew_id = c.id WHERE id = j.id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, j.id, 'scheduled', left('Booked to crew ' || c.name || ' ('
    || (SELECT string_agg(t.display_name, ', ' ORDER BY t.id <> c.lead_id, lower(t.display_name)) FROM field.field_crew_members cm
        JOIN field.technicians t ON t.id = cm.technician_id WHERE cm.crew_id = c.id AND t.active) || ')', 300));
  RETURN jsonb_build_object('saved', true, 'warnings', warnings, 'crew', c.name, 'job', res->'job');
END $function$;

COMMIT;
