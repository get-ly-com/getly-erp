-- 7000: Field service top 5 (gap check against Salesforce Field Service and Dynamics 365 Field Service)
--  1. Tracking link: arrival texts carry the customer's job link; the job page shows a live "minutes away"
--  2. Service plans by meter: equipment serviced every N hours / km / cycles, jobs made by themselves
--  3. Allowances: agreements count visits and hours used per period, warn or block when used up
--  4. Certificates: technicians hold certificates with expiry dates; job types can require them;
--     a technician without a valid one cannot be booked
--  5. Best technician: rules-only ranking (skills, certificates, parts in van, free time, distance) with reasons
-- No AI. Everything new is off until a company fills it in, so existing companies see no change.

BEGIN;

-- ============================================================ 1. Tracking link
-- Same as before, plus a {link} placeholder that the default message now uses.
CREATE OR REPLACE FUNCTION field.eta_queue(p_tenant uuid, p_job uuid, p_trigger text, p_channel text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  s field.eta_settings;
  zone text := field.zone(p_tenant);
  eta jsonb;
  v_channel text;
  v_body text;
  v_tech text;
  v_company text;
  v_first text;
  v_status text := 'queued';
  v_reason text;
  v_outbox uuid;
  v_id uuid;
  v_eta_time text;
  v_link text;
BEGIN
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  SELECT * INTO s FROM field.eta_settings WHERE tenant_id = p_tenant;
  v_channel := coalesce(nullif(p_channel, ''), s.channel, 'sms');
  IF v_channel NOT IN ('sms','whatsapp') THEN RAISE EXCEPTION 'Choose SMS or WhatsApp'; END IF;
  eta := field.eta_compute(p_tenant, p_job);
  SELECT display_name INTO v_tech FROM field.technicians WHERE id = j.technician_id;
  SELECT name INTO v_company FROM public.tenants WHERE id = p_tenant;
  v_first := split_part(btrim(j.customer_name), ' ', 1);
  v_eta_time := CASE WHEN eta->>'eta_at' IS NOT NULL THEN to_char((eta->>'eta_at')::timestamptz AT TIME ZONE zone, 'HH24:MI') END;
  v_link := CASE WHEN j.token ~ '^[0-9a-f]{64}$' THEN 'https://app.erpjoy.com/job/' || j.token END;

  v_body := coalesce(s.message, 'Hi {customer}, {technician} from {company} is on the way for job {job}. Expected arrival about {eta_time} (in {eta_minutes} minutes). Follow the visit: {link} Reply STOP to stop these messages.');
  IF v_eta_time IS NULL THEN
    -- No arrival time could be worked out: drop the time part rather than send a blank
    v_body := regexp_replace(v_body, '[^.]*\{eta_(time|minutes)\}[^.]*\.?', '', 'g');
  END IF;
  IF v_link IS NULL THEN
    v_body := regexp_replace(v_body, '[^.]*\{link\}', '', 'g');
  END IF;
  v_body := replace(replace(replace(replace(replace(replace(replace(v_body,
    '{customer}', coalesce(nullif(v_first, ''), 'there')),
    '{technician}', coalesce(v_tech, 'Your technician')),
    '{company}', coalesce(v_company, 'us')),
    '{job}', field.label(j.number)),
    '{eta_time}', coalesce(v_eta_time, '')),
    '{eta_minutes}', coalesce(eta->>'minutes', '')),
    '{link}', coalesce(v_link, ''));
  v_body := left(btrim(regexp_replace(v_body, '\s+', ' ', 'g')), 1600);

  IF field.eta_phone_key(j.customer_phone) IS NULL THEN
    v_status := 'skipped'; v_reason := 'The job has no phone number';
  ELSIF EXISTS (SELECT 1 FROM field.eta_optouts o WHERE o.tenant_id = p_tenant AND field.eta_phone_key(o.phone) = field.eta_phone_key(j.customer_phone)) THEN
    v_status := 'skipped'; v_reason := 'The customer asked not to get arrival messages';
  ELSIF v_channel = 'whatsapp' AND s.wa_template_id IS NULL THEN
    v_status := 'skipped'; v_reason := 'Pick a WhatsApp template in the ETA settings';
  END IF;

  IF v_status = 'queued' THEN
    v_outbox := core.msg_queue(p_tenant, NULL, 'field.eta', v_channel, j.customer_phone, j.customer_name, NULL, v_body,
      CASE WHEN v_channel = 'whatsapp' THEN s.wa_template_id END,
      CASE WHEN v_channel = 'whatsapp' THEN ARRAY[coalesce(nullif(v_first, ''), 'there'), coalesce(v_tech, 'Your technician'), coalesce(v_eta_time, 'soon')] END,
      0, 'field.jobs', j.id::text,
      'field-eta:' || j.id || ':' || CASE WHEN p_trigger = 'auto' THEN coalesce(extract(epoch FROM j.travel_at)::bigint::text, 'x')
        ELSE 'm' || (extract(epoch FROM now())::bigint / 60)::text END);
    IF v_outbox IS NULL THEN
      v_status := 'skipped'; v_reason := 'Already sent for this trip';
    END IF;
  END IF;

  INSERT INTO field.eta_notifications (tenant_id, job_id, trigger, channel, recipient, eta_at, eta_minutes, distance_km, method,
    status, reason, body, outbox_id, created_by)
  VALUES (p_tenant, j.id, CASE WHEN p_trigger = 'auto' THEN 'auto' ELSE 'manual' END, v_channel, left(j.customer_phone, 60),
    (eta->>'eta_at')::timestamptz, (eta->>'minutes')::int, (eta->>'km')::numeric, coalesce(eta->>'method', 'unknown'),
    v_status, v_reason, v_body, v_outbox, auth.uid())
  RETURNING id INTO v_id;

  IF v_status = 'queued' THEN
    INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (p_tenant, j.id, j.status, left('Arrival time sent to the customer by ' || CASE v_channel WHEN 'sms' THEN 'SMS' ELSE 'WhatsApp' END
      || coalesce(' (about ' || v_eta_time || ')', ''), 300));
  END IF;
  RETURN jsonb_build_object('id', v_id, 'status', v_status, 'reason', v_reason, 'body', v_body, 'eta', eta, 'outbox_id', v_outbox);
END $function$;

-- Public, by job link: how far away the technician is right now. Never returns a position, only minutes and rough km.
CREATE OR REPLACE FUNCTION field.track_by_token(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  eta jsonb;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO j FROM field.jobs WHERE token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF j.status <> 'travelling' THEN
    RETURN jsonb_build_object('status', j.status, 'minutes', NULL, 'km', NULL);
  END IF;
  eta := field.eta_compute(j.tenant_id, j.id);
  RETURN jsonb_build_object('status', j.status,
    'minutes', (eta->>'minutes')::int,
    -- Rounded to the nearest half km so the page never pins the technician down
    'km', CASE WHEN eta->>'km' IS NOT NULL THEN round((eta->>'km')::numeric * 2) / 2 END,
    'eta_time', CASE WHEN eta->>'eta_at' IS NOT NULL THEN to_char((eta->>'eta_at')::timestamptz AT TIME ZONE field.zone(j.tenant_id), 'HH24:MI') END,
    'live', eta->>'method' IN ('tracker', 'technician'));
END $function$;
REVOKE ALL ON FUNCTION field.track_by_token(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.track_by_token(text) TO anon, authenticated;

-- ============================================================ 2. Service plans by meter
ALTER TABLE field.jobs DROP CONSTRAINT IF EXISTS jobs_source_check;
ALTER TABLE field.jobs ADD CONSTRAINT jobs_source_check
  CHECK (source = ANY (ARRAY['manual','deal','ticket','agreement','follow_up','online','plan']));

ALTER TABLE field.equipment
  ADD COLUMN IF NOT EXISTS meter_unit text CHECK (meter_unit IS NULL OR meter_unit IN ('hours', 'km', 'miles', 'cycles')),
  ADD COLUMN IF NOT EXISTS meter_reading numeric CHECK (meter_reading IS NULL OR meter_reading >= 0),
  ADD COLUMN IF NOT EXISTS meter_read_at timestamptz,
  ADD COLUMN IF NOT EXISTS service_every_meter numeric CHECK (service_every_meter IS NULL OR service_every_meter > 0),
  ADD COLUMN IF NOT EXISTS last_service_meter numeric CHECK (last_service_meter IS NULL OR last_service_meter >= 0),
  ADD COLUMN IF NOT EXISTS auto_jobs boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS plan_job_type_id uuid REFERENCES field.job_types(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS field.equipment_readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  equipment_id uuid NOT NULL REFERENCES field.equipment(id) ON DELETE CASCADE,
  reading numeric NOT NULL CHECK (reading >= 0),
  read_at timestamptz NOT NULL DEFAULT now(),
  note text CHECK (note IS NULL OR length(note) <= 300),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS equipment_readings_unit_idx ON field.equipment_readings (equipment_id, read_at DESC);
ALTER TABLE field.equipment_readings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.equipment_readings;
CREATE POLICY tenant_rows ON field.equipment_readings FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.equipment_readings FROM anon;
GRANT SELECT ON field.equipment_readings TO authenticated;

-- Where a unit stands against its plan: 'ok', 'due' (within 10% of the meter or 14 days of the date) or 'overdue'
CREATE OR REPLACE FUNCTION field.plan_state(e field.equipment)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN (e.service_every_meter IS NOT NULL AND e.meter_reading IS NOT NULL
            AND e.meter_reading - coalesce(e.last_service_meter, 0) >= e.service_every_meter)
      OR (e.next_service_on IS NOT NULL AND e.next_service_on < current_date) THEN 'overdue'
    WHEN (e.service_every_meter IS NOT NULL AND e.meter_reading IS NOT NULL
            AND e.meter_reading - coalesce(e.last_service_meter, 0) >= e.service_every_meter * 0.9)
      OR (e.next_service_on IS NOT NULL AND e.next_service_on <= current_date + 14) THEN 'due'
    WHEN e.service_every_meter IS NULL AND e.next_service_on IS NULL THEN 'no_plan'
    ELSE 'ok' END
$function$;

-- Makes one planned job per unit that is due, has auto_jobs on and has no open job linked to it
CREATE OR REPLACE FUNCTION field.equipment_plan_jobs(p_tenant uuid, p_limit integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  e record;
  v_job uuid;
  made int := 0;
  v_why text;
BEGIN
  FOR e IN
    SELECT u.* FROM field.equipment u
    WHERE u.status = 'active' AND u.auto_jobs AND (p_tenant IS NULL OR u.tenant_id = p_tenant)
      AND field.plan_state(u) IN ('due', 'overdue')
      AND NOT EXISTS (SELECT 1 FROM field.job_equipment je JOIN field.jobs j ON j.id = je.job_id
        WHERE je.equipment_id = u.id AND j.status NOT IN ('completed', 'cancelled'))
    ORDER BY u.next_service_on NULLS LAST
    LIMIT greatest(1, least(coalesce(p_limit, 200), 1000))
    FOR UPDATE OF u SKIP LOCKED
  LOOP
    v_why := CASE WHEN e.service_every_meter IS NOT NULL AND e.meter_reading IS NOT NULL
        AND e.meter_reading - coalesce(e.last_service_meter, 0) >= e.service_every_meter * 0.9
      THEN 'Meter at ' || trim(to_char(e.meter_reading, 'FM999G999G990D##')) || ' ' || e.meter_unit
        || ', service every ' || trim(to_char(e.service_every_meter, 'FM999G999G990D##')) || ' ' || e.meter_unit
      ELSE 'Service due on ' || to_char(e.next_service_on, 'FMDy DD Mon YYYY') END;
    v_job := field.save_job_core(e.tenant_id, NULL, jsonb_build_object(
      'title', left('Service: ' || concat_ws(' ', e.make, e.model, e.kind), 200),
      'customer_id', coalesce(e.customer_id::text, ''),
      'customer_name', CASE WHEN e.customer_id IS NULL THEN e.customer_name ELSE '' END,
      'site_address', coalesce(e.site_address, ''),
      'job_type_id', coalesce(e.plan_job_type_id::text, ''),
      'window_date', greatest(current_date + 1, coalesce(e.next_service_on, current_date + 1))::text,
      'window_from', '08:00', 'window_to', '18:00',
      'description', v_why, 'priority', CASE WHEN field.plan_state(e::field.equipment) = 'overdue' THEN 'high' ELSE 'normal' END), 'plan');
    INSERT INTO field.job_equipment (tenant_id, job_id, equipment_id, note) VALUES (e.tenant_id, v_job, e.id, 'Service plan');
    INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (e.tenant_id, v_job, 'new', left('Made by the service plan. ' || v_why, 300));
    made := made + 1;
  END LOOP;
  RETURN made;
END $function$;
REVOKE ALL ON FUNCTION field.equipment_plan_jobs(uuid, integer) FROM PUBLIC, anon, authenticated;

-- Manager button: "Make due jobs now"
CREATE OR REPLACE FUNCTION field.run_equipment_plans(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  RETURN jsonb_build_object('created', field.equipment_plan_jobs(p_tenant, 1000));
END $function$;

CREATE OR REPLACE FUNCTION field.save_equipment_plan(p_tenant uuid, p_equipment uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_unit text := nullif(btrim(coalesce(p_data->>'meter_unit', '')), '');
  v_every numeric := nullif(p_data->>'service_every_meter', '')::numeric;
  v_last numeric := nullif(p_data->>'last_service_meter', '')::numeric;
  v_months int := nullif(p_data->>'service_every_months', '')::int;
  v_type uuid := nullif(p_data->>'plan_job_type_id', '')::uuid;
  e field.equipment;
BEGIN
  PERFORM field.require_manager(p_tenant);
  SELECT * INTO e FROM field.equipment WHERE id = p_equipment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  IF v_unit IS NOT NULL AND v_unit NOT IN ('hours', 'km', 'miles', 'cycles') THEN RAISE EXCEPTION 'Choose hours, km, miles or cycles'; END IF;
  IF v_every IS NOT NULL AND v_unit IS NULL THEN RAISE EXCEPTION 'Choose what the meter counts'; END IF;
  IF v_every IS NOT NULL AND v_every <= 0 THEN RAISE EXCEPTION 'The service interval must be more than 0'; END IF;
  IF v_months IS NOT NULL AND (v_months < 1 OR v_months > 120) THEN RAISE EXCEPTION 'Months must be between 1 and 120'; END IF;
  IF v_type IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.job_types WHERE id = v_type AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Job type not found';
  END IF;
  UPDATE field.equipment SET meter_unit = v_unit, service_every_meter = v_every,
    last_service_meter = coalesce(v_last, last_service_meter, CASE WHEN v_every IS NOT NULL THEN coalesce(meter_reading, 0) END),
    service_every_months = v_months,
    next_service_on = CASE WHEN v_months IS NULL THEN next_service_on
      WHEN v_months IS DISTINCT FROM e.service_every_months OR next_service_on IS NULL
        THEN (coalesce(last_service_on, current_date) + make_interval(months => v_months))::date ELSE next_service_on END,
    auto_jobs = coalesce((p_data->>'auto_jobs')::boolean, false), plan_job_type_id = v_type, updated_at = now()
  WHERE id = p_equipment RETURNING * INTO e;
  RETURN to_jsonb(e) || jsonb_build_object('plan_state', field.plan_state(e));
END $function$;

CREATE OR REPLACE FUNCTION field.record_reading(p_tenant uuid, p_equipment uuid, p_reading numeric, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  e field.equipment;
  made int := 0;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO e FROM field.equipment WHERE id = p_equipment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  IF e.meter_unit IS NULL THEN RAISE EXCEPTION 'Set up the meter for this unit first'; END IF;
  IF p_reading IS NULL OR p_reading < 0 THEN RAISE EXCEPTION 'Enter the meter reading'; END IF;
  IF e.meter_reading IS NOT NULL AND p_reading < e.meter_reading THEN
    RAISE EXCEPTION 'The reading is lower than the last one (%). Check the number', trim(to_char(e.meter_reading, 'FM999G999G990D##'));
  END IF;
  INSERT INTO field.equipment_readings (tenant_id, equipment_id, reading, note)
  VALUES (p_tenant, e.id, p_reading, nullif(left(btrim(coalesce(p_note, '')), 300), ''));
  UPDATE field.equipment SET meter_reading = p_reading, meter_read_at = now(), updated_at = now() WHERE id = e.id RETURNING * INTO e;
  IF e.auto_jobs THEN
    -- Only this company, and only units that just became due
    made := field.equipment_plan_jobs(p_tenant, 50);
  END IF;
  RETURN jsonb_build_object('plan_state', field.plan_state(e), 'jobs_made', made, 'meter_reading', e.meter_reading);
END $function$;

CREATE OR REPLACE FUNCTION field.list_equipment_plans(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', e.id, 'name', concat_ws(' ', e.make, e.model, e.kind), 'serial_number', e.serial_number,
      'customer_name', e.customer_name, 'meter_unit', e.meter_unit, 'meter_reading', e.meter_reading,
      'meter_read_at', e.meter_read_at, 'service_every_meter', e.service_every_meter, 'last_service_meter', e.last_service_meter,
      'next_service_meter', CASE WHEN e.service_every_meter IS NOT NULL THEN coalesce(e.last_service_meter, 0) + e.service_every_meter END,
      'service_every_months', e.service_every_months, 'next_service_on', e.next_service_on, 'last_service_on', e.last_service_on,
      'auto_jobs', e.auto_jobs, 'plan_job_type_id', e.plan_job_type_id, 'plan_state', field.plan_state(e),
      'open_job', (SELECT jsonb_build_object('id', j.id, 'number', field.label(j.number), 'status', j.status)
        FROM field.job_equipment je JOIN field.jobs j ON j.id = je.job_id
        WHERE je.equipment_id = e.id AND j.status NOT IN ('completed', 'cancelled') ORDER BY j.created_at DESC LIMIT 1))
    ORDER BY CASE field.plan_state(e) WHEN 'overdue' THEN 0 WHEN 'due' THEN 1 WHEN 'ok' THEN 2 ELSE 3 END,
      e.next_service_on NULLS LAST, lower(e.customer_name))
    FROM field.equipment e WHERE e.tenant_id = p_tenant AND e.status = 'active'), '[]');
END $function$;

-- When a job linked to a metered unit is done, the service counts from the current meter reading
CREATE OR REPLACE FUNCTION field.equipment_meter_on_job_done()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'completed' AND OLD.status IS DISTINCT FROM 'completed' THEN
    UPDATE field.equipment e SET last_service_meter = e.meter_reading, updated_at = now()
    FROM field.job_equipment je WHERE je.job_id = NEW.id AND e.id = je.equipment_id AND e.meter_reading IS NOT NULL;
  END IF;
  RETURN NULL;
END $function$;
DROP TRIGGER IF EXISTS equipment_meter_on_job_done ON field.jobs;
CREATE TRIGGER equipment_meter_on_job_done AFTER UPDATE OF status ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.equipment_meter_on_job_done();

-- ============================================================ 3. Allowances on agreements
ALTER TABLE field.agreements
  ADD COLUMN IF NOT EXISTS visits_allowed integer CHECK (visits_allowed IS NULL OR visits_allowed BETWEEN 1 AND 10000),
  ADD COLUMN IF NOT EXISTS hours_allowed numeric CHECK (hours_allowed IS NULL OR hours_allowed > 0),
  ADD COLUMN IF NOT EXISTS allowance_period text NOT NULL DEFAULT 'year' CHECK (allowance_period IN ('month', 'year', 'contract')),
  ADD COLUMN IF NOT EXISTS allowance_starts date,
  ADD COLUMN IF NOT EXISTS when_used_up text NOT NULL DEFAULT 'bill' CHECK (when_used_up IN ('bill', 'block'));

-- Start of the allowance period that contains p_on
CREATE OR REPLACE FUNCTION field.allowance_start(a field.agreements, p_on date)
 RETURNS date
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  base date := coalesce(a.allowance_starts, a.created_at::date);
  yrs int;
BEGIN
  IF a.allowance_period = 'contract' THEN RETURN base; END IF;
  IF a.allowance_period = 'month' THEN RETURN date_trunc('month', p_on)::date; END IF;
  IF p_on < base THEN RETURN base; END IF;
  yrs := extract(year FROM age(p_on, base))::int;
  RETURN (base + make_interval(years => yrs))::date;
END $function$;

CREATE OR REPLACE FUNCTION field.allowance_usage(a field.agreements)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  WITH p AS (SELECT field.allowance_start(a, current_date) AS starts),
  used AS (
    SELECT count(*) FILTER (WHERE j.status = 'completed') AS visits,
      count(*) FILTER (WHERE j.status NOT IN ('completed', 'cancelled')) AS booked,
      coalesce(sum(j.labour_minutes) FILTER (WHERE j.status = 'completed'), 0) / 60.0 AS hours
    FROM field.jobs j, p
    WHERE j.agreement_id = a.id AND j.created_at >= p.starts
  )
  SELECT jsonb_build_object(
    'period_starts', p.starts,
    'period_ends', CASE a.allowance_period WHEN 'month' THEN (p.starts + interval '1 month' - interval '1 day')::date
      WHEN 'year' THEN (p.starts + interval '1 year' - interval '1 day')::date ELSE a.ends_on END,
    'visits_used', u.visits, 'visits_booked', u.booked, 'visits_allowed', a.visits_allowed,
    'visits_left', CASE WHEN a.visits_allowed IS NOT NULL THEN greatest(0, a.visits_allowed - u.visits) END,
    'hours_used', round(u.hours, 1), 'hours_allowed', a.hours_allowed,
    'hours_left', CASE WHEN a.hours_allowed IS NOT NULL THEN greatest(0, round(a.hours_allowed - u.hours, 1)) END,
    'state', CASE
      WHEN a.visits_allowed IS NULL AND a.hours_allowed IS NULL THEN 'none'
      WHEN (a.visits_allowed IS NOT NULL AND u.visits >= a.visits_allowed) OR (a.hours_allowed IS NOT NULL AND u.hours >= a.hours_allowed) THEN 'used_up'
      WHEN (a.visits_allowed IS NOT NULL AND u.visits >= a.visits_allowed * 0.8) OR (a.hours_allowed IS NOT NULL AND u.hours >= a.hours_allowed * 0.8) THEN 'nearly'
      ELSE 'ok' END)
  FROM p, used u
$function$;

CREATE OR REPLACE FUNCTION field.save_allowance(p_tenant uuid, p_agreement uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  a field.agreements;
  v_period text := coalesce(nullif(p_data->>'allowance_period', ''), 'year');
  v_when text := coalesce(nullif(p_data->>'when_used_up', ''), 'bill');
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_period NOT IN ('month', 'year', 'contract') THEN RAISE EXCEPTION 'Choose per month, per year or for the whole contract'; END IF;
  IF v_when NOT IN ('bill', 'block') THEN RAISE EXCEPTION 'Choose what happens when the allowance is used up'; END IF;
  UPDATE field.agreements SET visits_allowed = nullif(p_data->>'visits_allowed', '')::int,
    hours_allowed = nullif(p_data->>'hours_allowed', '')::numeric, allowance_period = v_period,
    allowance_starts = nullif(p_data->>'allowance_starts', '')::date, when_used_up = v_when, updated_at = now()
  WHERE id = p_agreement AND tenant_id = p_tenant RETURNING * INTO a;
  IF NOT FOUND THEN RAISE EXCEPTION 'Service agreement not found'; END IF;
  RETURN field.allowance_usage(a);
END $function$;

CREATE OR REPLACE FUNCTION field.list_allowances(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'number', a.number, 'title', a.title,
      'customer_name', a.customer_name, 'status', a.status, 'allowance_period', a.allowance_period,
      'allowance_starts', a.allowance_starts, 'when_used_up', a.when_used_up) || field.allowance_usage(a)
    ORDER BY CASE a.status WHEN 'active' THEN 0 ELSE 1 END, lower(a.customer_name))
    FROM field.agreements a WHERE a.tenant_id = p_tenant AND a.status <> 'ended'), '[]');
END $function$;

-- Extra (non-planned) jobs on an agreement whose allowance is used up: block, or note that the visit is billable
CREATE OR REPLACE FUNCTION field.allowance_on_job_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  a field.agreements;
  u jsonb;
BEGIN
  IF NEW.agreement_id IS NULL OR NEW.source = 'agreement' THEN RETURN NEW; END IF;
  SELECT * INTO a FROM field.agreements WHERE id = NEW.agreement_id;
  IF NOT FOUND OR (a.visits_allowed IS NULL AND a.hours_allowed IS NULL) THEN RETURN NEW; END IF;
  u := field.allowance_usage(a);
  IF u->>'state' = 'used_up' THEN
    IF a.when_used_up = 'block' THEN
      RAISE EXCEPTION 'The agreement "%" has used all its visits or hours for this period. Raise the allowance or book the job without the agreement', a.title;
    END IF;
    NEW.internal_notes := left(concat_ws(E'\n', NEW.internal_notes, 'Outside the agreement allowance: bill this visit.'), 4000);
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER IF EXISTS allowance_on_job_insert ON field.jobs;
CREATE TRIGGER allowance_on_job_insert BEFORE INSERT ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.allowance_on_job_insert();

-- ============================================================ 4. Certificates
CREATE TABLE IF NOT EXISTS field.tech_certificates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  number text CHECK (number IS NULL OR length(number) <= 80),
  issued_by text CHECK (issued_by IS NULL OR length(issued_by) <= 120),
  issued_on date,
  expires_on date,
  notes text CHECK (notes IS NULL OR length(notes) <= 1000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (expires_on IS NULL OR issued_on IS NULL OR expires_on >= issued_on)
);
CREATE INDEX IF NOT EXISTS tech_certificates_tech_idx ON field.tech_certificates (technician_id, lower(name));
CREATE INDEX IF NOT EXISTS tech_certificates_expiry_idx ON field.tech_certificates (tenant_id, expires_on);
ALTER TABLE field.tech_certificates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.tech_certificates;
CREATE POLICY tenant_rows ON field.tech_certificates FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.tech_certificates FROM anon;
GRANT SELECT ON field.tech_certificates TO authenticated;

ALTER TABLE field.job_types ADD COLUMN IF NOT EXISTS required_certs text[] NOT NULL DEFAULT '{}'
  CHECK (cardinality(required_certs) <= 10);
ALTER TABLE field.jobs ADD COLUMN IF NOT EXISTS required_certs text[] NOT NULL DEFAULT '{}'
  CHECK (cardinality(required_certs) <= 10);

-- Certificates in p_certs that the technician does not hold valid on p_on (names match without case)
CREATE OR REPLACE FUNCTION field.cert_gaps(p_tech uuid, p_certs text[], p_on date)
 RETURNS text[]
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT coalesce(array_agg(need ORDER BY need), '{}') FROM unnest(coalesce(p_certs, '{}')) need
  WHERE NOT EXISTS (SELECT 1 FROM field.tech_certificates c WHERE c.technician_id = p_tech
    AND lower(btrim(c.name)) = lower(btrim(need)) AND (c.expires_on IS NULL OR c.expires_on >= p_on))
$function$;

-- New jobs take the job type's certificates; a changed job type brings its own
CREATE OR REPLACE FUNCTION field.certs_from_job_type()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.job_type_id IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.job_type_id IS DISTINCT FROM OLD.job_type_id)
     AND cardinality(NEW.required_certs) = 0 THEN
    NEW.required_certs := coalesce((SELECT required_certs FROM field.job_types WHERE id = NEW.job_type_id), '{}');
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER IF EXISTS certs_from_job_type ON field.jobs;
CREATE TRIGGER certs_from_job_type BEFORE INSERT OR UPDATE OF job_type_id ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.certs_from_job_type();

-- Nobody is booked on a job they are not certified for. A manager can still book on purpose with schedule_job_uncertified.
CREATE OR REPLACE FUNCTION field.certs_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  missing text[];
  who text;
BEGIN
  IF NEW.technician_id IS NULL OR cardinality(NEW.required_certs) = 0 OR NEW.status IN ('completed', 'cancelled') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.technician_id IS NOT DISTINCT FROM OLD.technician_id
     AND NEW.scheduled_start IS NOT DISTINCT FROM OLD.scheduled_start AND NEW.required_certs IS NOT DISTINCT FROM OLD.required_certs THEN
    RETURN NEW;
  END IF;
  IF current_setting('field.allow_uncertified', true) = 'on' THEN RETURN NEW; END IF;
  missing := field.cert_gaps(NEW.technician_id, NEW.required_certs,
    coalesce((NEW.scheduled_start AT TIME ZONE field.zone(NEW.tenant_id))::date, current_date));
  IF cardinality(missing) > 0 THEN
    SELECT display_name INTO who FROM field.technicians WHERE id = NEW.technician_id;
    RAISE EXCEPTION '% has no valid % for this job. Add the certificate or choose someone else', coalesce(who, 'This technician'),
      array_to_string(missing, ', ');
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER IF EXISTS certs_guard ON field.jobs;
CREATE TRIGGER certs_guard BEFORE INSERT OR UPDATE OF technician_id, scheduled_start, required_certs ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.certs_guard();

CREATE OR REPLACE FUNCTION field.schedule_job_uncertified(p_tenant uuid, p_job uuid, p_tech uuid, p_date date, p_time time,
  p_minutes integer, p_force boolean, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  result jsonb;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF length(btrim(coalesce(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Say why this person is booked without the certificate'; END IF;
  PERFORM set_config('field.allow_uncertified', 'on', true);
  result := field.schedule_job(p_tenant, p_job, p_tech, p_date, p_time, p_minutes, p_force);
  PERFORM set_config('field.allow_uncertified', 'off', true);
  IF (result->>'saved')::boolean THEN
    INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (p_tenant, p_job, 'scheduled', left('Booked without the required certificate: ' || btrim(p_reason), 300));
  END IF;
  RETURN result;
END $function$;

CREATE OR REPLACE FUNCTION field.cert_state(c field.tech_certificates)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT CASE WHEN c.expires_on IS NULL THEN 'valid' WHEN c.expires_on < current_date THEN 'expired'
    WHEN c.expires_on <= current_date + 30 THEN 'expiring' ELSE 'valid' END
$function$;

CREATE OR REPLACE FUNCTION field.list_certificates(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'technicians', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name, 'active', t.active,
        'certificates', coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('state', field.cert_state(c))
          ORDER BY c.expires_on NULLS LAST, lower(c.name)) FROM field.tech_certificates c WHERE c.technician_id = t.id), '[]'))
      ORDER BY NOT t.active, lower(t.display_name))
      FROM field.technicians t WHERE t.tenant_id = p_tenant), '[]'),
    'job_types', coalesce((SELECT jsonb_agg(jsonb_build_object('id', jt.id, 'name', jt.name, 'required_certs', jt.required_certs)
      ORDER BY lower(jt.name)) FROM field.job_types jt WHERE jt.tenant_id = p_tenant AND jt.active), '[]'),
    'names', coalesce((SELECT jsonb_agg(DISTINCT n) FROM (
      SELECT btrim(c.name) n FROM field.tech_certificates c WHERE c.tenant_id = p_tenant
      UNION SELECT btrim(x) FROM field.job_types jt, unnest(jt.required_certs) x WHERE jt.tenant_id = p_tenant) q), '[]'));
END $function$;

CREATE OR REPLACE FUNCTION field.save_certificate(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_tech uuid := nullif(p_data->>'technician_id', '')::uuid;
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_issued date := nullif(p_data->>'issued_on', '')::date;
  v_expires date := nullif(p_data->>'expires_on', '')::date;
  saved uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the certificate'; END IF;
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a technician'; END IF;
  IF v_issued IS NOT NULL AND v_expires IS NOT NULL AND v_expires < v_issued THEN RAISE EXCEPTION 'The expiry date must be after the issue date'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.tech_certificates (tenant_id, technician_id, name, number, issued_by, issued_on, expires_on, notes)
    VALUES (p_tenant, v_tech, left(v_name, 80), nullif(left(btrim(coalesce(p_data->>'number', '')), 80), ''),
      nullif(left(btrim(coalesce(p_data->>'issued_by', '')), 120), ''), v_issued, v_expires,
      nullif(left(btrim(coalesce(p_data->>'notes', '')), 1000), ''))
    RETURNING id INTO saved;
  ELSE
    UPDATE field.tech_certificates SET technician_id = v_tech, name = left(v_name, 80),
      number = nullif(left(btrim(coalesce(p_data->>'number', '')), 80), ''),
      issued_by = nullif(left(btrim(coalesce(p_data->>'issued_by', '')), 120), ''),
      issued_on = v_issued, expires_on = v_expires, notes = nullif(left(btrim(coalesce(p_data->>'notes', '')), 1000), ''),
      updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Certificate not found'; END IF;
  END IF;
  RETURN saved;
END $function$;

CREATE OR REPLACE FUNCTION field.delete_certificate(p_tenant uuid, p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.tech_certificates WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Certificate not found'; END IF;
END $function$;

CREATE OR REPLACE FUNCTION field.save_job_type_certs(p_tenant uuid, p_type uuid, p_certs text[])
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v text[];
BEGIN
  PERFORM field.require_manager(p_tenant);
  v := coalesce((SELECT array_agg(DISTINCT left(btrim(x), 80)) FROM unnest(coalesce(p_certs, '{}')) x WHERE btrim(x) <> ''), '{}');
  IF cardinality(v) > 10 THEN RAISE EXCEPTION 'A job type can need at most 10 certificates'; END IF;
  UPDATE field.job_types SET required_certs = v WHERE id = p_type AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job type not found'; END IF;
  RETURN v;
END $function$;

-- Daily: tell owners and admins about certificates ending within 30 days or already ended
CREATE OR REPLACE FUNCTION field.certificate_alerts()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE n int;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT c.tenant_id, m.user_id,
    left(CASE WHEN c.expires_on < current_date THEN 'Certificate expired: ' ELSE 'Certificate expiring: ' END || c.name || ' for ' || t.display_name, 200),
    CASE WHEN c.expires_on < current_date THEN 'It expired on ' ELSE 'It expires on ' END || to_char(c.expires_on, 'FMDy DD Mon YYYY')
      || '. Until it is renewed, ' || t.display_name || ' cannot be booked on jobs that need it.',
    '/dashboard/field/certificates',
    'field-cert:' || c.id || ':' || c.expires_on || ':' || CASE WHEN c.expires_on < current_date THEN 'expired' ELSE 'soon' END
  FROM field.tech_certificates c JOIN field.technicians t ON t.id = c.technician_id AND t.active
  JOIN public.tenant_members m ON m.tenant_id = c.tenant_id AND m.role IN ('owner', 'admin')
  WHERE c.expires_on BETWEEN current_date - 30 AND current_date + 30
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;
REVOKE ALL ON FUNCTION field.certificate_alerts() FROM PUBLIC, anon, authenticated;

-- ============================================================ 5. Best technician
-- Same list as field.suggest, plus certificates, parts in the van, a score and plain reasons. Rules only.
CREATE OR REPLACE FUNCTION field.suggest_best(p_tenant uuid, p_job uuid, p_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  base jsonb;
  parts jsonb;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  base := field.suggest(p_tenant, p_job, p_date);

  -- Parts the job's price-book services need
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', item_id, 'quantity', qty)), '[]') INTO parts FROM (
    SELECT m.item_id, sum(m.quantity * coalesce(l.quantity, 1)) AS qty
    FROM field.job_lines l JOIN field.pb_service_materials m ON m.service_id = l.service_id AND m.tenant_id = p_tenant
    WHERE l.job_id = j.id GROUP BY m.item_id) q;

  RETURN coalesce((
    SELECT jsonb_agg(r.r_data || jsonb_build_object('best', r.rank = 1 AND NOT r.blocked) ORDER BY r.rank)
    FROM (
      SELECT x.r_data, x.blocked, row_number() OVER (ORDER BY x.blocked, x.score DESC, x.r_data->>'name') AS rank
      FROM (
        SELECT s || jsonb_build_object(
            'cert_missing', to_jsonb(c.missing), 'parts_needed', jsonb_array_length(parts), 'parts_missing', pm.missing,
            'score', sc.score, 'blocked', sc.blocked,
            'reasons', to_jsonb(array_remove(ARRAY[
              CASE WHEN s->>'away' IS NOT NULL THEN 'Away: ' || (s->>'away') END,
              CASE WHEN cardinality(c.missing) > 0 THEN 'No valid ' || array_to_string(c.missing, ', ') END,
              CASE WHEN (s->>'missing_count')::int > 0 THEN 'Missing skills: ' || (SELECT string_agg(v, ', ') FROM jsonb_array_elements_text(s->'missing') v)
                   WHEN cardinality(j.required_skills) > 0 THEN 'Has every skill' END,
              CASE WHEN cardinality(j.required_certs) > 0 AND cardinality(c.missing) = 0 THEN 'Certified' END,
              CASE WHEN jsonb_array_length(parts) > 0 AND pm.missing = 0 THEN 'All parts in the van'
                   WHEN pm.missing > 0 THEN pm.missing || ' part' || CASE WHEN pm.missing = 1 THEN '' ELSE 's' END || ' not in the van' END,
              CASE WHEN s->>'first_free' IS NULL AND s->>'away' IS NULL THEN 'No free slot that day' END,
              CASE WHEN s->>'distance_km' IS NOT NULL THEN round((s->>'distance_km')::numeric, 1) || ' km from base' END], NULL))) AS r_data,
          sc.blocked, sc.score
        FROM jsonb_array_elements(base) AS e(s)
        CROSS JOIN LATERAL (SELECT field.cert_gaps((s->>'technician_id')::uuid, j.required_certs, p_date) AS missing) c
        CROSS JOIN LATERAL (
          SELECT count(*)::int AS missing FROM jsonb_array_elements(parts) need
          WHERE coalesce((SELECT sl.quantity FROM inventory.stock_levels sl JOIN field.technicians t ON t.van_location_id = sl.location_id
            WHERE t.id = (s->>'technician_id')::uuid AND sl.item_id = (need->>'item_id')::uuid), 0) < (need->>'quantity')::numeric) pm
        CROSS JOIN LATERAL (
          SELECT (s->>'away' IS NOT NULL OR cardinality(c.missing) > 0) AS blocked,
            least(100, greatest(0, 100
              - 25 * coalesce((s->>'missing_count')::int, 0)
              - 10 * pm.missing
              - CASE WHEN s->>'first_free' IS NULL THEN 40 ELSE 0 END
              + least(10, coalesce((s->>'free_minutes')::numeric, 0) / 48)
              - least(30, coalesce((s->>'distance_km')::numeric, 0))))::int AS score) sc
      ) x
    ) r), '[]');
END $function$;

-- ============================================================ grants and schedules
DO $grants$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.run_equipment_plans(uuid)', 'field.save_equipment_plan(uuid, uuid, jsonb)', 'field.record_reading(uuid, uuid, numeric, text)',
    'field.list_equipment_plans(uuid)', 'field.save_allowance(uuid, uuid, jsonb)', 'field.list_allowances(uuid)',
    'field.schedule_job_uncertified(uuid, uuid, uuid, date, time, integer, boolean, text)', 'field.list_certificates(uuid)',
    'field.save_certificate(uuid, uuid, jsonb)', 'field.delete_certificate(uuid, uuid)', 'field.save_job_type_certs(uuid, uuid, text[])',
    'field.suggest_best(uuid, uuid, date)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $grants$;

DO $cron$
BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('field-equipment-plans', 'field-certificate-alerts');
  PERFORM cron.schedule('field-equipment-plans', '20 3 * * *', 'SELECT field.equipment_plan_jobs(NULL, 1000)');
  PERFORM cron.schedule('field-certificate-alerts', '25 6 * * *', 'SELECT field.certificate_alerts()');
END $cron$;

COMMIT;
